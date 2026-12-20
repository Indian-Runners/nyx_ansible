#!/bin/sh
# Index retention, applied by the cluster itself.
#
# Two index families grow every day and are pruned after a fixed age:
#
#   nyx_apicalls-YYYY.MM.DD   the API call history     deleted 7 days after its date
#   nyx_authfail-YYYY.MM.DD   the refused logins       deleted 7 days after its date
#
# That used to be a `curator` container restarted once a day by `curator_restarter`. Curator 8
# is not supported against a 9.x cluster, so the rules live in the cluster now: one ILM policy
# per family, one index template per family (new indices are managed the moment they are
# created), and this script attaches the policy to the indices that already exist.
#
# `parse_origination_date` makes ILM age an index from the date in its **name**, which is what
# the Curator action file did (`source: name`, `timestring: '%Y.%m.%d'`): a back-filled day is
# pruned on its own date, not on the day it happened to be written.
#
# Idempotent: safe to run on every `up`, and safe to re-run by hand.
set -eu

ELK_URL="${ELK_URL:-127.0.0.1}"
ELK_PORT="${ELK_PORT:-9200}"
ELK_SSL="${ELK_SSL:-false}"
RETENTION_DAYS="${RETENTION_DAYS:-7}"

case "$ELK_URL" in
  *://*) BASE="$ELK_URL" ;;
  *) if [ "$ELK_SSL" = "true" ]; then BASE="https://$ELK_URL:$ELK_PORT"; else BASE="http://$ELK_URL:$ELK_PORT"; fi ;;
esac

CURL="curl -sS"
[ "$ELK_SSL" = "true" ] && CURL="$CURL --insecure"
if [ -n "${ELK_LOGIN:-}" ]; then CURL="$CURL -u $ELK_LOGIN:$ELK_PASSWORD"; fi

say() { echo "[ilm] $*"; }

# 1. The cluster has to answer before anything can be written to it.
i=0
until $CURL -o /dev/null -f "$BASE/" 2>/dev/null; do
  i=$((i + 1))
  if [ "$i" -ge 60 ]; then say "elasticsearch does not answer on $BASE — giving up"; exit 1; fi
  sleep 5
done

put() {  # put <path> <json>  -> prints the status, fails on a non-2xx
  status=$($CURL -o /tmp/ilm.out -w '%{http_code}' -X PUT -H 'Content-Type: application/json' \
            "$BASE/$1" -d "$2") || true
  case "$status" in
    2*) say "ok    $1" ;;
    *)  say "FAIL  $1 -> $status"; cat /tmp/ilm.out; exit 1 ;;
  esac
}

policy() {  # policy <name>  -> a delete phase at RETENTION_DAYS, nothing else
  cat <<JSON
{"policy":{"phases":{"delete":{"min_age":"${RETENTION_DAYS}d","actions":{"delete":{}}}}}}
JSON
}

template() {  # template <family>  -> new indices of the family are managed on creation
  # Les mappings voyagent **ici** et pas seulement dans l'ancien template : un template composable
  # masque le template historique dès qu'il correspond (`nyx_apicalls-*`), donc un template qui ne
  # porte que des settings laisse l'index en mapping dynamique. C'est arrivé le 30/11 : les index
  # créés depuis ont reçu `@timestamp` en `long` au lieu de `date`, et toute requête sur le motif
  # (`nyx_apicalls*`) a échoué sur l'ambiguïté de type — les panneaux Vega sont devenus vides.
  cat <<JSON
{"index_patterns":["$1-*"],"priority":200,
 "template":{"settings":{"index.lifecycle.name":"$1","index.lifecycle.parse_origination_date":true},
             "mappings":$(mappings "$1")},
 "_meta":{"managed_by":"nyx/ilm/bootstrap.sh","retention_days":"$RETENTION_DAYS","carries_mappings":true}}
JSON
}

mappings() {  # mappings <family>  -> le mapping que le template historique fournissait
  case "$1" in
    nyx_apicalls) cat <<'JSON'
{"properties":{"@timestamp":{"type":"date"},"method":{"type":"keyword"},"url":{"type":"keyword"},
 "user":{"type":"keyword"},"token":{"type":"keyword"},"error":{"type":"keyword"},
 "timespan":{"type":"long"},
 "agent":{"properties":{"string":{"type":"keyword"},"browser":{"type":"keyword"},
                        "language":{"type":"keyword"},"version":{"type":"keyword"},
                        "platform":{"type":"keyword"}}}}}
JSON
    ;;
    nyx_authfail) cat <<'JSON'
{"properties":{"@timestamp":{"type":"date"},
 "ip":{"type":"text","fields":{"keyword":{"type":"keyword","ignore_above":256}}},
 "login":{"type":"text","fields":{"keyword":{"type":"keyword","ignore_above":256}}},
 "reason":{"type":"text","fields":{"keyword":{"type":"keyword","ignore_above":256}}},
 "user_agent":{"type":"text","fields":{"keyword":{"type":"keyword","ignore_above":256}}}}}
JSON
    ;;
    *) echo '{"properties":{}}' ;;
  esac
}

# 2. Policy and template per family.
for family in nyx_apicalls nyx_authfail; do
  put "_ilm/policy/$family" "$(policy)"
  put "_index_template/$family" "$(template "$family")"
done

# 3. The indices that already exist: a wildcard update, skipped when there is none yet.
for family in nyx_apicalls nyx_authfail; do
  status=$($CURL -o /tmp/ilm.out -w '%{http_code}' -X PUT -H 'Content-Type: application/json' \
            "$BASE/$family-*/_settings" \
            -d "{\"index\":{\"lifecycle\":{\"name\":\"$family\",\"parse_origination_date\":true}}}") || true
  case "$status" in
    2*) say "ok    $family-*/_settings attached (${RETENTION_DAYS}d)" ;;
    404) say "none  $family-* does not exist yet" ;;
    *)  say "FAIL  $family-*/_settings -> $status"; cat /tmp/ilm.out; exit 1 ;;
  esac
done

# 4. Say what the cluster now holds, so the container log is a report rather than a suspicion.
managed=$($CURL "$BASE/nyx_apicalls-*,nyx_authfail-*/_ilm/explain?only_managed=true&filter_path=indices.*.managed,indices.*.policy,indices.*.phase" || true)
say "managed indices: $(echo "$managed" | grep -o '"managed":true' | wc -l)"
say "policies: $(echo "$managed" | grep -o '"policy":"[a-z_]*"' | sort -u | tr '\n' ' ')"
say "retention: ${RETENTION_DAYS} days, aged from the date in the index name"
