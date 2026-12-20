#!/bin/bash
# nyx_reportlog retention.
#
# This index has no curator action, and cannot get one: Curator 8 dropped the delete_query action
# (only index-level actions remain), and nyx_reportlog is a single fixed-name index behind the
# `nyx_reportlog` alias, so "documents older than N days" is not expressible in actionfile.yml.
# A dated index would be the curator-friendly shape, but the console reads a report log by document
# id through the alias, and the writers are in three workers.
#
# This job is what keeps the 90-day retention the compliance register promises: report logs carry a
# user, an output path and, until nyx-reportrunner v1.9.27, the session token of the job message.
set -euo pipefail

ES_CONTAINER=docker-compose-elasticsearch-1
LOG_DIR=/data/nyx/logs/curator
LOG_FILE="$LOG_DIR/purge_reportlog.log"
RETENTION_DAYS=90

mkdir -p "$LOG_DIR"

query="{\"query\":{\"range\":{\"@timestamp\":{\"lt\":\"now-${RETENTION_DAYS}d\"}}}}"

count=$(docker exec "$ES_CONTAINER" curl -s -H 'Content-Type: application/json' \
    'localhost:9200/nyx_reportlog/_count' -d "$query" \
    | python3 -c 'import json,sys; print(json.load(sys.stdin)["count"])')

if [ "$count" -eq 0 ]; then
    echo "$(date -u '+%Y-%m-%dT%H:%M:%SZ') older than ${RETENTION_DAYS}d: 0, nothing to delete" >> "$LOG_FILE"
else
    result=$(docker exec "$ES_CONTAINER" curl -s -X POST \
        'localhost:9200/nyx_reportlog/_delete_by_query?refresh=true&conflicts=proceed&wait_for_completion=true' \
        -H 'Content-Type: application/json' -d "$query" \
        | python3 -c 'import json,sys; d=json.load(sys.stdin); print("%s deleted, %s failure(s)" % (d["deleted"], len(d["failures"])))')
    echo "$(date -u '+%Y-%m-%dT%H:%M:%SZ') older than ${RETENTION_DAYS}d: $count, $result" >> "$LOG_FILE"
fi

# One line per day: keep the file bounded without another rotating handler.
tail -n 500 "$LOG_FILE" > "$LOG_FILE.tmp" && mv "$LOG_FILE.tmp" "$LOG_FILE"
