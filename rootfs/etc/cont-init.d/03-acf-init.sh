#!/usr/bin/with-contenv bashio
# ==============================================================================
# Home Assistant Add-on: Alpine PKI & KMS
# Initialize ACF configuration
# ==============================================================================

bashio::log.info "Initializing ACF configuration..."

DIRECT_ACCESS_ENABLED=$(bashio::config 'direct_access.enabled')
SESSION_TIMEOUT=$(bashio::config 'direct_access.session_timeout' '3600')
if [ "${DIRECT_ACCESS_ENABLED}" = "true" ]; then
    DIRECT_ACCESS_USERNAME=$(bashio::config 'direct_access.username' '')
fi

# Ensure ACF directories exist
mkdir -p /etc/acf/skins

# ==============================================================================
# ACF Configuration File
# ==============================================================================

# Create ACF configuration if it doesn't exist
if [ ! -f /etc/acf/acf.conf ]; then
    bashio::log.info "Creating /etc/acf/acf.conf..."

    cat > /etc/acf/acf.conf << EOF
# Alpine Configuration Framework Configuration

# Directories where the application resides
# appdir, libdir, and skindir may be comma-separated lists
#  paths are checked from left to right
#  for .lua and .lsp files - the first found file will be used
#  for .roles and .menu files - all files will be combined
appdir=/usr/share/acf/app/
libdir=/usr/share/acf/lib/,/usr/local/lib/
wwwdir=/usr/share/acf/www/
staticdir=/skins/static/
skindir=/skins/,/userskins/

# sessiondir is where the session state files are stored
sessiondir=/tmp/

# logfile - if undefined will log with system logger
logfile = /var/log/acf.log

# Session parameters
sessiontimeout=${SESSION_TIMEOUT}
lockouttime=30
lockouteventlimit=10

# ACF is skinnable - this specifies the active skin
skin=/skins/wik

# Authentication methods
authenticator=authenticator-plaintext

# Home page for web access
home=/stepca/status

# Persistent confdir — ACF stores passwd here; fs.is_file() uses lstat and
# returns false for symlinks, so we point directly at the real /data path.
confdir=/data/acf/

EOF
fi

# Ensure confdir is set even when acf.conf already exists (upgrade path)
if ! grep -q "^confdir=" /etc/acf/acf.conf 2>/dev/null; then
    echo "confdir=/data/acf/" >> /etc/acf/acf.conf
fi

# ==============================================================================
# Verify Admin User
# ==============================================================================

if [ "${DIRECT_ACCESS_ENABLED}" == "true" ]; then
    if [ -f /data/acf/passwd ]; then
        if grep -q "^${DIRECT_ACCESS_USERNAME}:" /data/acf/passwd; then
            if ! grep -q "^${DIRECT_ACCESS_USERNAME}:.*:.*:ADMIN$" /data/acf/passwd; then
                bashio::log.warning "Direct access admin exists but ADMIN role not properly set"
            else
                bashio::log.info "Direct access admin '${DIRECT_ACCESS_USERNAME}' has ADMIN role ✓"
            fi
        else
            bashio::log.error "Direct access admin '${DIRECT_ACCESS_USERNAME}' not found in /data/acf/passwd"
        fi
    else
        bashio::log.error "/data/acf/passwd does not exist!"
    fi
fi

# ==============================================================================
# List Available Modules (for debugging)
# ==============================================================================

bashio::log.info "Available ACF modules:"
for module_dir in /usr/share/acf/app/*/; do
    if [ -d "$module_dir" ]; then
        module_name=$(basename "$module_dir")

        # Check for required files
        menu_file="${module_dir}${module_name}.menu"
        roles_file="${module_dir}${module_name}.roles"
        controller_file="${module_dir}${module_name}-controller.lua"
        model_file="${module_dir}${module_name}-model.lua"

        if [ -f "$menu_file" ] && [ -f "$roles_file" ]; then
            bashio::log.info "  ✓ $module_name (menu + roles present)"
        elif [ -f "$controller_file" ] || [ -f "$model_file" ]; then
            # Has app code but is missing menu/roles — genuinely incomplete
            bashio::log.warning "  ✗ $module_name (missing files)"
            [ ! -f "$menu_file" ] && bashio::log.warning "    - Missing: ${module_name}.menu"
            [ ! -f "$roles_file" ] && bashio::log.warning "    - Missing: ${module_name}.roles"
        else
            bashio::log.debug "  - $module_name (library/support module, no menu expected)"
        fi
    fi
done

# Set proper permissions
chmod 644 /etc/acf/acf.conf 2>/dev/null || true
chmod 600 /data/acf/passwd 2>/dev/null || true

bashio::log.info "ACF configuration complete"
