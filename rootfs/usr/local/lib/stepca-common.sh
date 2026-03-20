#!/usr/bin/with-contenv bashio
# ==============================================================================
# stepCA shared helpers
# Source this file from any script that needs to check CA state.
# ==============================================================================

STEPCA_CONFIG="/data/step/config/ca.json"
STEPCA_URL="https://localhost:443"
STEPCA_ROOT_CRT="/data/step/certs/root_ca.crt"

# Return the addon slug from the Supervisor API.
stepca_addon_slug() {
    curl -sf \
        -H "Authorization: Bearer ${SUPERVISOR_TOKEN}" \
        http://supervisor/addons/self/info | jq -r '.data.slug'
}

# Return 0 if the CA has been initialized (ca.json exists), 1 otherwise.
stepca_is_initialized() {
    [ -f "${STEPCA_CONFIG}" ]
}

# Block until ca.json exists, logging every 10 seconds.
stepca_wait_for_init() {
    if stepca_is_initialized; then
        return 0
    fi
    bashio::log.info "Waiting for CA to be initialized via Web UI..."
    while ! stepca_is_initialized; do
        sleep 10
        bashio::log.info "Waiting for CA to be initialized via Web UI..."
    done
}

# Block until step-ca is initialized AND responding to health checks.
stepca_wait_for_ready() {
    stepca_wait_for_init
    bashio::log.info "Waiting for CA to be ready..."
    local fingerprint
    while true; do
        if [ ! -f "${STEPCA_ROOT_CRT}" ]; then
            bashio::log.debug "Root CA cert not yet available, waiting..."
            sleep 5
            continue
        fi
        fingerprint=$(step certificate fingerprint "${STEPCA_ROOT_CRT}" 2>/dev/null)
        if step ca health --ca-url "${STEPCA_URL}" --fingerprint "${fingerprint}" 2>/dev/null | grep -q "ok"; then
            break
        fi
        sleep 5
    done
    bashio::log.info "CA is ready."
}
