#!/bin/bash

# Boot-time secret retrieval and decryption.
#
# Downloads the host's single encrypted blob over plain HTTP(S) from a
# public-read object store, decrypts it with the host's age identity, and
# unpacks the plaintext into /run (tmpfs, cleared on reboot).
#
# The blob lives at:
#   $SECRETS_BASE_URL/<recipient-fingerprint>/secrets
# where <recipient-fingerprint> is the base64url SHA-256 of this host's age
# recipient. crypt.sh --upload writes to the same path.
#
# Configuration is read at runtime from $BOOTC_SECRETS_CONFIG (default
# /etc/bootc-secrets/config.env).
#
#   SECRETS_BASE_URL  Required. Base URL of the bucket, e.g.
#                     https://secrets.example.com or http://host:9000/bucket.
#                     The fingerprint and "/secrets" are appended.
#   HOST_IDENTITY     Optional. The host's post-quantum age identity, created
#                     by bootc-secrets-keygen.sh.
#                     Default: /var/lib/bootc-secrets/host.key
#   HOST_KEY_PATH     Optional. SSH host key for the legacy blob, used only
#                     when no blob exists at the post-quantum path.
#                     Default: /etc/ssh/ssh_host_ed25519_key

set -euo pipefail

CONFIG_FILE="${BOOTC_SECRETS_CONFIG:-/etc/bootc-secrets/config.env}"
if [ -f "$CONFIG_FILE" ]; then
    # shellcheck disable=SC1090
    . "$CONFIG_FILE"
fi

: "${SECRETS_BASE_URL:?SECRETS_BASE_URL must be set in $CONFIG_FILE or the environment}"
HOST_IDENTITY="${HOST_IDENTITY:-/var/lib/bootc-secrets/host.key}"
HOST_KEY_PATH="${HOST_KEY_PATH:-/etc/ssh/ssh_host_ed25519_key}"

base_url="${SECRETS_BASE_URL%/}"

tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT

# Prints the HTTP status. network-online.target can be reached before DHCP has
# supplied a resolver, for example when IPv6 link-local alone activates the
# connection, so connection errors are retried rather than failing the boot.
# Without --fail an HTTP error status is not a curl error, so a missing blob
# returns at once instead of being retried.
fetch() {
    curl -sSL --retry 60 --retry-delay 2 --retry-max-time 180 --retry-all-errors \
        -o "$tmp_dir/secrets.age" -w '%{http_code}' "$1"
}

recipient="$(age-keygen -y "$HOST_IDENTITY")"
fingerprint="$(printf '%s' "$recipient" | openssl dgst -sha256 -binary | openssl base64 -A | tr '+/' '-_' | tr -d '=')"
url="$base_url/$fingerprint/secrets"
identity="$HOST_IDENTITY"
status="$(fetch "$url")"

# Hosts deployed before post-quantum keys have their blob under the SSH host
# key fingerprint. S3 answers 403 rather than 404 for a missing key when the
# bucket does not allow public listing.
if { [ "$status" = 404 ] || [ "$status" = 403 ]; } && [ -f "$HOST_KEY_PATH" ]; then
    legacy_fingerprint="$(ssh-keygen -l -f "$HOST_KEY_PATH" | awk '{print $2}' | sed 's/^SHA256://' | tr '+/' '-_' | tr -d '=')"
    legacy_url="$base_url/$legacy_fingerprint/secrets"
    echo "No blob at $url (HTTP $status), trying legacy $legacy_url" >&2
    status="$(fetch "$legacy_url")"
    if [ "$status" = 200 ]; then
        echo "WARNING: using the legacy SSH-key blob. Upload a post-quantum blob to $url" >&2
        url="$legacy_url"
        identity="$HOST_KEY_PATH"
    fi
fi

if [ "$status" != 200 ]; then
    echo "Failed to download $url: HTTP $status" >&2
    exit 1
fi

# Decrypt the blob to a tar.gz, then unpack it into /run.
age --decrypt --identity "$identity" \
    --output "$tmp_dir/secrets.tar.gz" \
    "$tmp_dir/secrets.age"
# The archive's "." entry carries the packing user's uid and mode. Do not let
# it replace those of /run, or confined services lose access to /run.
tar -xzf "$tmp_dir/secrets.tar.gz" -C /run \
    --no-same-owner --no-same-permissions --no-overwrite-dir

# Tighten permissions on everything we just extracted: 700 dirs, 600 files.
tar -tzf "$tmp_dir/secrets.tar.gz" | while IFS= read -r entry; do
    case "${entry%/}" in .|'') continue ;; esac
    target="/run/$entry"
    if [ -d "$target" ]; then
        chmod 700 "$target"
    elif [ -f "$target" ]; then
        chmod 600 "$target"
    fi
done
