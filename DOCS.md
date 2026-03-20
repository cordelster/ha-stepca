# Alpine PKI Documentation

## Overview

This add-on provides a complete PKI (Public Key Infrastructure):

  **step-ca**: A modern certificate authority for automated certificate management

## Architecture

### Service Components

The add-on runs multiple services using s6-overlay:

1. **step-ca** (Port 443)
   - Provides certificate authority functionality
   - Handles certificate issuance, renewal, and revocation
   - Stores data in `/data/step`


2. **Alpine ACF** 
   - Provides basic certificate/services management


## Configuration Details

### Certificate Authority Settings

- **ca_name**: The display name for your certificate authority
- **ca_dns**: DNS hostname for accessing the CA (used in certificates)
- **ca_provisioner**: Name of the default provisioner for certificate requests

### Step-by-Step Setup

1. **Configure the addon**
   - Set the hostname and domain
   - Set the user and password for the ACF UI
   - Add extra certs for any services local to HA if you want them to carry their own DNS host name.
   - By default ACF is only available via ingress

2. **Initialize the CA** 
   - Start the addon and login via ingress
   - Select Step CA from the menu
   - Fill out your ROOT CA information

2. **Generate Server Certificate**
   - Your initial certificates are auto generated and placed in the ssl/ folder

4. **Export Root CA**
   - You can download your Root certificate to import to all your ddevices from the ACF webUI


## Security Considerations

### Mutual TLS


### Best Practices

1. **Backup `/data` regularly** - Contains your Root CA and all keys
2. **Rotate certificates before expiration** - Set up monitoring
3. **Use strong passwords** - For CA initialization
4. **Limit network access** - Firewall rules for ports 443 and 5696
5. **Monitor audit logs** - Track certificate operations and key requests

## Planned Features

### Automated Operations
- Automatic backup integration
- Health monitoring

## API Access

See [step-ca documentation](https://smallstep.com/docs/step-ca) for API details.

## Advanced Configuration

### Custom Certificate Templates

Edit step-ca provisioners` to customize:
- Certificate validity periods
- Key usage constraints
- Extended key usage
- Subject alternative names


## Backup and Recovery

**CAUTION**: The /data directory contains critical security materials including the Root CA private key. Loss of this data is catastrophic and unrecoverable. Implement a backup strategy immediately.

### Automated Backup System

Version 0.0.6 includes a comprehensive automated backup system with secure UUID-based encryption key management.

#### Backup Encryption Key Management

**IMPORTANT**: The backup encryption key is managed separately via the Backup Manager ACF module, NOT in the add-on configuration. This ensures:
- Strong, cryptographically secure UUID-based keys
- Secure server-side storage with proper permissions
- Role-based access control (ADMIN only)
- One-time key display at generation
- Key reset capability with old key archival

#### Initial Setup - Generate Encryption Key

Before backups can run, you must generate an encryption key:

1. Navigate to the Web UI: `https://[addon-ip]:8099`
2. Log in with admin credentials
3. Go to: **Backup Management > Encryption Key > Generate Key**
4. **CRITICAL**: Copy the displayed UUID key to a secure location
5. The key will **NEVER be shown again**


#### Backup Configuration

Configure backup schedule and retention in the add-on configuration:

**Backup Locations**:
- `config` - Stores backups in `/config/pki-backups` (accessible via Home Assistant configuration)
- `share` - Stores backups in `/share/pki-backups` (accessible via Samba/NFS shares)
- `addon_config` - Stores backups in `/data/backups` (within add-on data directory)

#### Encryption Key Operations

**Generate New Key** (first time setup):
- Navigate to: Backup Management > Encryption Key > Generate Key
- UUID key is generated and displayed once
- Key stored at `/data/backup/encryption.key` (chmod 600)
- Metadata stored at `/data/backup/key-metadata.json`

**Reset Key** (if key is lost or compromised):
- Navigate to: Backup Management > Encryption Key > Reset Key
- Type `CONFIRM_RESET` to confirm
- Old key archived to `/data/backup/encryption.key.YYYYMMDD_HHMMSS.old`
- New key generated and displayed once
- **WARNING**: Old backups cannot be restored without the old key

**Import Key** (for migration or recovery):
- Navigate to: Backup Management > Encryption Key > Import Key
- Paste the UUID key
- Existing key backed up if present
- Imported key becomes active

**Check Key Status**:
- Navigate to: Backup Management > Encryption Key > Key Status
- Shows if key exists and metadata
- Does NOT display the actual key


#### Backup Schedule

Backups are automatically performed on a periodic schedule:
- Initial backup runs 5 minutes after add-on startup
- Subsequent backups occur at the configured interval
- Retention policy automatically removes old backups when the count exceeds the configured limit

#### What is Backed Up

Each backup archive contains:
- `/data/step/` - step-ca data (Root CA, certificates, configuration)
- `/data/webui/` - Web UI user data
- `/data/options.json` - Add-on configuration
- `BACKUP_MANIFEST.txt` - Backup metadata and file inventory

#### Backup Files

Each backup is:
- Compressed using tar
- Encrypted with 7z using AES-256
- Password-protected (requires backup_password to extract)
- Header-encrypted (filenames hidden from inspection)


### Backup Restoration

**WARNING**: Restoration will REPLACE all current PKI data. Services will be stopped during restoration.

#### Web UI Restoration (Recommended)

**List Available Backups**:
1. Navigate to: Backup Management > Backup Operations > List Backups
2. View all backups across all configured locations
3. See filename, size, date, and location for each backup

**Upload Backup Archive**:
1. Navigate to: Backup Management > Restoration > Upload Backup
2. Select backup file from your local computer
3. Upload to recovery directory `/data/backup/recovery/`
4. Use for restoring backups from external storage

**Inspect Backup Contents**:
1. Navigate to: Backup Management > Restoration > Inspect Backup
2. Select backup file to inspect
3. View file listing without extracting
4. Verify backup integrity before restoration
5. Uses current encryption key or displays error if key mismatch

**Restore from Backup**:
1. Navigate to: Backup Management > Restoration > Restore Backup
2. Select backup file
3. Choose restoration options (full or selective)
4. Confirm restoration
5. Services automatically stopped, data restored, permissions fixed, services restarted
6. View restoration log for verification

### Backup Security

**WARNING**: Backup archives contain highly sensitive cryptographic material including Root CA private keys.


## References

- [Smallstep step-ca](https://smallstep.com/docs/step-ca)
- [Home Assistant Add-on Security](https://developers.home-assistant.io/docs/add-ons/security)
