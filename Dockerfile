# Home Assistant Add-on: Alpine PKI (Certificate Authority)
ARG BUILD_FROM=ghcr.io/home-assistant/amd64-base:3.23
FROM ${BUILD_FROM}

# Version pinning
ARG JB_REPO=3.23
ARG VERSION_STEP_CA=0.30.2-r0
ARG VERSION_ACF_STEPCA=0.1.4-r0
ARG VERSION_OPENSSL=3.5.5-r0
ARG VERSION_STEP_BADGER=6.5.2
ARG S6_OVERLAY_VERSION=3.1.6.2

RUN apk add --allow-untrusted \
    --repository=https://jambox-it.github.io/apk-repo/v${JB_REPO}/JamBox \
    jambox-keys && apk update

# Install dependencies for PKI and ACF
RUN apk add --no-cache \
    step-cli=${VERSION_STEP_CA} \
    step-certificates=${VERSION_STEP_CA} \
    openssl=${VERSION_OPENSSL} \
    openssl-dev=${VERSION_OPENSSL} \
    acf-stepca=${VERSION_ACF_STEPCA} \
    s6-openrc-compat-hassio=0.3.0-r0 \
    nginx \
    acf-core \
    acf-lib \
    acf-alpine-baselayout \
    lua5.3 \
    lua-posix \
    lua-filesystem \
    lua-cjson \
    haserl \
    fcgiwrap \
    openldap-clients \
    curl \
    ca-certificates \
    p7zip \
    uuidgen \
    jq \
    --repository=https://jambox-it.github.io/apk-repo/v${JB_REPO}/JamBox \
    && rm -rf /var/cache/apk/* /tmp/* /root/.cache

# Verify ACF installation and make CGI scripts executable
# RUN chmod +x /usr/share/acf/www/cgi-bin/* 2>/dev/null || true

# Install step-badger (CA database browser)
RUN TARGETARCH="$(uname -m)" && \
    case "${TARGETARCH}" in \
        aarch64) BADGER_ARCH="arm64" ;; \
        x86_64)  BADGER_ARCH="x86_64" ;; \
        *) echo "Unsupported arch: ${TARGETARCH}" && exit 1 ;; \
    esac && \
    wget -qO- "https://github.com/lukasz-lobocki/step-badger/releases/download/v${VERSION_STEP_BADGER}/step-badger_Linux_${BADGER_ARCH}.tar.gz" \
        | tar -xz -C /usr/local/bin step-badger && \
    chmod +x /usr/local/bin/step-badger

# Create directories and symlinks for step-ca compatibility
RUN mkdir -p /data/step && \
    ln -sf /data/step /etc/step-ca

# Install s6-openrc-compat module
#COPY modules/s6-openrc-compat /tmp/s6-openrc-compat
# RUN cd /tmp/s6-openrc-compat && \
#     make PREFIX=/usr BINDIR=/usr/bin install && \
#     rm -rf /tmp/s6-openrc-compat

# Copy s6-overlay service scripts and configurations
COPY rootfs /
#COPY s6-overlay /package/admin/s6-overlay-${S6_OVERLAY_VERSION}/
COPY s6-overlay /tmp/s6-overlay-inject/
RUN target=$(readlink /package/admin/s6-overlay) && \
     cp -r /tmp/s6-overlay-inject/. "/package/admin/${target}/" && \
     rm -rf /tmp/s6-overlay-inject

# Set permissions for service user
RUN chown -R step-ca:step-ca /data/step && \
    chmod 0600 /etc/doas.d/stepca-download.conf 2>/dev/null || true

# Labels for Home Assistant
#LABEL 
#    io.hass.name="Alpine PKI" 
#    io.hass.description="PKI Certificate Authority" 
#    io.hass.arch="aarch64|amd64" 
#    io.hass.type="addon" 
#    io.hass.version="0.1.0" 
#    maintainer="Your Name <your.email@example.com>"

# The Hass.io base image handles the ENTRYPOINT for s6-overlay
