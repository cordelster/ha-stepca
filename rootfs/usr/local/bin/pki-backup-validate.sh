#!/usr/bin/with-contenv bashio
# ==============================================================================
# PKI Backup Validation Script
# Validates backup integrity without requiring CA password
# ==============================================================================

set -e

# shellcheck source=/usr/local/lib/stepca-common.sh
. /usr/local/lib/stepca-common.sh

# Configuration
BACKUP_LOCATION="${1:-}"
VALIDATION_LOG="/data/backup-validation.log"
METRICS_DIR="/data/backup-metrics"

# Create metrics directory
mkdir -p "${METRICS_DIR}"

# Logging function
log() {
    local level="$1"
    shift
    local message="$*"
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] [${level}] ${message}" | tee -a "${VALIDATION_LOG}"

    case "${level}" in
        INFO)
            bashio::log.info "${message}"
            ;;
        WARNING)
            bashio::log.warning "${message}"
            ;;
        ERROR)
            bashio::log.error "${message}"
            ;;
    esac
}

# Get backup encryption key
get_backup_password() {
    local password_file="/data/step/password.txt"
    if [ ! -f "${password_file}" ]; then
        log ERROR "CA password file not found: ${password_file}"
        return 1
    fi
    cat "${password_file}"
}

# Find latest backup
find_latest_backup() {
    local backup_dir="$1"

    if [ ! -d "${backup_dir}" ]; then
        log ERROR "Backup directory not found: ${backup_dir}"
        return 1
    fi

    local latest
    latest=$(ls -1t "${backup_dir}"/pki-backup-*.tar.7z 2>/dev/null | head -1)

    if [ -z "${latest}" ]; then
        log WARNING "No backups found in ${backup_dir}"
        return 1
    fi

    echo "${latest}"
}

# Test backup extraction (without actually extracting)
test_extraction() {
    local backup_file="$1"
    local password="$2"

    log INFO "Testing backup archive integrity: $(basename ${backup_file})"

    # Test 7z archive integrity
    if ! 7z t -p"${password}" "${backup_file}" >/dev/null 2>&1; then
        log ERROR "Archive test failed - file may be corrupted or password incorrect"
        return 1
    fi

    log INFO "Archive integrity test passed"
    return 0
}

# Extract backup to temporary location
extract_backup() {
    local backup_file="$1"
    local password="$2"
    local extract_dir="$3"

    log INFO "Extracting backup to temporary location..."

    # Extract 7z archive
    if ! 7z x -p"${password}" -o"${extract_dir}" "${backup_file}" >/dev/null 2>&1; then
        log ERROR "Failed to extract backup archive"
        return 1
    fi

    # Extract tar archive
    if [ -f "${extract_dir}/pki-backup-"*.tar ]; then
        local tar_file
        tar_file=$(ls "${extract_dir}"/pki-backup-*.tar 2>/dev/null | head -1)
        if [ -n "${tar_file}" ]; then
            tar -xf "${tar_file}" -C "${extract_dir}" && rm "${tar_file}"
        fi
    fi

    log INFO "Backup extracted successfully"
    return 0
}

# Verify backup manifest
verify_manifest() {
    local extract_dir="$1"
    local manifest_file="${extract_dir}/BACKUP_MANIFEST.txt"

    if [ ! -f "${manifest_file}" ]; then
        log WARNING "Backup manifest not found"
        return 1
    fi

    log INFO "Backup manifest found"

    # Display backup info
    local backup_date
    backup_date=$(grep "Backup Date:" "${manifest_file}" | cut -d: -f2- | xargs)
    log INFO "  Backup Date: ${backup_date}"

    return 0
}

# Verify critical files presence
verify_critical_files() {
    local extract_dir="$1"
    local all_ok=true

    log INFO "Verifying critical files..."

    # step-ca files
    if [ -f "${extract_dir}/step/secrets/root_ca_key" ]; then
        log INFO "  ✓ Root CA private key present"
    else
        log ERROR "  ✗ Root CA private key MISSING"
        all_ok=false
    fi

    if [ -f "${extract_dir}/step/certs/root_ca.crt" ]; then
        log INFO "  ✓ Root CA certificate present"
    else
        log ERROR "  ✗ Root CA certificate MISSING"
        all_ok=false
    fi

    if [ -f "${extract_dir}/step/config/ca.json" ]; then
        log INFO "  ✓ CA configuration present"
    else
        log WARNING "  ⚠ CA configuration missing"
    fi

    # Intermediate CA (optional)
    if [ -f "${extract_dir}/step/certs/intermediate_ca.crt" ]; then
        log INFO "  ✓ Intermediate CA certificate present"
    fi

    if [ "${all_ok}" = "true" ]; then
        return 0
    else
        return 1
    fi
}

# Verify certificate file formats
verify_certificate_formats() {
    local extract_dir="$1"
    local certs_dir="${extract_dir}/step/certs"
    local all_ok=true

    if [ ! -d "${certs_dir}" ]; then
        log WARNING "Certificates directory not found"
        return 1
    fi

    log INFO "Verifying certificate file formats..."

    # Check all .crt files
    find "${certs_dir}" -name "*.crt" -type f | while read cert_file; do
        local cert_name
        cert_name=$(basename "${cert_file}")

        # Verify it's a valid PEM certificate
        if openssl x509 -in "${cert_file}" -noout -text >/dev/null 2>&1; then
            # Get certificate details
            local subject
            subject=$(openssl x509 -in "${cert_file}" -noout -subject 2>/dev/null | sed 's/subject=//')

            local expiry
            expiry=$(openssl x509 -in "${cert_file}" -noout -enddate 2>/dev/null | cut -d= -f2)

            log INFO "  ✓ ${cert_name}: Valid (${subject}, expires ${expiry})"
        else
            log ERROR "  ✗ ${cert_name}: Invalid or corrupted certificate"
            all_ok=false
        fi
    done

    # Check for expired certificates
    find "${certs_dir}" -name "*.crt" -type f | while read cert_file; do
        if openssl x509 -in "${cert_file}" -noout -checkend 0 >/dev/null 2>&1; then
            : # Certificate is valid
        else
            local cert_name
            cert_name=$(basename "${cert_file}")
            log WARNING "  ⚠ ${cert_name}: Certificate has EXPIRED"
        fi
    done

    if [ "${all_ok}" = "true" ]; then
        return 0
    else
        return 1
    fi
}

# Verify certificate chain
verify_certificate_chain() {
    local extract_dir="$1"
    local root_ca="${extract_dir}/step/certs/root_ca.crt"
    local intermediate_ca="${extract_dir}/step/certs/intermediate_ca.crt"

    if [ ! -f "${root_ca}" ]; then
        log WARNING "Root CA not found for chain verification"
        return 1
    fi

    log INFO "Verifying certificate chain..."

    # Verify root CA is self-signed
    if openssl verify -CAfile "${root_ca}" "${root_ca}" >/dev/null 2>&1; then
        log INFO "  ✓ Root CA is valid and self-signed"
    else
        log ERROR "  ✗ Root CA verification failed"
        return 1
    fi

    # Verify intermediate CA if present
    if [ -f "${intermediate_ca}" ]; then
        if openssl verify -CAfile "${root_ca}" "${intermediate_ca}" >/dev/null 2>&1; then
            log INFO "  ✓ Intermediate CA chain is valid"
        else
            log ERROR "  ✗ Intermediate CA chain verification failed"
            return 1
        fi
    fi

    return 0
}


# Verify JSON configuration files
verify_configuration() {
    local extract_dir="$1"

    log INFO "Verifying configuration files..."

    # Check step-ca config
    if [ -f "${extract_dir}/step/config/ca.json" ]; then
        if jq empty "${extract_dir}/step/config/ca.json" >/dev/null 2>&1; then
            log INFO "  ✓ CA configuration is valid JSON"
        else
            log ERROR "  ✗ CA configuration has invalid JSON"
            return 1
        fi
    fi

    # Check options.json
    if [ -f "${extract_dir}/options.json" ]; then
        if jq empty "${extract_dir}/options.json" >/dev/null 2>&1; then
            log INFO "  ✓ Add-on configuration is valid JSON"
        else
            log ERROR "  ✗ Add-on configuration has invalid JSON"
            return 1
        fi
    fi

    return 0
}

# Calculate backup statistics
calculate_statistics() {
    local extract_dir="$1"

    log INFO "Calculating backup statistics..."

    # Count files
    local file_count
    file_count=$(find "${extract_dir}" -type f | wc -l)
    log INFO "  Total files: ${file_count}"

    # Count certificates
    local cert_count
    cert_count=$(find "${extract_dir}" -name "*.crt" -type f | wc -l)
    log INFO "  Certificates: ${cert_count}"

    # Count private keys
    local key_count
    key_count=$(find "${extract_dir}" -name "*_key" -o -name "*.key" -type f | wc -l)
    log INFO "  Private keys: ${key_count}"

    # Calculate total size
    local total_size
    total_size=$(du -sh "${extract_dir}" 2>/dev/null | cut -f1)
    log INFO "  Extracted size: ${total_size}"
}

# Record validation metrics
record_metrics() {
    local backup_file="$1"
    local validation_result="$2"

    local timestamp
    timestamp=$(date +%s)

    local backup_name
    backup_name=$(basename "${backup_file}")

    local backup_size
    backup_size=$(du -m "${backup_file}" 2>/dev/null | cut -f1)

    local metrics_file="${METRICS_DIR}/validation-$(date +%Y%m%d).json"

    # Append validation result
    cat >> "${metrics_file}" <<EOF
{"timestamp":${timestamp},"backup":"${backup_name}","size_mb":${backup_size},"result":"${validation_result}"}
EOF

    # Keep only last 30 days
    find "${METRICS_DIR}" -name "validation-*.json" -mtime +30 -delete 2>/dev/null || true
}

# Send Home Assistant notification
send_ha_notification() {
    local title="$1"
    local message="$2"
    local result="$3"

    # Skip if not running under Home Assistant Supervisor
    if [ -z "${SUPERVISOR_TOKEN}" ]; then
        return 0
    fi

    local payload
    payload=$(cat <<EOF
{
  "title": "${title}",
  "message": "${message}",
  "notification_id": "pki_backup_validation_${result}"
}
EOF
)

    curl -s -X POST \
        -H "Authorization: Bearer ${SUPERVISOR_TOKEN}" \
        -H "Content-Type: application/json" \
        -d "${payload}" \
        "http://supervisor/core/api/services/persistent_notification/create" >/dev/null 2>&1
}

# Update Home Assistant entity
update_ha_entity() {
    local result="$1"
    local backup_name="$2"

    # Skip if not running under Home Assistant Supervisor
    if [ -z "${SUPERVISOR_TOKEN}" ]; then
        return 0
    fi

    local timestamp
    timestamp=$(date -u +"%Y-%m-%dT%H:%M:%SZ")

    local attributes
    attributes=$(cat <<EOF
{
  "friendly_name": "PKI Backup Validation Status",
  "icon": "mdi:backup-restore",
  "last_validated_backup": "${backup_name}",
  "last_validation_time": "${timestamp}"
}
EOF
)

    local payload
    payload=$(cat <<EOF
{
  "state": "${result}",
  "attributes": ${attributes}
}
EOF
)

    curl -s -X POST \
        -H "Authorization: Bearer ${SUPERVISOR_TOKEN}" \
        -H "Content-Type: application/json" \
        -d "${payload}" \
        "http://supervisor/core/api/states/sensor.pki_backup_validation_status" >/dev/null 2>&1
}

# Main validation function
validate_backup() {
    local backup_file="$1"
    local password="$2"

    local backup_name
    backup_name=$(basename "${backup_file}")

    log INFO "=== Starting Backup Validation: ${backup_name} ==="

    # Test archive integrity first (fast)
    if ! test_extraction "${backup_file}" "${password}"; then
        log ERROR "Backup validation FAILED: Archive integrity test failed"
        record_metrics "${backup_file}" "failed"
        update_ha_entity "failed" "${backup_name}"
        send_ha_notification "Backup Validation Failed" "Archive integrity test failed for ${backup_name}" "failed"
        return 1
    fi

    # Create temporary extraction directory
    local temp_dir
    temp_dir=$(mktemp -d)
    trap "rm -rf ${temp_dir}" EXIT

    # Extract backup
    if ! extract_backup "${backup_file}" "${password}" "${temp_dir}"; then
        log ERROR "Backup validation FAILED: Extraction failed"
        record_metrics "${backup_file}" "failed"
        update_ha_entity "failed" "${backup_name}"
        send_ha_notification "Backup Validation Failed" "Extraction failed for ${backup_name}" "failed"
        return 1
    fi

    local validation_passed=true

    # Run all verification checks
    verify_manifest "${temp_dir}" || validation_passed=false
    verify_critical_files "${temp_dir}" || validation_passed=false
    verify_certificate_formats "${temp_dir}" || validation_passed=false
    verify_certificate_chain "${temp_dir}" || validation_passed=false
    verify_configuration "${temp_dir}" || validation_passed=false

    # Calculate statistics
    calculate_statistics "${temp_dir}"

    # Record results
    if [ "${validation_passed}" = "true" ]; then
        log INFO "=== Backup Validation PASSED: ${backup_name} ==="
        record_metrics "${backup_file}" "passed"
        update_ha_entity "passed" "${backup_name}"
        send_ha_notification "Backup Validation Passed" "Backup ${backup_name} validated successfully" "passed"
        return 0
    else
        log ERROR "=== Backup Validation FAILED: ${backup_name} ==="
        record_metrics "${backup_file}" "failed"
        update_ha_entity "failed" "${backup_name}"
        send_ha_notification "Backup Validation Failed" "Validation errors detected in ${backup_name}" "failed"
        return 1
    fi
}

# Main execution
main() {
    log INFO "PKI Backup Validation Script Started"

    # Get backup password
    local password
    password=$(get_backup_password)
    if [ $? -ne 0 ]; then
        log ERROR "Cannot validate backups without encryption key"
        exit 1
    fi

    # Determine backup location
    local backup_dir
    if [ -n "${BACKUP_LOCATION}" ]; then
        backup_dir="${BACKUP_LOCATION}"
    else
        local addon_slug
        addon_slug=$(stepca_addon_slug)
        backup_dir="/addon_configs/${addon_slug}/backups"
    fi

    if [ -z "${backup_dir}" ]; then
        log ERROR "No backup directory found or specified"
        exit 1
    fi

    log INFO "Searching for backups in: ${backup_dir}"

    # Find latest backup
    local latest_backup
    latest_backup=$(find_latest_backup "${backup_dir}")
    if [ $? -ne 0 ]; then
        log ERROR "No backups found to validate"
        exit 1
    fi

    # Validate the backup
    validate_backup "${latest_backup}" "${password}"
    exit $?
}

# Run main function
main "$@"
