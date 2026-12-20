#!/bin/bash
# Contrôle quotidien de la rétention SLM.
#
# La politique `daily-snapshots` ne s'exécute qu'à 01:30 UTC, et sa tâche de rétention n'est pas
# déclenchable à la demande. Ce contrôle, dix minutes plus tard, laisse une trace de ce que la
# rétention a réellement fait — sans quoi une politique mal formée (comme celle corrigée le
# 2026-11-05, où expire_after était dans `config` au lieu de `retention`) échoue en silence pendant
# des mois.
set -euo pipefail

ES_CONTAINER=docker-compose-elasticsearch-1
LOG_FILE=/data/nyx/logs/curator/slm_retention.log

mkdir -p "$(dirname "$LOG_FILE")"

state=$(docker exec "$ES_CONTAINER" curl -s 'localhost:9200/_slm/stats')
snapshots=$(docker exec "$ES_CONTAINER" curl -s 'localhost:9200/_cat/snapshots/nyx-snapshots?h=start_epoch&s=start_epoch:asc' | head -1 | tr -d '\r')

echo "$state" | python3 -c "
import json, sys, time
stats = json.load(sys.stdin)
oldest = int('${snapshots:-0}' or 0)
age_days = (time.time() - oldest) / 86400 if oldest else -1
line = '%s retention_runs=%s supprimés=%s échecs=%s snapshots_les_plus_ancien=%.1f j' % (
    time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime()),
    stats['retention_runs'], stats['total_snapshots_deleted'],
    stats['total_snapshot_deletion_failures'], age_days,
)
print(line)

# Le plus ancien snapshot doit rester dans la fenêtre de 30 jours (avec une marge d'un jour pour
# l'heure d'exécution du planning) : au-delà, la rétention ne s'applique pas.
if age_days > 31:
    print('%s ALERTE : la rétention ne s applique plus, snapshot de %.0f jours' % (
        time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime()), age_days))
" >> "$LOG_FILE"

tail -n 400 "$LOG_FILE" > "$LOG_FILE.tmp" && mv "$LOG_FILE.tmp" "$LOG_FILE"
