#!/bin/sh
set -eu

# Write secrets to ./secrets by default, or to the supplied directory.
SECRETS_DIR="${1:-./secrets}"
umask 077
mkdir -p "$SECRETS_DIR"

SECRETS_NAMES="
mongo_password
clickhouse_password
grafana_admin_password
clickhouse_grafana_password
web_api_admin_password"

for secret in $SECRETS_NAMES; do
    if [ -e "$SECRETS_DIR/$secret" ]; then
        echo "Skipping $secret: file already exists"
        continue
    fi

    password=""
    LENGTH=16
    while [ "${#password}" -lt "$LENGTH" ]; do
        chunk=$(head -c 64 /dev/urandom | tr -dc 'A-Za-z0-9_-')
        password="${password}${chunk}"
    done
    password=$(printf '%s' "$password" | cut -c "1-$LENGTH")

    if [ "$secret" = "web_api_admin_password" ]; then
        # Web API v2 requires lowercase, uppercase, digit and special character.
        # Keep 16 random characters; prepend the required classes (20 total).
        password="aA1_${password}"
    fi

    printf '%s' "$password" > "$SECRETS_DIR/$secret"
    echo "Generated $secret"
done

echo "Done: $SECRETS_DIR"
