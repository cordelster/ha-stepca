#!/usr/bin/with-contenv bashio
# ==============================================================================
# PKI Encrypted Backup Script
# Creates a 7z-encrypted archive of /data/step using the CA password
# Saves to /config/stepca/backups/ — survives addon reinstall
# ==============================================================================

set -e

# shellcheck source=/usr/local/lib/stepca-common.sh
. /usr/local/lib/stepca-common.sh

BACKUP_TIMESTAMP=$(date +%Y%m%d_%H%M%S)
BACKUP_NAME="pki-backup-${BACKUP_TIMESTAMP}.tar.7z"
PASSWORD_FILE="/data/step/password.txt"

BACKUP_ENABLED=$(bashio::config 'backup.backup_enabled')
BACKUP_RETENTION=$(bashio::config 'backup.backup_retention_count')
BACKUP_LOCATION=$(bashio::config 'backup.backup_location')
ADDON_SLUG=$(stepca_addon_slug)

case "${BACKUP_LOCATION}" in
    share) BACKUP_DEST="/share/stepca/backups" ;;
    *)     BACKUP_DEST="/addon_configs/${ADDON_SLUG}/backups" ;;
esac

if [ "${BACKUP_ENABLED}" != "true" ]; then
    bashio::log.info "Backup disabled in configuration, skipping."
    exit 0
fi

if [ ! -f "${PASSWORD_FILE}" ]; then
    bashio::log.error "CA password file not found: ${PASSWORD_FILE}"
    bashio::log.error "CA must be initialized before running backups."
    exit 1
fi

BACKUP_PASSWORD=$(cat "${PASSWORD_FILE}")
mkdir -p "${BACKUP_DEST}"

bashio::log.info "Starting encrypted PKI backup..."

TEMP_DIR=$(mktemp -d)
trap "rm -rf ${TEMP_DIR}" EXIT

# Collect step-ca data
cp -a /data/step "${TEMP_DIR}/"
bashio::log.info "  - step-ca data collected"

# Backup manifest
cat > "${TEMP_DIR}/BACKUP_MANIFEST.txt" <<EOF
PKI Backup Manifest
===================
Date:     $(date -u +"%Y-%m-%d %H:%M:%S UTC")
Hostname: $(hostname)

Contents:
$(find "${TEMP_DIR}" -type f | sed "s|${TEMP_DIR}/||" | sort)

Root CA Key:          $([ -f "${TEMP_DIR}/step/secrets/root_ca_key" ] && echo "PRESENT" || echo "MISSING")
Intermediate CA Key:  $([ -f "${TEMP_DIR}/step/secrets/intermediate_ca_key" ] && echo "PRESENT" || echo "MISSING")
CA Config:            $([ -f "${TEMP_DIR}/step/config/ca.json" ] && echo "PRESENT" || echo "MISSING")

To restore: place this archive as /config/stepca/pki-restore.tar.7z
            and place password.txt alongside it, then restart the addon.
EOF

# Encrypt and archive
cd "${TEMP_DIR}"
tar -cf - . | 7z a -si -p"${BACKUP_PASSWORD}" -mhe=on -t7z \
    "${BACKUP_DEST}/${BACKUP_NAME}" > /dev/null

BACKUP_SIZE=$(du -h "${BACKUP_DEST}/${BACKUP_NAME}" | cut -f1)
bashio::log.info "Backup created: ${BACKUP_NAME} (${BACKUP_SIZE})"

# Retention policy
BACKUP_COUNT=$(ls -1 "${BACKUP_DEST}"/pki-backup-*.tar.7z 2>/dev/null | wc -l)
if [ "${BACKUP_COUNT}" -gt "${BACKUP_RETENTION}" ]; then
    DELETE_COUNT=$((BACKUP_COUNT - BACKUP_RETENTION))
    bashio::log.info "Removing ${DELETE_COUNT} old backup(s)..."
    ls -1t "${BACKUP_DEST}"/pki-backup-*.tar.7z \
        | tail -n "${DELETE_COUNT}" \
        | while read -r old_backup; do
            bashio::log.info "  - Deleting: $(basename "${old_backup}")"
            rm -f "${old_backup}"
        done
fi

bashio::log.info "Backup complete. Total backups: $(ls -1 "${BACKUP_DEST}"/pki-backup-*.tar.7z 2>/dev/null | wc -l)"
