#!/usr/bin/with-contenv bashio

# ==============================================================================
# HA stepCA Add-on — Initial startup and system configuration
# ==============================================================================

set -e

export STEPPATH=/data/step

# shellcheck source=/usr/local/lib/stepca-common.sh
. /usr/local/lib/stepca-common.sh

bashio::log.info "Starting HA stepCA..."

# =======================================================================
# Read Configuration
# =======================================================================

HOSTNAME=$(bashio::config 'hostname')
DOMAIN_NAME=$(bashio::config 'domain_name')
DIRECT_ACCESS_ENABLED=$(bashio::config 'direct_access.enabled')
DIRECT_ACCESS_USERNAME=$(bashio::config 'direct_access.username')
DIRECT_ACCESS_PASSWORD=$(bashio::config 'direct_access.password')

bashio::log.info "System: ${HOSTNAME}.${DOMAIN_NAME}"

# ==============================================================================
# Create Directory Structure
# ==============================================================================

mkdir -p /data/step/certs /data/step/secrets /data/step/config
mkdir -p /data/webui/users

# ============================================================================
# CA Initialization / Restore
# ============================================================================

ADDON_SLUG=$(stepca_addon_slug)
STEPCA_CONFIG_DIR="/addon_configs/${ADDON_SLUG}"
RESTORE_PASS="${STEPCA_CONFIG_DIR}/password.txt"

mkdir -p "${STEPCA_CONFIG_DIR}"

# Find any .7z bundle placed directly in the addon_config dir (not in backups/)
RESTORE_BUNDLE=$(find "${STEPCA_CONFIG_DIR}" -maxdepth 1 -name "*.7z" | head -1)

if stepca_is_initialized; then
    bashio::log.info "CA already initialized"
else
    if [ -n "${RESTORE_BUNDLE}" ] && [ -f "${RESTORE_PASS}" ]; then
        # --------------------------------------------------------------------
        # RESTORE PATH
        # User places any .7z bundle + password.txt in /addon_configs/<slug>/.
        # password.txt is deleted from the exposed location after restore.
        # --------------------------------------------------------------------
        bashio::log.info "Restore bundle found — restoring CA from backup..."
        bashio::log.info "Bundle: ${RESTORE_BUNDLE}"

        RESTORE_PASSWORD=$(cat "${RESTORE_PASS}")

        TEMP_DIR=$(mktemp -d)
        if 7z x -p"${RESTORE_PASSWORD}" -so "${RESTORE_BUNDLE}" 2>/dev/null \
                | tar -xf - -C "${TEMP_DIR}"; then

            [ -d "${TEMP_DIR}/step" ] && cp -a "${TEMP_DIR}/step/." /data/step/
            rm -rf "${TEMP_DIR}"

            # Validate restore — ca.json must now exist
            if stepca_is_initialized; then
                # Secure cleanup — password.txt removed from exposed location
                rm -f "${RESTORE_PASS}"
                # Move bundle to backups/ so it won't re-trigger on next restart
                mkdir -p "${STEPCA_CONFIG_DIR}/backups"
                mv "${RESTORE_BUNDLE}" \
                    "${STEPCA_CONFIG_DIR}/backups/$(basename "${RESTORE_BUNDLE}").restored-$(date +%Y%m%d_%H%M%S)"
                bashio::log.info "CA restored and validated — password.txt removed from addon_configs"
            else
                rm -rf "${TEMP_DIR}"
                bashio::log.error "Restore appeared to succeed but ca.json not found — aborting"
                exit 1
            fi
        else
            rm -rf "${TEMP_DIR}"
            bashio::log.error "Failed to decrypt restore bundle — check password.txt is correct"
            exit 1
        fi
    elif [ -n "${RESTORE_BUNDLE}" ] && [ ! -f "${RESTORE_PASS}" ]; then
        bashio::log.error "Restore bundle found but password.txt is missing from addon_configs"
        bashio::log.error "Place password.txt alongside the bundle and restart."
        exit 1
    else
        bashio::log.info "CA not initialized — use the Web UI to complete setup"
    fi
fi

# Ensure correct ownership before services start
chown -R step-ca:step-ca /data/step

# Write runtime config for the ACF stepca module
mkdir -p /usr/share/acf/app/stepca
cat > /usr/share/acf/app/stepca/stepca.conf <<EOF
STEPPATH="/data/step"
STEPPORT="443"
EOF

# =======================================================================
# Configure ACF Web UI User
# =======================================================================

bashio::log.info "Configuring ACF users..."

# Persist ACF passwd in /data so users survive addon updates
mkdir -p /data/acf
if [ ! -f /data/acf/passwd ]; then
    touch /data/acf/passwd
fi
chmod 600 /data/acf/passwd
# Symlink so ACF reads/writes the persistent copy
mkdir -p /etc/acf
ln -sf /data/acf/passwd /etc/acf/passwd

# Ephemeral HA ingress service account — random password regenerated each start
INGRESS_PASS=$(openssl rand -hex 16)
printf '%s' "${INGRESS_PASS}" > /run/ingress-token
chmod 600 /run/ingress-token
INGRESS_HASH=$(openssl passwd -1 "${INGRESS_PASS}")
{ grep -v '^ha-admin:' /data/acf/passwd 2>/dev/null || true; \
  echo "ha-admin:${INGRESS_HASH}:HA Ingress Admin:ADMIN"; } > /tmp/acf-passwd.tmp
mv /tmp/acf-passwd.tmp /data/acf/passwd
chmod 600 /data/acf/passwd
bashio::log.info "ACF HA ingress auto-login account configured"

# Direct access admin account — only needed when external HTTPS is enabled
if [ "${DIRECT_ACCESS_ENABLED}" == "true" ]; then
    if [ -n "${DIRECT_ACCESS_PASSWORD}" ]; then
        PASSWORD_HASH=$(openssl passwd -1 "${DIRECT_ACCESS_PASSWORD}")
        { grep -v "^${DIRECT_ACCESS_USERNAME}:" /data/acf/passwd 2>/dev/null || true; \
          echo "${DIRECT_ACCESS_USERNAME}:${PASSWORD_HASH}:Direct Access Admin:ADMIN"; } > /tmp/acf-passwd.tmp
        mv /tmp/acf-passwd.tmp /data/acf/passwd
        chmod 600 /data/acf/passwd
        bashio::log.info "ACF direct access admin configured: ${DIRECT_ACCESS_USERNAME}"
    else
        bashio::log.warning "direct_access.enabled=true but no password set — direct access admin not configured"
    fi
fi

# ==============================================================================
# Initialization Complete
# ==============================================================================

bashio::log.info "stepCA initialization complete - services will start"
