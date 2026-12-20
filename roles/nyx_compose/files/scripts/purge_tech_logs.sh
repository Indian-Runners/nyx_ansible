#!/bin/bash
# Retention 30 jours des journaux techniques : nyx_module_info* et reindexed-nyx_lambdalog-v8.
#
# Ces deux familles n'ont aucune règle de rétention et représentaient à elles seules la moitié du
# stockage du cluster : nyx_module_info est alimenté par les heartbeats des modules (~5,8 M de
# documents par mois, index mensuels depuis novembre 2025) et reindexed-nyx_lambdalog-v8 est un index
# à nom fixe qui grossit depuis mai 2025.
#
# Curator ne peut pas exprimer cette règle : les index mensuels se suppriment en bloc mais l'index de
# bordure et lambdalog doivent être purgés document par document (Curator 8 n'a plus delete_query).
# Le script traite donc les deux cas :
#   1. index entièrement hors fenêtre  -> suppression de l'index (libère l'espace immédiatement) ;
#   2. index à cheval sur le seuil      -> suppression des documents trop anciens, puis forcemerge
#                                          pour rendre l'espace libéré au système de fichiers ;
#   3. index à nom fixe (lambdalog)     -> suppression documentaire uniquement.
set -euo pipefail

ES_CONTAINER=docker-compose-elasticsearch-1
LOG_DIR=/data/nyx/logs/curator
LOG_FILE="$LOG_DIR/purge_tech_logs.log"
RETENTION_DAYS=30
CUTOFF_TS=$(( $(date -u +%s) - RETENTION_DAYS * 86400 ))000

mkdir -p "$LOG_DIR"

es() {
    local method=$1 path=$2 body=${3:-}
    if [ -n "$body" ]; then
        docker exec "$ES_CONTAINER" curl -s -X "$method" "localhost:9200$path" \
            -H 'Content-Type: application/json' --max-time 1800 -d "$body"
    else
        docker exec "$ES_CONTAINER" curl -s -X "$method" "localhost:9200$path" --max-time 1800
    fi
}

log() { echo "$(date -u '+%Y-%m-%dT%H:%M:%SZ') $*" >> "$LOG_FILE"; }

# Supprime les documents antérieurs au seuil dans un index, puis compacte les segments.
purge_docs() {
    local index=$1
    local query="{\"query\":{\"range\":{\"@timestamp\":{\"lt\":\"now-${RETENTION_DAYS}d\"}}}}"
    local count
    count=$(es POST "/$index/_count" "$query" | python3 -c 'import json,sys; print(json.load(sys.stdin)["count"])')

    if [ "$count" -eq 0 ]; then
        echo "0"
        return
    fi

    local slices=""
    [ "$count" -gt 200000 ] && slices="&slices=5"

    es POST "/$index/_delete_by_query?refresh=true&conflicts=proceed&wait_for_completion=true${slices}" "$query" \
        | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d.get("deleted", 0))'

    # Les documents supprimés restent dans les segments jusqu'à la fusion : sans ce forcemerge,
    # l'espace n'est pas rendu au disque.
    es POST "/$index/_forcemerge?only_expunge_deletes=true&max_num_segments=1" > /dev/null
}

echo "--- nyx_module_info"
for index in $(es GET '/_cat/indices/nyx_module_info-*?h=index' | tr -d '\r'); do
    [ -z "$index" ] && continue
    info=$(es GET "/$index/_search?size=0&track_total_hits=true" '{"aggs":{"m":{"max":{"field":"@timestamp"}}}}')
    max_ts=$(echo "$info" | python3 -c 'import json,sys; print(int(json.load(sys.stdin)["aggregations"]["m"]["value"] or 0))')
    docs=$(echo "$info" | python3 -c 'import json,sys; print(json.load(sys.stdin)["hits"]["total"]["value"])')

    if [ "$docs" -eq 0 ] || [ "$max_ts" -lt "$CUTOFF_TS" ]; then
        es DELETE "/$index" > /dev/null
        log "index supprimé : $index ($docs docs, plus récent $(python3 -c "import datetime;print(datetime.datetime.utcfromtimestamp($max_ts/1000).strftime('%Y-%m-%d'))" 2>/dev/null || echo '?'))"
    else
        deleted=$(purge_docs "$index")
        [ "$deleted" != "0" ] && log "documents purgés : $index, $deleted supprimé(s), $docs au total"
    fi
done

# Copies de réindexation (mêmes données, nom fixe) : elles suivent la même fenêtre.
for index in $(es GET '/_cat/indices/reindexed-nyx_module_info-*?h=index' | tr -d '\r'); do
    [ -z "$index" ] && continue
    deleted=$(purge_docs "$index")
    if [ "$deleted" != "0" ]; then
        log "documents purgés : $index, $deleted supprimé(s)"
    fi
    remaining=$(es GET "/$index/_count" | python3 -c 'import json,sys; print(json.load(sys.stdin)["count"])')
    if [ "$remaining" -eq 0 ]; then
        es DELETE "/$index" > /dev/null
        log "index supprimé (vide) : $index"
    fi
done

echo "--- reindexed-nyx_lambdalog-v8"
deleted=$(purge_docs "reindexed-nyx_lambdalog-v8")
log "lambdalog : $deleted document(s) supprimé(s) au-delà de ${RETENTION_DAYS} jours"

# Une ligne par jour, sans rotation supplémentaire.
tail -n 500 "$LOG_FILE" > "$LOG_FILE.tmp" && mv "$LOG_FILE.tmp" "$LOG_FILE"