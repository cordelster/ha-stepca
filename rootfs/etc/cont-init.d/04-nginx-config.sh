#!/usr/bin/with-contenv bashio
# ==============================================================================
# Configure nginx server blocks at runtime.
# - Port 18080 (ingress): always active via nginx.conf, plain HTTP.
#   HA supervisor fronts this and handles its own SSL layer.
# - Port 8099 (external SSL): written into conf.d only when ssl=true
#   and cert/key files exist under /ssl/.
# ==============================================================================

mkdir -p /etc/nginx/conf.d

SSL_ENABLED=$(bashio::config 'ssl')
SSL_CONF=/etc/nginx/conf.d/ssl.conf

if bashio::config.true 'direct_access.ssl'; then
    CERTFILE=$(bashio::config 'direct_access.certfile')
    KEYFILE=$(bashio::config 'direct_access.keyfile')

    if [ ! -f "/ssl/${CERTFILE}" ] || [ ! -f "/ssl/${KEYFILE}" ]; then
        bashio::log.warning "ssl=true but cert/key not found in /ssl/ — skipping external HTTPS"
        rm -f "${SSL_CONF}"
    else
        bashio::log.info "External HTTPS enabled on port 8099 (cert: ${CERTFILE})"
        cat > "${SSL_CONF}" <<EOF
server {
    listen 8099 ssl;
    server_name _;

    ssl_certificate     /ssl/${CERTFILE};
    ssl_certificate_key /ssl/${KEYFILE};
    ssl_protocols       TLSv1.2 TLSv1.3;
    ssl_ciphers         HIGH:!aNULL:!MD5;

    location = / {
        return 302 /cgi-bin/acf/;
    }

    location ~ ^/cgi-bin/acf(/.*)?$ {
        fastcgi_split_path_info ^(/cgi-bin/acf)(/.*)$;
        fastcgi_pass  unix:/var/run/fcgiwrap.socket;
        fastcgi_param SCRIPT_FILENAME /usr/share/acf/www/cgi-bin/acf;
        fastcgi_param SCRIPT_NAME     /cgi-bin/acf;
        fastcgi_param PATH_INFO       \$fastcgi_path_info;
        fastcgi_param QUERY_STRING    \$query_string;
        fastcgi_param REQUEST_METHOD  \$request_method;
        fastcgi_param CONTENT_TYPE    \$content_type;
        fastcgi_param CONTENT_LENGTH  \$content_length;
        fastcgi_param SERVER_PROTOCOL \$server_protocol;
        fastcgi_param REMOTE_ADDR     \$remote_addr;
        fastcgi_param HTTPS           on;
    }
}
EOF
    fi
else
    bashio::log.info "External HTTPS disabled"
    rm -f "${SSL_CONF}"
fi
