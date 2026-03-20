#!/usr/bin/with-contenv bashio
# ==============================================================================
# PKI Manual Restore Script
# For manual restoration from the command line inside the container.
#
# Automated restore at startup: place any .7z bundle + password.txt
# in /addon_configs/<slug>/ and restart the addon — 00-pki-setup.sh handles it.
#
# Usage: pki-restore.sh <backup-file> <password>
# ==============================================================================

set -e

# shellcheck source=/usr/local/lib/stepca-common.sh
. /usr/local/lib/stepca-common.sh

BACKUP_DIR="/addon_configs/$(stepca_addon_slug)/backups"

if [ $# -lt 1 ]; then
    bashio::log.error "Usage: pki-restore.sh <backup-file> <password>"
    bashio::log.info ""
    bashio::log.info "Available backups in ${BACKUP_DIR}/:"
    ls -lh "${BACKUP_DIR}"/pki-backup-*.tar.7z 2>/dev/null \
        | awk '{print "  " $NF " (" $5 ")"}' \
        || bashio::log.info "  No backups found"
    exit 1
fi

BACKUP_FILE="$1"

# Resolve path if only filename given
if [ ! -f "${BACKUP_FILE}" ]; then
    if [ -f "${BACKUP_DIR}/${BACKUP_FILE}" ]; then
        BACKUP_FILE="${BACKUP_DIR}/${BACKUP_FILE}"
    else
        bashio::log.error "Backup file not found: ${BACKUP_FILE}"
        exit 1
    fi
fi

# Password: CLI argument only — never read from an exposed file
if [ -n "$2" ]; then
    RESTORE_PASSWORD="$2"
else
    bashio::log.error "Password required as second argument."
    bashio::log.error "Usage: pki-restore.sh <backup-file> <password>"
    exit 1
fi

bashio::log.warning "========================================"
bashio::log.warning "PKI MANUAL RESTORE"
bashio::log.warning "This will REPLACE all current CA data!"
bashio::log.warning "Backup: ${BACKUP_FILE}"
bashio::log.warning "========================================"

# Stop step-ca
rc-service step-ca stop 2>/dev/null || true
sleep 2

# Safety backup of current data
SAFETY_BACKUP="/tmp/pki-safety-backup-$(date +%Y%m%d_%H%M%S).tar.gz"
tar -czf "${SAFETY_BACKUP}" -C /data/step . 2>/dev/null || true
bashio::log.info "Safety backup: ${SAFETY_BACKUP}"

# Extract
TEMP_DIR=$(mktemp -d)
trap "rm -rf ${TEMP_DIR}" EXIT

bashio::log.info "Extracting backup..."
7z x -p"${RESTORE_PASSWORD}" -so "${BACKUP_FILE}" 2>/dev/null \
    | tar -xf - -C "${TEMP_DIR}"

# Restore
rm -rf /data/step
if [ -d "${TEMP_DIR}/step" ]; then
    cp -a "${TEMP_DIR}/step" /data/
    bashio::log.info "  - step-ca data restored"
fi

# Fix permissions
chown -R step-ca:step-ca /data/step
chmod -R 600 /data/step/secrets/* 2>/dev/null || true

# Restart
rc-service step-ca start || bashio::log.warning "step-ca not started — check logs"

bashio::log.info "========================================"
bashio::log.info "Restore complete"
bashio::log.info "Safety backup at: ${SAFETY_BACKUP}"
bashio::log.info "========================================"
