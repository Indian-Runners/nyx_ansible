#!/bin/bash
# Ensure an Elasticsearch node's persistent keystore contains the S3 snapshot
# credentials. The file lives in the host config directory bind-mounted over
# /usr/share/elasticsearch/config/elasticsearch.keystore.
set -euo pipefail

config_dir="$1"
image="$2"
keystore="$config_dir/elasticsearch.keystore"
force="${NYX_ES_S3_FORCE_KEYSTORE:-0}"

run_keystore() {
    docker run --rm --user 1000:1000 \
        -e ES_PATH_CONF=/tmp/esconf \
        -v "$config_dir:/tmp/esconf" \
        "$image" \
        /usr/share/elasticsearch/bin/elasticsearch-keystore "$@"
}

has_key() {
    [ -s "$keystore" ] && run_keystore list 2>/dev/null | grep -qx "$1"
}

changed=0
for key in s3.client.default.access_key s3.client.default.secret_key; do
    if [ "$force" = "1" ] || ! has_key "$key"; then
        if [ "$key" = "s3.client.default.access_key" ]; then
            value="${S3_ACCESS_KEY:?S3_ACCESS_KEY is required}"
        else
            value="${S3_SECRET_KEY:?S3_SECRET_KEY is required}"
        fi
        printf '%s' "$value" | docker run --rm -i --user 1000:1000 \
            -e ES_PATH_CONF=/tmp/esconf \
            -v "$config_dir:/tmp/esconf" \
            "$image" \
            /usr/share/elasticsearch/bin/elasticsearch-keystore add -f -x -s "$key" >/dev/null
        changed=1
    fi
done

if [ "$changed" = "1" ]; then
    echo changed
else
    echo unchanged
fi
