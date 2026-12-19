#!/bin/bash

# Print this host's age recipient as a QR code, and the URL its secrets blob
# must be uploaded to.

set -uo pipefail

CONFIG_FILE="${BOOTC_SECRETS_CONFIG:-/etc/bootc-secrets/config.env}"
if [ -f "$CONFIG_FILE" ]; then
    # shellcheck disable=SC1090
    . "$CONFIG_FILE"
fi
HOST_IDENTITY="${HOST_IDENTITY:-/var/lib/bootc-secrets/host.key}"

if ! recipient="$(age-keygen -y "$HOST_IDENTITY")"; then
    echo "show-host-identity: cannot read $HOST_IDENTITY" >&2
    exit 0
fi

fingerprint="$(printf '%s' "$recipient" | openssl dgst -sha256 -binary | openssl base64 -A | tr '+/' '-_' | tr -d '=')"
base_url="${SECRETS_BASE_URL:-<SECRETS_BASE_URL unset>}"
base_url="${base_url%/}"

echo
echo "============== bootc-secrets host identity =============="
echo
if command -v qrencode >/dev/null 2>&1; then
    # Uppercase lets qrencode use alphanumeric mode, which makes the code
    # about 20% smaller. crypt.sh lowercases it again.
    echo "  age recipient (scan, save as host.recipient):"
    echo
    printf '%s' "$recipient" | tr '[:lower:]' '[:upper:]' | qrencode -t ANSIUTF8 -l L
else
    echo "  age recipient (save as host.recipient):"
    echo
    echo "$recipient"
fi
cat <<MSG

  Also in ${HOST_IDENTITY%.key}.recipient

  Secrets blob must exist at:

    ${base_url}/${fingerprint}/secrets

  From the secrets repo:

    AGE_KEY="\$(cat ~/age.key)" vendor/bootc-secrets/crypt.sh --encrypt --upload
    # then on the host: systemctl restart download-secrets.service (or reboot)

========================================================

MSG
