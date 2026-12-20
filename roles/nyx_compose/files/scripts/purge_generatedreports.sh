#!/bin/bash
# Retention for the reports the platform produces.
#
# /data/nyx/reportrunner/generatedreports accumulates one file (or directory) per report run and
# nothing ever removed them: 633 files and 1.1 GB on 4 Nov 2026, the oldest from December 2025.
# The privacy notice now promises ninety days for both the report logs and the reports themselves.
#
# The files are business data, not credentials: a pass on 4 Nov 2026 found no session token in any
# of them. The rule is the retention period, not a leak.
set -euo pipefail

TARGET=/data/nyx/reportrunner/generatedreports
LOG_DIR=/data/nyx/logs/curator
LOG_FILE="$LOG_DIR/purge_generatedreports.log"
RETENTION_DAYS=90

mkdir -p "$LOG_DIR"

if [ ! -d "$TARGET" ]; then
    echo "$(date -u '+%Y-%m-%dT%H:%M:%SZ') $TARGET absent, nothing to do" >> "$LOG_FILE"
    exit 0
fi

files=$(find "$TARGET" -type f -mtime +"$RETENTION_DAYS" | wc -l)
bytes=$(find "$TARGET" -type f -mtime +"$RETENTION_DAYS" -printf '%s\n' | awk '{total += $1} END {print total + 0}')

if [ "$files" -eq 0 ]; then
    echo "$(date -u '+%Y-%m-%dT%H:%M:%SZ') older than ${RETENTION_DAYS}d: 0 file, nothing to delete" >> "$LOG_FILE"
else
    find "$TARGET" -type f -mtime +"$RETENTION_DAYS" -delete
    # A report is a file, a directory of files, or both: drop the directories the deletion emptied.
    find "$TARGET" -mindepth 1 -type d -empty -delete
    echo "$(date -u '+%Y-%m-%dT%H:%M:%SZ') older than ${RETENTION_DAYS}d: deleted $files file(s), $((bytes / 1024 / 1024)) MB" >> "$LOG_FILE"
fi

# One line per day: keep the file bounded without another rotating handler.
tail -n 500 "$LOG_FILE" > "$LOG_FILE.tmp" && mv "$LOG_FILE.tmp" "$LOG_FILE"
