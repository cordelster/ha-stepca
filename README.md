# Alpine PKI Add-on for Home Assistant

A high-performance, containerized PKI with Alpine Configuration Framework (ACF) web interface. Provides certificate lifecycle management.

## Features

- **PKI/Certificate Authority**: Modern, fast certificate issuance and revocation using step-ca (Smallstep)
- **Alpine ACF Web Interface**: Professional MVC-based web UI for certificate and key management
- **Role-Based Access Control**: Admin, Operator, User, and ReadOnly roles

## Installation

1. Add this repository to your Home Assistant instance
2. Install the "Alpine PKI" add-on
3. **IMPORTANT**: Configure all required options before first start (see Configuration section)
4. Start the add-on

## Configuration

**NOTE**: The add-on requires configuration before first startup. Options are organized into logical sections in the Home Assistant UI.

### Essential Configuration (Required Before First Start)

| Setting | Required | Description |
|---------|----------|-------------|
| **System** | | |
| Hostname | Yes | Server hostname (e.g., `pki-server`) |
| Domain Name | Yes | Domain name (e.g., `home.local`) |
| **CA Mode** | | |
| CA Mode | Yes | Choose `generate` (new CA) or `import` (existing CA) |
| **Generate Mode** | | |
| CA Name | Yes | Certificate Authority display name |
| Organization | Yes | Organization name for certificates |
| Country Code | Yes | Two-letter country code (e.g., US) |
| **Import Mode** | | |
| Root CA Certificate | If importing | PEM-encoded Root CA certificate |
| Root CA Private Key | If importing | PEM-encoded Root CA private key |
| **Web UI** | | |
| Admin Password | If Web UI enabled | **Required** for web UI access |

### Quick Start Configuration

For most users, the default configuration with these changes is sufficient:

1. Set `hostname` to your desired server name
2. Set `domain_name` to match your network
3. Set `webui_admin_password` (required for web access)
4. Leave other options at defaults

**For complete configuration reference**, see [CONFIGURATION.md](CONFIGURATION.md).

### Configuration Sections

The add-on organizes configuration into these sections:

- **System Configuration**: Hostname and domain settings
- **CA Configuration**: Generate new or import existing CA
- **Server Certificates**: Automatic certificate generation
- **Web UI Settings**: Administrative access configuration
- **Logging**: Verbosity settings


### ACF Web Interface

The add-on provides two ACF modules:

**PKI Manager** - Certificate Authority operations:
- View CA status and hierarchy
- List and inspect certificates
- Create certificates from templates
- Revoke certificates
- View audit logs

## Ports

- **443**: step-ca PKI/Certificate Authority service


## Support

For issues and feature requests, please visit the [GitHub repository](https://github.com/cordelster/ha-pki-ca).

## License

See LICENSE file for details.
