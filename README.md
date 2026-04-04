# TrueNAS Config Backup

A shell script for automating TrueNAS configuration backups. At its core, it backs up the TrueNAS configuration database and the encryption secret required to decrypt sensitive values stored within it — mimicking the export functionality available in the web interface. Backups can optionally be encrypted with GPG. See the accompanying [post](https://medium.com/@m4uz/truenas-configuration-backups-092099cfd2a8) for details.

## Requirements

- TrueNAS (tested on 25.04)
- Root access
- `gpg` (only if encryption is used)

## Installation

```shell
# Copy the script to TrueNAS.
$ scp tcb.sh truenas:/tmp/

# SSH into TrueNAS.
$ ssh truenas

# Move the script to the desired directory.
$ sudo mv /tmp/tcb.sh /root

# Set ownership.
$ sudo chown root:root /root/tcb.sh

# Set permissions.
$ sudo chmod 500 /root/tcb.sh

# Verify.
$ sudo ls -la /root/tcb.sh
-r-x------ 1 root root 6615 Apr  4 13:41 /root/tcb.sh
```

## Usage

```
tcb.sh -d <backup_directory> [-e <gpg_key_fingerprint>] [-r <retention_days>] [-v]
```

| Flag | Description |
|------|-------------|
| `-d` | Destination directory for backups (required) |
| `-e` | GPG key fingerprint to encrypt the backup with (optional) |
| `-r` | Delete backups older than this many days (optional) |
| `-v` | Enable verbose/debug logging (optional) |

### Basic

```shell
$ sudo /bin/bash -c '/root/tcb.sh -d /target/directory'
```

### With Encryption and Retention

```shell
$ sudo /bin/bash -c '/root/tcb.sh -d /target/directory -e key_fingerprint -r 30'
```

### Viewing Logs

```shell
$ sudo journalctl -t truenas-config-backup
```

## GPG Setup

To use backup encryption, a GPG public key must be imported into TrueNAS's root keyring and set as ultimately trusted. The steps below assume the key has already been generated on your workstation.

```shell
# On your workstation — export the public key.
$ gpg --armor --export key_fingerprint > public-key-ascii.asc

# Copy the public key to TrueNAS.
$ scp public-key-ascii.asc truenas:/tmp/

# SSH into TrueNAS.
$ ssh truenas

# Import the public key for root.
$ sudo gpg --import /tmp/public-key-ascii.asc

# Clean up the temporary file.
$ sudo rm /tmp/public-key-ascii.asc

# Set ultimate trust on the key.
$ sudo gpg --edit-key key_fingerprint
gpg> trust
Your decision? 5
Do you really want to set this key to ultimate trust? (y/N) y
gpg> save
```

The script requires the key to be ultimately trusted. It validates this at startup and exits with an error if the condition is not met.

## Scheduled Backups

The script can be scheduled via the TrueNAS web interface under **System > Advanced Settings > Cron Jobs > Add**. Two things to keep in mind:

1. There is no need to explicitly invoke the script via `bash` — the cron job can call it directly.
2. The script must run as `root`. Set this under the **Run As User** field.

Example command for a weekly encrypted backup with 30-day retention:

```shell
/root/tcb.sh -d /target/directory -e key_fingerprint -r 30 -v
```

## Background

This script is based on a short [post](https://www.tarball.ca/posts/truenas-configuration-backup/) explaining which TrueNAS files are relevant for a configuration backup. A detailed write-up of the full solution — including GPG key setup, encryption, and cloud sync — is available in the [blog post](https://medium.com/@m4uz/truenas-configuration-backups-092099cfd2a8).

## License

MIT