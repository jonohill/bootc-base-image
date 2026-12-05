FROM quay.io/almalinuxorg/almalinux-bootc:10.3.20261204.0

COPY root/ /

# Host images build kernel modules against this image's kernel, so nothing
# here may upgrade the kernel.
RUN dnf install -y epel-release && \
    dnf config-manager --set-enabled crb && \
    dnf install -y \
        btop \
        htop \
        git \
        jq \
        tar \
    && dnf clean all

RUN chmod 0755 /usr/local/sbin/*.sh /usr/local/sbin/bind-quadlet-images \
        /etc/greenboot/check/required.d/*.sh

RUN useradd --create-home --groups wheel jono && \
    chmod 0440 /etc/sudoers.d/jono && \
    systemctl enable randomize-passwords.service show-host-key.service

COPY vendor/bootc-secrets/install /tmp/bootc-secrets-install
RUN /tmp/bootc-secrets-install/install.sh && rm -rf /tmp/bootc-secrets-install

RUN mkdir -p /etc/bootc-secrets && \
    printf 'SECRETS_BASE_URL=https://secrets.jonohill.nz\n' > /etc/bootc-secrets/config.env

RUN dnf install -y tailscale && dnf clean all && \
    systemctl enable tailscaled.service tailscale-up.service

# Personal Rex server for each account, reached over (Tailscale) SSH. Nothing
# listens on the network.
RUN dnf install -y rex && dnf clean all && \
    systemctl --global enable rex.socket

# Cockpit web console on :9090. Weak deps are off to keep out
# cockpit-packagekit, which cannot update a bootc host.
RUN dnf install -y --setopt=install_weak_deps=False \
        cockpit \
        cockpit-files \
        cockpit-ostree \
        cockpit-podman \
        cockpit-storaged \
        sscg \
    && dnf clean all && \
    systemctl enable cockpit.socket

# Grafana starts on the first connection to :3000. Host images supply
# grafana.container. The proxy runs from a bin_t copy because the shipped
# binary's SELinux domain can't bind or connect to 3000-3001 (ntop_port_t).
RUN install -m 0755 /usr/lib/systemd/systemd-socket-proxyd /usr/local/sbin/grafana-socket-proxyd && \
    systemctl enable grafana-proxy.socket

RUN dnf install -y greenboot && dnf clean all && \
    systemctl enable greenboot-healthcheck.service

# Daily updates, rebooting only when a newer image was pulled. The schedule is
# in the timer drop-in.
RUN systemctl enable bootc-fetch-apply-updates.timer

RUN bind-quadlet-images

ARG IMAGE_REVISION=unknown
ARG IMAGE_BUILD=dev
LABEL org.opencontainers.image.source="https://github.com/jonohill/bootc-base-image" \
      org.opencontainers.image.revision="$IMAGE_REVISION" \
      nz.jonohill.build="$IMAGE_BUILD"
