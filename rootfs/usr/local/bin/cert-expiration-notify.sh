#!/usr/bin/with-contenv bashio
# ==============================================================================
# Certificate Expiration Notification Script
# Checks certificate expiration and sends notifications to Home Assistant
# ==============================================================================

set -e

# Configuration
CERT_DIR="/data/step/certs"

# Read configuration from Home Assistant
NOTIFY_ENABLED=$(bashio::config 'certificate_notifications.cert_notify_enabled')
NOTIFY_CRITICAL_DAYS=$(bashio::config 'certificate_notifications.cert_notify_critical_days')
NOTIFY_WARNING_DAYS=$(bashio::config 'certificate_notifications.cert_notify_warning_days')

# Check if notifications are enabled
if [ "${NOTIFY_ENABLED}" != "true" ]; then
    bashio::log.debug "Certificate expiration notifications disabled"
    exit 0
fi

bashio::log.info "Checking certificate expiration for notifications..."

# ==============================================================================
# Helper Functions
# ==============================================================================

# Get certificate expiration in days
get_cert_expiration_days() {
    local cert_file=$1
    if [ ! -f "${cert_file}" ]; then
        echo "-1"
        return
    fi

    # Get expiration date from certificate
    local exp_date=$(step certificate inspect "${cert_file}" --format json 2>/dev/null | jq -r '.validity.end')

    if [ -z "${exp_date}" ] || [ "${exp_date}" == "null" ]; then
        echo "-1"
        return
    fi

    # Convert to Unix timestamp and calculate days
    local exp_timestamp=$(date -d "${exp_date}" +%s 2>/dev/null)

    if [ -z "${exp_timestamp}" ]; then
        echo "-1"
        return
    fi

    local now_timestamp=$(date +%s)
    local seconds_until_exp=$((exp_timestamp - now_timestamp))
    local days_until_exp=$((seconds_until_exp / 86400))

    echo "${days_until_exp}"
}

# Get certificate common name
get_cert_common_name() {
    local cert_file=$1
    step certificate inspect "${cert_file}" --format json 2>/dev/null | jq -r '.subject.common_name' || echo "Unknown"
}

# Send Home Assistant notification
send_ha_notification() {
    local title="$1"
    local message="$2"
    local notification_id="pki_cert_expiration"

    bashio::log.info "Sending Home Assistant notification: ${title}"

    local payload
    payload=$(jq -n \
        --arg title "${title}" \
        --arg message "${message}" \
        --arg notification_id "${notification_id}" \
        '{title: $title, message: $message, notification_id: $notification_id}')

    echo "${payload}" | bashio::api.supervisor POST /core/api/services/persistent_notification/create true \
        2>/dev/null || bashio::log.warning "Failed to send HA notification: ${title}"
}

# Create or update Home Assistant sensor entity for certificate
create_ha_sensor() {
    local cert_name="$1"
    local cert_cn="$2"
    local days_remaining="$3"
    local status="$4"
    local is_renewable="$5"

    # Entity ID format: sensor.pki_cert_<cert_name>
    local entity_id="sensor.pki_cert_${cert_name}"

    bashio::log.debug "Creating/updating HA sensor: ${entity_id}"

    # Determine device class and icon based on status
    local icon="mdi:certificate"
    local device_class="timestamp"

    case "${status}" in
        "expired")
            icon="mdi:certificate-outline"
            ;;
        "critical")
            icon="mdi:alert-circle"
            ;;
        "warning")
            icon="mdi:alert"
            ;;
        *)
            icon="mdi:certificate"
            ;;
    esac

    # Calculate expiration timestamp
    local exp_timestamp=$(date -d "+${days_remaining} days" +"%Y-%m-%dT%H:%M:%S+00:00" 2>/dev/null || echo "")

    # Create sensor state via Home Assistant States API
    # The state is the days remaining, attributes contain additional info
    local state_data=$(cat <<EOF
{
  "state": "${days_remaining}",
  "attributes": {
    "unit_of_measurement": "days",
    "friendly_name": "PKI Certificate: ${cert_name}",
    "common_name": "${cert_cn}",
    "status": "${status}",
    "renewable": ${is_renewable},
    "expiration_date": "${exp_timestamp}",
    "icon": "${icon}",
    "device_class": "duration"
  }
}
EOF
)

    # Post state to Home Assistant via Supervisor API
    # This creates/updates the sensor entity
    echo "${state_data}" | bashio::api.supervisor POST "/core/api/states/${entity_id}" 2>/dev/null || \
        bashio::log.debug "Failed to create/update sensor ${entity_id}"
}

# ==============================================================================
# Check All Certificates
# ==============================================================================

CRITICAL_CERTS=()
WARNING_CERTS=()
EXPIRED_CERTS=()

# Primary: leaf certificates in /ssl/ — these are what services actually use
for cert_file in /ssl/*.pem; do
    if [ ! -f "${cert_file}" ]; then
        continue
    fi

    cert_name=$(basename "${cert_file}" .pem)
    days_remaining=$(get_cert_expiration_days "${cert_file}")

    if [ "${days_remaining}" == "-1" ]; then
        bashio::log.debug "Unable to check expiration for ${cert_name}"
        continue
    fi

    cert_cn=$(get_cert_common_name "${cert_file}")

    bashio::log.debug "Certificate ${cert_name} (${cert_cn}): ${days_remaining} days remaining"

    status="good"
    if [ "${days_remaining}" -lt 0 ]; then
        status="expired"
        EXPIRED_CERTS+=("${cert_name}|${cert_cn}|${days_remaining}")
    elif [ "${days_remaining}" -le "${NOTIFY_CRITICAL_DAYS}" ]; then
        status="critical"
        CRITICAL_CERTS+=("${cert_name}|${cert_cn}|${days_remaining}")
    elif [ "${days_remaining}" -le "${NOTIFY_WARNING_DAYS}" ]; then
        status="warning"
        WARNING_CERTS+=("${cert_name}|${cert_cn}|${days_remaining}")
    fi

    # All /ssl/ certs are managed by the addon's auto-renewal
    create_ha_sensor "${cert_name}" "${cert_cn}" "${days_remaining}" "${status}" "true"
done

# Secondary: CA certificates — long-lived, only alert if under 365 days
for cert_file in ${CERT_DIR}/*.crt; do
    if [ ! -f "${cert_file}" ]; then
        continue
    fi

    cert_name="ca_$(basename "${cert_file}" .crt)"
    days_remaining=$(get_cert_expiration_days "${cert_file}")

    if [ "${days_remaining}" == "-1" ]; then
        continue
    fi

    cert_cn=$(get_cert_common_name "${cert_file}")
    bashio::log.debug "CA cert ${cert_name} (${cert_cn}): ${days_remaining} days remaining"

    status="good"
    if [ "${days_remaining}" -lt 0 ]; then
        status="expired"
        EXPIRED_CERTS+=("${cert_name}|${cert_cn}|${days_remaining}")
    elif [ "${days_remaining}" -le 30 ]; then
        status="critical"
        CRITICAL_CERTS+=("${cert_name}|${cert_cn}|${days_remaining}")
    elif [ "${days_remaining}" -le 365 ]; then
        status="warning"
        WARNING_CERTS+=("${cert_name}|${cert_cn}|${days_remaining}")
    fi

    create_ha_sensor "${cert_name}" "${cert_cn}" "${days_remaining}" "${status}" "false"
done

# ==============================================================================
# Send Notifications
# ==============================================================================

# Expired certificates (highest priority)
if [ ${#EXPIRED_CERTS[@]} -gt 0 ]; then
    bashio::log.warning "Found ${#EXPIRED_CERTS[@]} expired certificate(s)"

    message="The following certificates have EXPIRED:\n\n"
    for cert_info in "${EXPIRED_CERTS[@]}"; do
        IFS='|' read -r name cn days <<< "${cert_info}"
        days_expired=$((days * -1))
        message="${message}🔴 **${name}** (${cn})\n   Expired ${days_expired} days ago\n\n"
    done

    message="${message}Please renew these certificates immediately via the PKI Manager web interface."

    send_ha_notification \
        "🔴 PKI Certificate(s) EXPIRED" \
        "${message}" \
        "critical"
fi

# Critical certificates (expiring very soon)
if [ ${#CRITICAL_CERTS[@]} -gt 0 ]; then
    bashio::log.warning "Found ${#CRITICAL_CERTS[@]} certificate(s) expiring soon"

    message="The following certificates are expiring within ${NOTIFY_CRITICAL_DAYS} days:\n\n"
    for cert_info in "${CRITICAL_CERTS[@]}"; do
        IFS='|' read -r name cn days <<< "${cert_info}"
        message="${message}🟠 **${name}** (${cn})\n   ${days} days remaining\n\n"
    done

    # Add renewal info for renewable certificates
    if [[ " ${CRITICAL_CERTS[@]} " =~ " server|" ]] || [[ " ${CRITICAL_CERTS[@]} " =~ " webui|" ]]; then
        message="${message}Server and Web UI certificates can be renewed via:\n"
        message="${message}- PKI Manager > Certificate Expiration > Renew Certificate\n"
        message="${message}- Automatic renewal (if enabled)\n\n"
    fi

    message="${message}Navigate to PKI Manager to review and renew certificates."

    send_ha_notification \
        "⚠️ PKI Certificate(s) Expiring Soon" \
        "${message}" \
        "warning"
fi

# Warning certificates (expiring in warning window)
if [ ${#WARNING_CERTS[@]} -gt 0 ]; then
    bashio::log.info "Found ${#WARNING_CERTS[@]} certificate(s) approaching expiration"

    message="The following certificates will expire within ${NOTIFY_WARNING_DAYS} days:\n\n"
    for cert_info in "${WARNING_CERTS[@]}"; do
        IFS='|' read -r name cn days <<< "${cert_info}"
        message="${message}🟡 **${name}** (${cn})\n   ${days} days remaining\n\n"
    done

    message="${message}Plan certificate renewal to avoid service disruption."

    send_ha_notification \
        "ℹ️ PKI Certificate Expiration Notice" \
        "${message}" \
        "info"
fi

# ==============================================================================
# Summary
# ==============================================================================

if [ ${#EXPIRED_CERTS[@]} -eq 0 ] && [ ${#CRITICAL_CERTS[@]} -eq 0 ] && [ ${#WARNING_CERTS[@]} -eq 0 ]; then
    bashio::log.info "All certificates are valid with sufficient time remaining"
else
    bashio::log.info "Notification check complete:"
    [ ${#EXPIRED_CERTS[@]} -gt 0 ] && bashio::log.warning "  - ${#EXPIRED_CERTS[@]} expired certificate(s)"
    [ ${#CRITICAL_CERTS[@]} -gt 0 ] && bashio::log.warning "  - ${#CRITICAL_CERTS[@]} critical certificate(s)"
    [ ${#WARNING_CERTS[@]} -gt 0 ] && bashio::log.info "  - ${#WARNING_CERTS[@]} warning certificate(s)"
fi
