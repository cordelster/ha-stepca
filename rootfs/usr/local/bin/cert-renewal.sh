#!/usr/bin/with-contenv bashio
# ==============================================================================
# Certificate Status Reporter
# Logs expiry status for all leaf certs in /ssl/.
# Actual issuance and renewal is handled by pki-ha-managed-certs.sh,
# which runs first in the cert-renewal service loop.
# ==============================================================================

set -e

RENEWAL_ENABLED=$(bashio::config 'certificate_renewal.cert_renewal_enabled')
RENEWAL_THRESHOLD_DAYS=$(bashio::config 'certificate_renewal.cert_renewal_threshold_days')

if [ "${RENEWAL_ENABLED}" != "true" ]; then
    bashio::log.info "Certificate renewal is disabled in configuration. Skipping renewal check."
    exit 0
fi

bashio::log.info "Starting certificate renewal check..."
bashio::log.info "Renewal threshold: ${RENEWAL_THRESHOLD_DAYS} days before expiration"

# ==============================================================================
# Leaf certificate status (certs in /ssl/ — what services actually use)
# ==============================================================================

THRESHOLD_HOURS=$((RENEWAL_THRESHOLD_DAYS * 24))

found=false
for cert_file in /ssl/*.pem; do
    [ -f "${cert_file}" ] || continue
    found=true
    cert_name=$(basename "${cert_file}" .pem)

    days=$(step certificate inspect "${cert_file}" --format json 2>/dev/null \
        | jq -r '.validity.end | fromdateiso8601 - now | . / 86400 | floor' 2>/dev/null) || days=-1

    if [ "${days}" -lt 0 ] 2>/dev/null; then
        bashio::log.warning "  ${cert_name}: unable to read expiration date"
    elif step certificate needs-renewal "${cert_file}" --expires-in "${THRESHOLD_HOURS}h" > /dev/null 2>&1; then
        bashio::log.warning "  ${cert_name}: ${days} days remaining (renewal due — managed cert service will handle)"
    else
        bashio::log.info "  ${cert_name}: ${days} days remaining"
    fi
done

if [ "${found}" = "false" ]; then
    bashio::log.info "No leaf certificates found in /ssl/"
fi

# ==============================================================================
# CA certificate status (informational — long-lived, alerts years in advance)
# ==============================================================================

for cert_file in /data/step/certs/*.crt; do
    [ -f "${cert_file}" ] || continue
    cert_name=$(basename "${cert_file}" .crt)

    days=$(step certificate inspect "${cert_file}" --format json 2>/dev/null \
        | jq -r '.validity.end | fromdateiso8601 - now | . / 86400 | floor' 2>/dev/null) || days=-1

    if [ "${days}" -lt 0 ] 2>/dev/null; then
        bashio::log.warning "  CA cert ${cert_name}: unable to read expiration date"
    elif [ "${days}" -le 365 ]; then
        bashio::log.warning "  CA cert ${cert_name}: ${days} days remaining — CA renewal needed soon"
    else
        bashio::log.debug "  CA cert ${cert_name}: ${days} days remaining"
    fi
done

bashio::log.info "========================================="
bashio::log.info "Certificate Renewal Check Complete"
bashio::log.info "========================================="
