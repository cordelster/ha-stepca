#!/usr/bin/with-contenv bashio
# ==============================================================================
# stepCA shared helpers
# Source this file from any script that needs to check CA state.
# ==============================================================================

STEPCA_CONFIG="/data/step/config/ca.json"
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

# Return the CA URL from ca.json dnsNames.
# This is the URL the user configured in the setup wizard — it is what their
# DNS resolves to and what the step-ca server TLS cert is valid for.
stepca_get_ca_url() {
    local dnsname
    dnsname=$(jq -r '.dnsNames[0] // empty' "${STEPCA_CONFIG}" 2>/dev/null) || dnsname=""
    if [ -n "${dnsname}" ]; then
        printf 'https://%s:443' "${dnsname}"
    else
        printf 'https://localhost:443'
    fi
}

# Block until step-ca is responding to health checks.
# Uses curl --resolve to pin the CA hostname to 127.0.0.1 so startup is not
# blocked on external DNS. Once healthy, callers use stepca_get_ca_url() for
# step CLI connections which rely on normal DNS resolution.
#
# Usage: stepca_wait_for_ready [max_attempts]
#   max_attempts: maximum health-check attempts before giving up (default 0 = infinite).
#                 Each attempt sleeps 5 s, so 24 attempts ≈ 2 minutes.
# Returns 0 when ready, 1 if max_attempts exceeded.
stepca_wait_for_ready() {
    local max_attempts="${1:-0}"
    stepca_wait_for_init

    local ca_url ca_hostname attempt=0
    ca_url=$(stepca_get_ca_url)
    ca_hostname=$(printf '%s' "${ca_url}" | sed 's|https://||;s|:443.*||')

    bashio::log.info "Waiting for CA to be ready... (${ca_url})"
    while true; do
        attempt=$((attempt + 1))
        if curl -sf --max-time 5 \
            --cacert "${STEPCA_ROOT_CRT}" \
            --resolve "${ca_hostname}:443:127.0.0.1" \
            "${ca_url}/health" \
            > /dev/null 2>&1; then
            bashio::log.info "CA is ready."
            return 0
        fi
        if [ "${max_attempts}" -gt 0 ] && [ "${attempt}" -ge "${max_attempts}" ]; then
            bashio::log.warning "CA did not respond after ${attempt} attempts (${max_attempts} max) — giving up."
            return 1
        fi
        bashio::log.info "Waiting for CA to be ready... health check failed (attempt ${attempt})"
        sleep 5
    done
}
