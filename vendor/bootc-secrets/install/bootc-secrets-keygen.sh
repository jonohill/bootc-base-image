#!/bin/bash

# Generate this host's post-quantum age identity, once.

set -euo pipefail

CONFIG_FILE="${BOOTC_SECRETS_CONFIG:-/etc/bootc-secrets/config.env}"
if [ -f "$CONFIG_FILE" ]; then
    # shellcheck disable=SC1090
    . "$CONFIG_FILE"
fi
HOST_IDENTITY="${HOST_IDENTITY:-/var/lib/bootc-secrets/host.key}"

if [ -s "$HOST_IDENTITY" ]; then
    exit 0
fi

dir="$(dirname "$HOST_IDENTITY")"
mkdir -p "$dir"
chmod 0755 "$dir"

# Write through a temp file so an interrupted boot can't leave a truncated key.
tmp="$(mktemp "$dir/.host.key.XXXXXX")"
trap 'rm -f "$tmp" "$tmp.pub"' EXIT
rm -f "$tmp"
( umask 077; age-keygen -pq -o "$tmp" 2>/dev/null )
age-keygen -y "$tmp" > "$tmp.pub"
chmod 0644 "$tmp.pub"
mv "$tmp.pub" "${HOST_IDENTITY%.key}.recipient"
mv "$tmp" "$HOST_IDENTITY"
