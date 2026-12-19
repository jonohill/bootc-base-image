#!/usr/bin/env bash

# Install the bootc-secrets boot-time decryption tooling.
#
# Works both on a running system and inside a bootc image build (a
# Containerfile RUN step). Installs age (1.3.0 or later, for post-quantum
# keys) and qrencode, drops the scripts and systemd units into place, and
# enables them.
#
# On dnf systems, age and qrencode come from EPEL, which must be enabled.
# Elsewhere age is downloaded from GitHub and the QR code is skipped.
#
# Prerequisites: curl, tar, openssl.
#
# After install, create /etc/bootc-secrets/config.env with at least:
#   SECRETS_BASE_URL=https://secrets.example.com

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

AGE_MIN_VERSION=1.3.0
AGE_FALLBACK_VERSION=v1.4.0

# 1. Install age and qrencode.
if command -v dnf >/dev/null 2>&1; then
    dnf install -y age qrencode
    dnf clean all
elif ! command -v age >/dev/null 2>&1; then
    case "$(uname -m)" in
        aarch64|arm64) AGE_ARCH=arm64 ;;
        x86_64|amd64)  AGE_ARCH=amd64 ;;
        *) echo "Unsupported architecture: $(uname -m)" >&2; exit 1 ;;
    esac
    tmp="$(mktemp -d)"
    curl -fsSL "https://github.com/FiloSottile/age/releases/download/${AGE_FALLBACK_VERSION}/age-${AGE_FALLBACK_VERSION}-linux-${AGE_ARCH}.tar.gz" -o "$tmp/age.tar.gz"
    tar -xzf "$tmp/age.tar.gz" -C "$tmp"
    install -m 0755 "$tmp/age/age" /usr/local/bin/age
    install -m 0755 "$tmp/age/age-keygen" /usr/local/bin/age-keygen
    rm -rf "$tmp"
fi

age_version="$(age --version)"
age_version="${age_version#v}"
if [ "$(printf '%s\n' "$AGE_MIN_VERSION" "$age_version" | sort -V | head -n1)" != "$AGE_MIN_VERSION" ]; then
    echo "age $age_version is too old; post-quantum keys need $AGE_MIN_VERSION or later." >&2
    exit 1
fi

# 2. Install the scripts and service units.
for script in bootc-secrets-keygen.sh download_secrets.sh show-host-identity.sh; do
    install -m 0755 "$SCRIPT_DIR/$script" "/usr/local/sbin/$script"
done
for unit in bootc-secrets-keygen.service download-secrets.service show-host-identity.service; do
    install -m 0644 "$SCRIPT_DIR/$unit" "/etc/systemd/system/$unit"
done

# 3. Enable them (ordering is a no-op during an image build).
systemctl enable download-secrets.service show-host-identity.service

echo "Installed. Now create /etc/bootc-secrets/config.env with SECRETS_BASE_URL=<your bucket base url>."
