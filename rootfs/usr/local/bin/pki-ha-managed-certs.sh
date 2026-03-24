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
ROOT_CRT="/data/step/certs/root_ca.crt"
PASS_FILE="/data/step/password.txt"

# shellcheck source=/usr/local/lib/stepca-common.sh
. /usr/local/lib/stepca-common.sh

# ---------------------------------------------------------------------------
# build_ha_sans <primary_cn>
#
# Aggregates all SANs for an HA-facing certificate:
#   • user-configured hostname.domain  (highest precedence, always first)
#   • addon Docker hostname            (Supervisor bypass: /addons/self/info — no auth required)
#   • HA host hostname                 (Supervisor bypass: /info — no auth required)
#   • localhost
#   • HA host IPv4 address             (ip route default gateway — no API required)
#   • 127.0.0.1
#
# Both Supervisor calls use bypass endpoints that require no hassio_api permission.
# See: https://developers.home-assistant.io/docs/apps/communication
#
# Deduplication: each value is only added once.
# Output: comma-separated SAN list suitable for --san args.
# ---------------------------------------------------------------------------
build_ha_sans() {
    local primary_cn="$1"
    local seen=""
    local sans_list=""

    _add_san() {
        local val="$1"
        [ -z "$val" ] && return
        case ",${seen}," in
            *",${val},"*) return ;;
        esac
        seen="${seen:+${seen},}${val}"
        sans_list="${sans_list:+${sans_list},}${val}"
    }

    # 1. User-configured primary CN (highest precedence)
    _add_san "${primary_cn}"

    # 2. Addon Docker hostname (bypass endpoint — no hassio_api required)
    local addon_hostname=""
    addon_hostname=$(curl -sf \
        -H "Authorization: Bearer ${SUPERVISOR_TOKEN}" \
        http://supervisor/addons/self/info 2>/dev/null \
        | jq -r '.data.hostname // empty') || addon_hostname=""
    _add_san "${addon_hostname}"

    # 3. HA host hostname (bypass endpoint /info — no hassio_api required)
    local host_hostname=""
    host_hostname=$(curl -sf \
        -H "Authorization: Bearer ${SUPERVISOR_TOKEN}" \
        http://supervisor/info 2>/dev/null \
        | jq -r '.data.hostname // empty') || host_hostname=""
    _add_san "${host_hostname}"

    # 4. localhost (fixed)
    _add_san "localhost"

    # 5. HA host IP — default gateway of addon Docker network is the HA host
    local host_ip=""
    host_ip=$(ip route 2>/dev/null | awk '/default/ {print $3; exit}') || host_ip=""
    _add_san "${host_ip}"

    # 6. Loopback
    _add_san "127.0.0.1"

    printf '%s' "${sans_list}"
}

# ---------------------------------------------------------------------------
# manage_cert <name> <cn> <sans> <validity_days>
#
# Issues or renews a certificate via the CA API (online — DB tracked).
# Renews if the cert is missing, or has fewer than 30 days remaining.
# ---------------------------------------------------------------------------
manage_cert() {
    local name="$1"
    local cn="$2"
    local sans="$3"
    local validity="$4"

    local cert_file="${SSL_DIR}/${name}.pem"
    local key_file="${SSL_DIR}/${name}.key"
    local issue=false
    _cert_issued=false

    # Warn if configured validity is too short for the ACME 1/3-lifetime renewal model.
    # With threshold = validity/3, the threshold window must cover at least one full
    # check interval plus a 7-day buffer: validity/3 > check_interval_days + 7
    # i.e. validity > 3 * (check_interval_days + 7)
    local check_interval_hours min_days
    check_interval_hours=$(bashio::config 'certificate_renewal.cert_renewal_check_interval_hours')
    min_days=$(( 3 * (check_interval_hours / 24 + 7) ))
    if [ -n "${validity}" ] && [ "${validity}" -lt "${min_days}" ]; then
        bashio::log.warning "Certificate ${name}: validity_days=${validity} is too short for reliable auto-renewal."
        bashio::log.warning "  With check_interval=${check_interval_hours}h and 1/3-lifetime threshold, minimum safe validity is ${min_days} days."
    fi

    if [ ! -f "$cert_file" ] || [ ! -f "$key_file" ]; then
        bashio::log.info "Certificate ${name} missing in /ssl/, issuing..."
        issue=true
    else
        # Compute renewal threshold as 1/3 of this cert's actual issued lifetime (ACME model)
        local cert_json lifetime_days threshold_hours
        cert_json=$(step certificate inspect "$cert_file" --format json 2>/dev/null)
        lifetime_days=$(printf '%s' "${cert_json}" \
            | jq -r '(.validity.end | fromdateiso8601) - (.validity.start | fromdateiso8601) | . / 86400 | floor' \
            2>/dev/null) || lifetime_days=0
        threshold_hours=$(( (lifetime_days * 24) / 3 ))
        [ "${threshold_hours}" -lt 24 ] && threshold_hours=24  # floor: never less than 24 h
        # needs-renewal returns 0 if renewal required, 1 if still valid
        if step certificate needs-renewal "$cert_file" --expires-in "${threshold_hours}h" > /dev/null 2>&1; then
            bashio::log.info "Certificate ${name} is near expiration (threshold=${threshold_hours}h = 1/3 of ${lifetime_days}d lifetime), renewing..."
            issue=true
        else
            bashio::log.debug "Certificate ${name} is still valid"
        fi
    fi

    [ "$issue" = false ] && return 0

    # Build --san args from comma-separated list
    local sans_arg=""
    if [ -n "$sans" ]; then
        for san in $(printf '%s' "$sans" | tr ',' ' '); do
            sans_arg="${sans_arg} --san ${san}"
        done
    fi

    local validity_arg=""
    if [ -n "$validity" ]; then
        validity_arg="--not-after $((validity * 24))h"
    fi

    bashio::log.debug "Issuing ${name}: CN=${cn} SANs=${sans}"

    # shellcheck disable=SC2086
    if step ca certificate "$cn" "$cert_file" "$key_file" \
        --ca-url "$CA_URL" \
        --root "$ROOT_CRT" \
        --provisioner "$PROVISIONER" \
        --password-file "$PASS_FILE" \
        ${sans_arg} \
        ${validity_arg} \
        --force 2>&1; then
        bashio::log.info "Successfully issued certificate: ${name}"
        chmod 644 "$cert_file"
        chmod 600 "$key_file"
        _cert_issued=true
        return 0
    else
        bashio::log.error "Failed to issue certificate: ${name} (CA URL: ${CA_URL})"
        return 1
    fi
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

# Skip if CA has not been initialized yet (user hasn't run the setup wizard)
if ! stepca_is_initialized; then
    bashio::log.info "CA not initialized yet — skipping cert management"
    exit 0
fi

# Wait up to ~2 minutes (24 × 5 s) for the CA to be ready.
# If it's not up by then, skip this cycle and let the next scheduled run retry.
if ! stepca_wait_for_ready 24; then
    bashio::log.warning "CA unavailable — skipping cert management this cycle. Certs remain valid; will retry next run."
    exit 0
fi

# CA URL from ca.json dnsNames[0] — the user's actual configured FQDN,
# which their DNS resolves to and the step-ca TLS cert is valid for.
CA_URL=$(stepca_get_ca_url)
bashio::log.debug "Using CA URL: ${CA_URL}"

# JWK provisioner name from CA config
PROVISIONER=$(jq -r '.authority.provisioners[] | select(.type == "JWK") | .name' \
    /data/step/config/ca.json 2>/dev/null | head -1)
if [ -z "${PROVISIONER}" ]; then
    bashio::log.error "Could not find a JWK provisioner in CA config — aborting"
    exit 1
fi
bashio::log.debug "Using provisioner: ${PROVISIONER}"

# Copy root CA cert to /config/additional_ca/ so HA trusts this CA system-wide
ADDITIONAL_CA_DIR="/config/additional_ca"
if [ -f "${ROOT_CRT}" ]; then
    mkdir -p "${ADDITIONAL_CA_DIR}"
    cp "${ROOT_CRT}" "${ADDITIONAL_CA_DIR}/stepca-root-ca.crt"
    chmod 644 "${ADDITIONAL_CA_DIR}/stepca-root-ca.crt"
    bashio::log.info "Root CA certificate copied to ${ADDITIONAL_CA_DIR}/stepca-root-ca.crt"
fi

# ---------------------------------------------------------------------------
# Revoke and remove custom certs that are no longer in config
# ---------------------------------------------------------------------------
# Build protected set: default cert + all currently configured custom cert names
_protected="step-ha"
_custom_count=$(bashio::config 'ha_integration.custom_certs | length' 2>/dev/null) || _custom_count=0
for _i in $(seq 0 $((_custom_count - 1))); do
    _n=$(bashio::config "ha_integration.custom_certs[${_i}].name")
    _protected="${_protected} step-${_n}"
done

for _cert_file in "${SSL_DIR}"/step-*.pem; do
    [ -f "${_cert_file}" ] || continue
    _base=$(basename "${_cert_file}" .pem)
    _found=false
    for _cfg in ${_protected}; do
        [ "${_cfg}" = "${_base}" ] && _found=true && break
    done
    [ "${_found}" = "true" ] && continue

    bashio::log.info "Certificate ${_base} no longer in config — revoking..."
    if step ca revoke \
        --cert "${_cert_file}" \
        --key "${SSL_DIR}/${_base}.key" \
        --ca-url "${CA_URL}" \
        --root "${ROOT_CRT}" \
        2>&1; then
        rm -f "${_cert_file}" "${SSL_DIR}/${_base}.key"
        bashio::log.info "Certificate ${_base} revoked and removed from /ssl/"
    else
        bashio::log.warning "Failed to revoke ${_base} — files left in place"
    fi
done

# Shared config values used by both default and custom cert logic
HOSTNAME=$(bashio::config 'hostname')
DOMAIN=$(bashio::config 'domain_name')

# Default certificates (aggregated SANs from Supervisor + user config)
if bashio::config.true 'ha_integration.default_certs'; then
    DEFAULT_CN="${HOSTNAME}.${DOMAIN}"
    DEFAULT_SANS=$(build_ha_sans "${DEFAULT_CN}")
    bashio::log.debug "Default cert SANs: ${DEFAULT_SANS}"
    manage_cert "step-ha" "${DEFAULT_CN}" "${DEFAULT_SANS}" "365"
    if [ "${_cert_issued}" = "true" ] && [ "$(bashio::config 'certificate_renewal.cert_renewal_restart_services')" = "true" ]; then
        s6-svc -r /run/service/nginx 2>/dev/null \
            && bashio::log.info "nginx restarted to pick up renewed step-ha certificate" \
            || bashio::log.warning "Failed to restart nginx after cert renewal"
    fi
fi

# Custom certificates from config table
HA_FQDN="${HOSTNAME}.${DOMAIN:-}"
CUSTOM_CERT_COUNT=$(bashio::config 'ha_integration.custom_certs | length')
for entry in $(seq 0 $((CUSTOM_CERT_COUNT - 1))); do
    NAME=$(bashio::config "ha_integration.custom_certs[${entry}].name")
    CN=$(bashio::config "ha_integration.custom_certs[${entry}].common_name")
    SANS=$(bashio::config "ha_integration.custom_certs[${entry}].sans" "")
    VALIDITY=$(bashio::config "ha_integration.custom_certs[${entry}].validity_days" "365")
    BASE_SANS=$(bashio::config "ha_integration.custom_certs[${entry}].ha_base_sans" "true")

    # Auto-append base SANs (HA FQDN, localhost, 127.0.0.1) unless opted out
    if [ "${BASE_SANS}" != "false" ]; then
        for _san in "${HA_FQDN}" "localhost" "127.0.0.1"; do
            [ -z "${_san}" ] && continue
            case ",${SANS}," in
                *",${_san},"*) ;;
                *) SANS="${SANS:+${SANS},}${_san}" ;;
            esac
        done
    fi

    manage_cert "step-${NAME}" "$CN" "$SANS" "$VALIDITY"
done
