# bootc-secrets

Reusable, host-autonomous secret management for bootc (and plain systemd)
hosts, using [age](https://github.com/FiloSottile/age) encryption.

Extracted from [naspi-image](https://github.com/jonohill/naspi-image) so the
same mechanism can be shared across multiple host images without copy/paste
drift.

## How it works

The whole secrets directory is packed into a single tar.gz and **age-encrypted
to one binary blob**, to two post-quantum age recipients (hybrid ML-KEM-768 +
X25519, `age1pq1...`):

- **your personal age key**, so you can always decrypt, edit and re-encrypt
  locally;
- **the host's age recipient**, so the host can decrypt its own secrets at
  boot, with no operator interaction.

Both must be post-quantum. age refuses to mix PQ and classic recipients in one
file, and a single X25519 recipient would leave the public blob open to
harvest-now-decrypt-later. SSH keys have no PQ mode in age, so the host has a
dedicated age identity rather than reusing its SSH host key.

On first boot `bootc-secrets-keygen.service` generates
`/var/lib/bootc-secrets/host.key` and `host.recipient` next to it.
`show-host-identity.service` then prints the recipient to the console as a QR
code, with the URL the blob must be uploaded to. Scan it and save the text as
`host.recipient` in the consuming repo.

The blob is stored in an **S3/R2 bucket**, under a path derived from
the host's recipient:

```
<bucket>/<recipient-fingerprint>/secrets
```

At boot, `download-secrets.service` runs `download_secrets.sh`, which:

1. reads its config from `/etc/bootc-secrets/config.env`;
2. computes its fingerprint and downloads
   `$SECRETS_BASE_URL/<fingerprint>/secrets` over HTTP(S) with `curl`;
3. decrypts the blob with the host identity and unpacks the tar.gz into `/run`
   (tmpfs, so plaintext never touches disk and is gone on reboot);
4. workloads then consume them, e.g. `EnvironmentFile=/run/myservice/env`.

### The recipient fingerprint

The path component is the base64url SHA-256 of the recipient string, computed
the same way on both sides:

```sh
printf '%s' "$recipient" | openssl dgst -sha256 -binary | openssl base64 -A | tr '+/' '-_' | tr -d '='
```

### The QR code

A PQ recipient is about 1,960 characters, too long to copy off a console by
hand. The QR code encodes it in uppercase so qrencode can use alphanumeric
mode, giving a code 65 rows tall. The console needs about 140x66 characters to
show it, which a 1080p framebuffer console provides and an 80x25 VGA text
console does not. `crypt.sh` lowercases the recipient, since age rejects the
uppercase form. The same output is in the journal
(`journalctl -u show-host-identity`), and the recipient is in
`/var/lib/bootc-secrets/host.recipient`.

## Layout

```
crypt.sh                       # local pack/encrypt/decrypt/rotate + upload tool
install/
  bootc-secrets-keygen.sh      # first-boot host age identity
  bootc-secrets-keygen.service
  download_secrets.sh          # boot-time download + decrypt to /run
  download-secrets.service
  show-host-identity.sh        # prints the recipient QR and blob URL
  show-host-identity.service
  install.sh                   # installs age, qrencode + the above, enables units
secrets-template/              # copy into a consuming repo as secrets/
  .gitignore                   # keep only metadata local; nothing else committed
  README.md
```

## Using it in a host image

This repo is meant to be **vendored** into a host-image repo via
`git subtree` (see below), then wired into the build.

### 1. Per-host key material

You need age 1.3.0 or later locally, and a post-quantum personal key:

```sh
age-keygen -pq -o ~/age.key
```

Boot the host once. Scan the QR code it prints and save the text in the
consuming repo root as `host.recipient` (case and line breaks don't matter).

Copy `secrets-template/` to `secrets/` in the consuming repo, then add one
directory per service, encrypt and upload:

```sh
mkdir -p secrets/myservice
printf 'TOKEN=...\n' > secrets/myservice/env

# AWS/R2 credentials (and endpoint, for R2) come from the environment.
export AWS_ACCESS_KEY_ID=... AWS_SECRET_ACCESS_KEY=...
export AWS_ENDPOINT_URL=https://<account>.r2.cloudflarestorage.com
export BUCKET=my-secrets-bucket

AGE_KEY="$(cat ~/age.key)" vendor/bootc-secrets/crypt.sh --encrypt --upload
```

This writes the blob to `s3://$BUCKET/<recipient-fingerprint>/secrets`. The
plaintext and the encrypted blob both stay out of git (see the template
`.gitignore`); only `host.recipient` and metadata are worth committing.

You can also split the steps: `--encrypt` (writes `secrets.age` locally),
then `--upload` on its own to push an existing blob. `--decrypt` unpacks the
local blob back into `secrets/` for editing.

### 2. Install during the image build

In the `Containerfile` (prerequisites: `curl tar openssl`, all used at boot,
and EPEL enabled on dnf systems for `age` and `qrencode`):

```dockerfile
RUN dnf install -y epel-release
COPY vendor/bootc-secrets/install /tmp/bootc-secrets-install
RUN /tmp/bootc-secrets-install/install.sh && rm -rf /tmp/bootc-secrets-install

# Tell the host where to fetch its secrets blob
RUN mkdir -p /etc/bootc-secrets && \
    printf 'SECRETS_BASE_URL=https://secrets.example.com\n' > /etc/bootc-secrets/config.env
```

`config.env` keys: `SECRETS_BASE_URL` (required — the bucket base URL; the
fingerprint and `/secrets` are appended), `HOST_IDENTITY` (default
`/var/lib/bootc-secrets/host.key`), `HOST_KEY_PATH` (default
`/etc/ssh/ssh_host_ed25519_key`, used only for the legacy fallback below).

The boot download is an unauthenticated `curl` GET, so the bucket must be
**public-read**. That's safe because the blob is age-encrypted and the path is
an opaque key fingerprint — but the ciphertext is world-readable, so treat the
URL accordingly.

### 3. Order workloads after the secrets are present

In each Quadlet `.container` (or any unit) that needs a secret:

```ini
[Unit]
After=download-secrets.service
Requires=download-secrets.service
```

## Rotating

If the host identity changes (for example after a reinstall wipes `/var`),
save the new recipient as `host.recipient`, then re-encrypt and re-upload:

```sh
AGE_KEY="$(cat ~/age.key)" vendor/bootc-secrets/crypt.sh --rotate --upload
```

The upload path is keyed by the recipient fingerprint, so a new host identity
means a **new object path**; the old blob (if any) can be deleted separately.

### Migrating from SSH host keys and X25519

Earlier versions encrypted to the host's `ssh-ed25519` key and a classic
`age1...` personal key, at `<ssh-fingerprint>/secrets`. Until a blob exists at the post-quantum path,
`download_secrets.sh` falls back to that path and decrypts with
`HOST_KEY_PATH` (default `/etc/ssh/ssh_host_ed25519_key`), logging a warning.
Hosts keep their secrets across the upgrade. To migrate a host:

1. Deploy this version and save the host's new `host.recipient`. Delete
   `host.pub`.
2. Decrypt with the old key:
   `AGE_KEY="$(cat ~/age-old.key)" vendor/bootc-secrets/crypt.sh --decrypt`.
3. Encrypt and upload with a PQ key:
   `AGE_KEY="$(cat ~/age.key)" vendor/bootc-secrets/crypt.sh --encrypt --upload`.
4. Delete the old object, and rotate the secret values themselves: the old
   blob was public and may already have been copied.

## Vendoring with git subtree

Add it once (lands as real, committed files — no submodule init needed):

```sh
git remote add bootc-secrets https://github.com/<you>/bootc-secrets.git
git subtree add --prefix=vendor/bootc-secrets bootc-secrets main --squash
```

Pull updates later:

```sh
git subtree pull --prefix=vendor/bootc-secrets bootc-secrets main --squash
```

Push fixes you made in-place back upstream:

```sh
git subtree push --prefix=vendor/bootc-secrets bootc-secrets main
```
