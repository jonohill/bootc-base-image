#!/usr/bin/env bash

set -euo pipefail

# BackendState is "Running" once joined; "NeedsLogin"/"Stopped"/"NoState" all
# mean the bootstrap should run.
state="$(tailscale status --json 2>/dev/null | jq -r '.BackendState' 2>/dev/null || true)"
if [ "$state" = "Running" ]; then
    if [ -z "${TS_HOST_ARGS:-}" ]; then
        echo "tailscale already up (BackendState=Running); nothing to do."
        exit 0
    fi
    # Applied on every boot so a change to TS_HOST_ARGS takes effect without
    # re-bootstrapping. Removing a flag does not unset it.
    echo "tailscale already up (BackendState=Running); applying TS_HOST_ARGS."
    # shellcheck disable=SC2086 # word-split into flags
    exec tailscale set ${TS_HOST_ARGS}
fi

env_file=/run/tailscale/env
if [ ! -f "$env_file" ]; then
    echo "No $env_file: tailscale bootstrap secret not present; skipping." >&2
    exit 0
fi

# shellcheck disable=SC1090
. "$env_file"
: "${TS_AUTHKEY:?TS_AUTHKEY must be set in $env_file}"

# shellcheck disable=SC2086 # both are word-split into flags
exec tailscale up \
    --auth-key="$TS_AUTHKEY" \
    --hostname="$(hostname -s)" \
    --ssh \
    ${TS_HOST_ARGS:-} \
    ${TS_UP_ARGS:-}
