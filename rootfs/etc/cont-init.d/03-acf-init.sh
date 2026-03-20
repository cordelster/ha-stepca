#!/usr/bin/with-contenv bashio
# ==============================================================================
# Home Assistant Add-on: Alpine PKI & KMS
# Initialize ACF configuration
# ==============================================================================

bashio::log.info "Initializing ACF configuration..."

# Ensure ACF directories exist
mkdir -p /etc/acf/skins

# ==============================================================================
# ACF Configuration File
# ==============================================================================

# Create ACF configuration if it doesn't exist
if [ ! -f /etc/acf/acf.conf ]; then
    bashio::log.info "Creating /etc/acf/acf.conf..."

    cat > /etc/acf/acf.conf << 'EOF'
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
sessiontimeout=30
lockouttime=30
lockouteventlimit=10

# ACF is skinnable - this specifies the active skin
skin=/skins/wik

# Authentication methods
authenticator=authenticator-plaintext

# Home page for web access
home=/stepca/status

EOF
fi

# ==============================================================================
# Verify Admin User
# ==============================================================================

WEBUI_ENABLED=$(bashio::config 'web_ui.webui_enabled')
WEBUI_ADMIN_USERNAME=$(bashio::config 'web_ui.webui_admin_username')

if [ "${WEBUI_ENABLED}" == "true" ]; then
    if [ -f /etc/acf/passwd ]; then
        # Verify the admin user has the ADMIN role
        if grep -q "^${WEBUI_ADMIN_USERNAME}:" /etc/acf/passwd; then
            # Check format: username:hash:description:ROLE
            if ! grep -q "^${WEBUI_ADMIN_USERNAME}:.*:.*:ADMIN$" /etc/acf/passwd; then
                bashio::log.warning "Admin user exists but ADMIN role not properly set"
                bashio::log.info "Admin user role format: $(grep "^${WEBUI_ADMIN_USERNAME}:" /etc/acf/passwd)"
            else
                bashio::log.info "Admin user '${WEBUI_ADMIN_USERNAME}' has ADMIN role ✓"
            fi
        else
            bashio::log.error "Admin user '${WEBUI_ADMIN_USERNAME}' not found in /etc/acf/passwd"
        fi
    else
        bashio::log.error "/etc/acf/passwd does not exist!"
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
chmod 600 /etc/acf/passwd 2>/dev/null || true

bashio::log.info "ACF configuration complete"
