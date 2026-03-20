#!/usr/bin/with-contenv bashio
# ==============================================================================
# Home Assistant Add-on: Alpine PKI
# Manage certificates in /ssl/ folder
# ==============================================================================

# Check if feature is enabled
if ! bashio::config.true 'ha_integration.enabled'; then
    bashio::log.debug "Home Assistant Managed Certs integration is disabled"
    exit 0
fi

# Configuration
SSL_DIR="/ssl"
CA_URL="https://localhost:443"
ROOT_CRT="/data/step/certs/root_ca.crt"
PROVISIONER="admin"
PASS_FILE="/data/step/password.txt"

# shellcheck source=/usr/local/lib/stepca-common.sh
. /usr/local/lib/stepca-common.sh

# Function to issue/renew a certificate
manage_cert() {
    local name="$1"
    local cn="$2"
    local sans="$3"
    local validity="$4"
    
    local cert_file="${SSL_DIR}/${name}.crt"
    local key_file="${SSL_DIR}/${name}.key"
    
    # Check if we need to issue (missing or near expiration)
    local issue=false
    
    if [ ! -f "$cert_file" ] || [ ! -f "$key_file" ]; then
        bashio::log.info "Certificate ${name} missing in /ssl/, issuing..."
        issue=true
    else
        # Check expiration (renew if less than 30 days remaining)
        if step certificate inspect "$cert_file" --format json | jq -e '.validity.end | fromdateiso8601 - now < 2592000' > /dev/null; then
            bashio::log.info "Certificate ${name} is near expiration, renewing..."
            issue=true
        else
            bashio::log.debug "Certificate ${name} is still valid for more than 30 days"
        fi
    fi
    
    if [ "$issue" = true ]; then
        local sans_arg=""
        if [ -n "$sans" ]; then
            # Convert comma-separated to multiple --san args
            for san in $(echo "$sans" | tr ',' ' '); do
                sans_arg="${sans_arg} --san ${san}"
            done
        fi
        
        local validity_arg=""
        if [ -n "$validity" ]; then
            validity_arg="--not-after ${validity}d"
        fi

        # Issue the certificate
        step ca certificate "$cn" "$cert_file" "$key_file" \
            --ca-url "$CA_URL" \
            --root "$ROOT_CRT" \
            --provisioner "$PROVISIONER" \
            --password-file "$PASS_FILE" \
            ${sans_arg} \
            ${validity_arg} \
            --force
            
        if [ $? -eq 0 ]; then
            bashio::log.info "Successfully managed certificate: ${name}"
            chmod 644 "$cert_file"
            chmod 600 "$key_file"
        else
            bashio::log.error "Failed to manage certificate: ${name}"
        fi
    fi
}

stepca_wait_for_ready

# Copy root CA cert to /config/additional_ca/ so HA trusts this CA system-wide
ADDITIONAL_CA_DIR="/config/additional_ca"
if [ -f "${ROOT_CRT}" ]; then
    mkdir -p "${ADDITIONAL_CA_DIR}"
    cp "${ROOT_CRT}" "${ADDITIONAL_CA_DIR}/stepca-root-ca.crt"
    chmod 644 "${ADDITIONAL_CA_DIR}/stepca-root-ca.crt"
    bashio::log.info "Root CA certificate copied to ${ADDITIONAL_CA_DIR}/stepca-root-ca.crt"
fi

# Default certificates
if bashio::config.true 'ha_integration.default_certs'; then
    HOSTNAME=$(bashio::config 'hostname')
    DOMAIN=$(bashio::config 'domain_name')
    SUPERVISOR_HOSTNAME=$(bashio::info.hostname 2>/dev/null || true)
    HOST_IP=$(bashio::network.ipv4_address 2>/dev/null || true)

    DEFAULT_SANS="${HOSTNAME}.${DOMAIN},homeassistant,homeassistant.local,localhost"
    [ -n "$SUPERVISOR_HOSTNAME" ] && DEFAULT_SANS="${DEFAULT_SANS},${SUPERVISOR_HOSTNAME}"
    [ -n "$HOST_IP" ]            && DEFAULT_SANS="${DEFAULT_SANS},${HOST_IP}"

    manage_cert "ha-default" "${HOSTNAME}.${DOMAIN}" "${DEFAULT_SANS}" "365"
fi

# Custom certificates from table
for entry in $(bashio::config 'ha_integration.custom_certs|keys'); do
    NAME=$(bashio::config "ha_integration.custom_certs[${entry}].name")
    CN=$(bashio::config "ha_integration.custom_certs[${entry}].common_name")
    SANS=$(bashio::config "ha_integration.custom_certs[${entry}].sans")
    VALIDITY=$(bashio::config "ha_integration.custom_certs[${entry}].validity_days")
    
    manage_cert "$NAME" "$CN" "$SANS" "$VALIDITY"
done
