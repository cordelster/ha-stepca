#!/usr/bin/with-contenv bashio
# ==============================================================================
# Certificate Renewal Script
# Checks server certificate expiration and renews if within threshold
# ==============================================================================

set -e

# Configuration
CERT_DIR="/data/step/certs"
SECRETS_DIR="/data/step/secrets"
CA_PASSWORD_FILE="/data/step/password.txt"

# Read configuration from Home Assistant
RENEWAL_ENABLED=$(bashio::config 'certificate_renewal.cert_renewal_enabled')
RENEWAL_THRESHOLD_DAYS=$(bashio::config 'certificate_renewal.cert_renewal_threshold_days')
RESTART_SERVICES=$(bashio::config 'certificate_renewal.cert_renewal_restart_services')

# Check if renewal is enabled
if [ "${RENEWAL_ENABLED}" != "true" ]; then
    bashio::log.info "Certificate renewal is disabled in configuration. Skipping renewal check."
    exit 0
fi

bashio::log.info "Starting certificate renewal check..."
bashio::log.info "Renewal threshold: ${RENEWAL_THRESHOLD_DAYS} days before expiration"

# ==============================================================================
# Helper Functions
# ==============================================================================

# Get certificate expiration date as Unix timestamp
get_cert_expiration() {
    local cert_file=$1
    if [ ! -f "${cert_file}" ]; then
        echo "0"
        return
    fi

    # Extract expiration date from certificate
    step certificate inspect "${cert_file}" --format json 2>/dev/null | jq -r '.validity.end' | xargs -I{} date -d {} +%s 2>/dev/null || echo "0"
}

# Get days until certificate expiration
get_days_until_expiration() {
    local cert_file=$1
    local exp_timestamp=$(get_cert_expiration "${cert_file}")

    if [ "${exp_timestamp}" == "0" ]; then
        echo "-1"
        return
    fi

    local now_timestamp=$(date +%s)
    local seconds_until_exp=$((exp_timestamp - now_timestamp))
    local days_until_exp=$((seconds_until_exp / 86400))

    echo "${days_until_exp}"
}

# Check if certificate needs renewal
needs_renewal() {
    local cert_file=$1
    local days_until_exp=$(get_days_until_expiration "${cert_file}")

    if [ "${days_until_exp}" == "-1" ]; then
        return 1  # Certificate doesn't exist or can't be read
    fi

    if [ "${days_until_exp}" -le "${RENEWAL_THRESHOLD_DAYS}" ]; then
        return 0  # Needs renewal
    else
        return 1  # Doesn't need renewal
    fi
}

# Renew certificate using offline mode (direct CA access)
renew_certificate() {
    local cert_file=$1
    local key_file=$2
    local cert_name=$3

    bashio::log.info "Renewing certificate: ${cert_name}"

    # Determine which CA to use (intermediate if exists, otherwise root)
    local ca_cert="${CERT_DIR}/intermediate_ca.crt"
    local ca_key="${SECRETS_DIR}/intermediate_ca_key"

    if [ ! -f "${ca_cert}" ]; then
        ca_cert="${CERT_DIR}/root_ca.crt"
        ca_key="${SECRETS_DIR}/root_ca_key"
    fi

    # Backup existing certificate
    cp "${cert_file}" "${cert_file}.backup"
    cp "${key_file}" "${key_file}.backup"

    # Renew certificate using step certificate renew (offline mode)
    if step certificate renew "${cert_file}" "${key_file}" \
        --ca "${ca_cert}" \
        --ca-key "${ca_key}" \
        --password-file "${CA_PASSWORD_FILE}" \
        --force 2>&1; then

        bashio::log.info "Certificate renewed successfully: ${cert_name}"

        # Remove backup
        rm -f "${cert_file}.backup" "${key_file}.backup"
        return 0
    else
        bashio::log.error "Failed to renew certificate: ${cert_name}"

        # Restore from backup
        if [ -f "${cert_file}.backup" ]; then
            mv "${cert_file}.backup" "${cert_file}"
            mv "${key_file}.backup" "${key_file}"
            bashio::log.warning "Restored certificate from backup"
        fi

        return 1
    fi
}

# Restart service using s6
restart_service() {
    local service_name=$1

    if [ "${RESTART_SERVICES}" != "true" ]; then
        bashio::log.info "Service restart disabled, skipping restart of ${service_name}"
        return 0
    fi

    bashio::log.info "Restarting service: ${service_name}"

    if s6-svc -r "/run/service/${service_name}" 2>/dev/null; then
        bashio::log.info "Service restarted successfully: ${service_name}"
        return 0
    else
        bashio::log.warning "Failed to restart service: ${service_name}"
        return 1
    fi
}

# ==============================================================================
# Check and Renew Web UI Certificate
# ==============================================================================

WEBUI_CERT="${CERT_DIR}/webui.crt"
WEBUI_KEY="${CERT_DIR}/webui.key"

if [ -f "${WEBUI_CERT}" ]; then
    DAYS_UNTIL_EXP=$(get_days_until_expiration "${WEBUI_CERT}")

    if [ "${DAYS_UNTIL_EXP}" == "-1" ]; then
        bashio::log.warning "Unable to read Web UI certificate expiration date"
    else
        bashio::log.info "Web UI certificate expires in ${DAYS_UNTIL_EXP} days"

        if needs_renewal "${WEBUI_CERT}"; then
            bashio::log.warning "Web UI certificate needs renewal (threshold: ${RENEWAL_THRESHOLD_DAYS} days)"

            if renew_certificate "${WEBUI_CERT}" "${WEBUI_KEY}" "Web UI"; then
                WEBUI_RENEWED=true
                restart_service "nginx"
            fi
        else
            bashio::log.info "Web UI certificate does not need renewal yet"
        fi
    fi
else
    bashio::log.warning "Web UI certificate not found: ${WEBUI_CERT}"
fi

# ==============================================================================
# Summary
# ==============================================================================

bashio::log.info "========================================="
bashio::log.info "Certificate Renewal Check Complete"
bashio::log.info "========================================="

if [ "${WEBUI_RENEWED}" == "true" ]; then
    bashio::log.info "Certificates renewed:"
    bashio::log.info "  - Web UI certificate"
else
    bashio::log.info "No certificates needed renewal"
fi

bashio::log.info "========================================="
