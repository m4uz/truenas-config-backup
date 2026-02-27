#!/usr/bin/env bash
set -Eeuo pipefail

if [[ $EUID -ne 0 ]]; then
	echo "This script must be run as root"
	exit 1
fi

# --------------------------------------------------
# Main
# --------------------------------------------------

main() {
	parse_args "$@"
	lock_me

	info "TrueNAS config backup started"

	umask 077
	init_globals
	pre_flight

	local truenas_version; truenas_version="$(cat /etc/version)"
	local timestamp; timestamp="$(date +%Y%m%d%H%M%S)"
	local backup_archive_name="truenas-${truenas_version}-${timestamp}.tar"

	local db_path="${DATA_DIR}/${DB_NAME}"
	local keyfile_path="${DATA_DIR}/${KEYFILE_NAME}"
	local tmp_db_backup_path="${TMP_DIR}/${DB_NAME}"
	local tmp_keyfile_backup_path="${TMP_DIR}/${KEYFILE_NAME}"
	local tmp_backup_archive_path="${TMP_DIR}/${backup_archive_name}"
	local dst_backup_archive_path="${BACKUP_DIR}/${backup_archive_name}"

	debug "Creating SQLite database backup: $tmp_db_backup_path"
	sqlite3 \
		"$db_path" \
		".timeout 60000" \
		".backup '$tmp_db_backup_path'"

	debug "Creating keyfile backup: $tmp_keyfile_backup_path"
	cp -- "$keyfile_path" "$tmp_keyfile_backup_path"

	debug "Creating backup archive: $tmp_backup_archive_path"
	tar -cf "$tmp_backup_archive_path" \
		-C "$TMP_DIR" -- "$DB_NAME" "$KEYFILE_NAME"

	if [[ -n "${KEY_FINGERPRINT:-}" ]]; then
		debug "Encrypting backup with GPG key: $KEY_FINGERPRINT"

		gpg --encrypt \
			--batch --yes \
			--recipient "$KEY_FINGERPRINT" \
			--output "$tmp_backup_archive_path.gpg" \
			-- "$tmp_backup_archive_path"
		
		tmp_backup_archive_path="$tmp_backup_archive_path.gpg"
		dst_backup_archive_path="${BACKUP_DIR}/${backup_archive_name}.gpg"
	fi

	debug "Moving backup archive into destination directory: $BACKUP_DIR"
	cp -- "$tmp_backup_archive_path" "$dst_backup_archive_path"

	info "Backup created: $dst_backup_archive_path"

	if [[ -n "${RETENTION_DAYS:-}" ]]; then
		info "Removing backups older than $RETENTION_DAYS days"

		find "$BACKUP_DIR" \
			-maxdepth 1 \
			-type f \
			-name "truenas-*-*.tar*" \
			-mtime "+${RETENTION_DAYS}" \
			-exec rm -f -- {} +
	fi

	info "TrueNAS config backup finished"
}

# --------------------------------------------------
# Concurrency Lock
# --------------------------------------------------

lock_me() {
	exec 9>"/var/lock/truenas-config-backup.lock"
	flock -n 9 || { err "Another backup instance is already running"; exit 1; }
}

# --------------------------------------------------
# Argument Parsing
# --------------------------------------------------

parse_args() {
    BACKUP_DIR_ARG=""
    KEY_FINGERPRINT_ARG=""
    RETENTION_DAYS_ARG=""
    VERBOSE_ARG=""
    local OPTIND=1 opt

    while getopts ":d:e:r:v" opt; do
        case "$opt" in
            d) BACKUP_DIR_ARG="$OPTARG" ;;
            e) KEY_FINGERPRINT_ARG="$OPTARG" ;;
            r) RETENTION_DAYS_ARG="$OPTARG" ;;
            v) VERBOSE_ARG="1" ;;
            \?) usage ;;
            :)  usage ;;
        esac
    done
    shift $((OPTIND - 1))

    [[ $# -eq 0 ]] || usage
    [[ -n "$BACKUP_DIR_ARG" ]] || usage
}

usage() {
	echo "Usage: $0 -d <backup_directory> [-e <gpg_key_fingerprint>] [-r <retention_days>] [-v]" >&2
	exit 2
}

# --------------------------------------------------
# Globals
# --------------------------------------------------

init_globals() {
	DATA_DIR='/data'
	DB_NAME='freenas-v1.db'
	KEYFILE_NAME='pwenc_secret'
	if ! TMP_DIR="$(mktemp -d /tmp/truenas_backup.XXXXXX)"; then
		err "Failed to create temporary directory"
		exit 1
	fi
	if ! BACKUP_DIR="$(realpath -- "$BACKUP_DIR_ARG")"; then
		err "Failed to resolve backup directory: $BACKUP_DIR_ARG"
		exit 2
	fi

	if [[ -n "${KEY_FINGERPRINT_ARG:-}" ]]; then
		KEY_FINGERPRINT="$KEY_FINGERPRINT_ARG"
	fi

	if [[ -n "${RETENTION_DAYS_ARG:-}" ]]; then
		RETENTION_DAYS="$RETENTION_DAYS_ARG"
	fi

	if [[ -n "${VERBOSE_ARG:-}" ]]; then
		VERBOSE="1"
	fi
}

# --------------------------------------------------
# Validation
# --------------------------------------------------

pre_flight() {
	[[ -f "/etc/version" ]] || { err "Version file not found: /etc/version"; exit 2; }	
	[[ -f "${DATA_DIR}/${DB_NAME}" ]] || { err "SQLite database not found: ${DATA_DIR}/${DB_NAME}"; exit 2; }
	[[ -f "${DATA_DIR}/${KEYFILE_NAME}" ]] || { err "Keyfile not found: ${DATA_DIR}/${KEYFILE_NAME}"; exit 2; }
	[[ -d "$BACKUP_DIR" ]] || { err "Backup directory not found: $BACKUP_DIR"; exit 2; }
	[[ -w "$BACKUP_DIR" ]] || { err "Backup directory not writable: $BACKUP_DIR"; exit 2; }

	if [[ -n "${KEY_FINGERPRINT:-}" ]]; then
		local gpg_out; gpg_out="$(gpg --batch --with-colons --list-keys "$KEY_FINGERPRINT" 2>/dev/null)" \
								|| { err "GPG key lookup failed for fingerprint: $KEY_FINGERPRINT"; exit 2; }

		if ! echo "$gpg_out" | awk -F: '$1=="pub"' | grep -q .; then
			err "GPG key not found for fingerprint: $KEY_FINGERPRINT"
			exit 2
		fi

		local key_trust; key_trust="$(echo "$gpg_out" | awk -F: '$1=="pub" { print $2; exit }')"
		if [[ "$key_trust" != "u" ]]; then
			err "GPG key not ultimately trusted for fingerprint: $KEY_FINGERPRINT"
			exit 2
		fi

		local has_enc_sub; has_enc_sub="$(echo "$gpg_out" | awk -F: '$1=="sub" && index($12,"e")>0 && $2=="u"')"
		if [[ -z "$has_enc_sub" ]]; then
			err "GPG key has no encryption-capable subkey (valid and trusted) for fingerprint: $KEY_FINGERPRINT"
			exit 2
		fi
	fi

	if [[ -n "${RETENTION_DAYS:-}" ]]; then
		if [[ ! "$RETENTION_DAYS" =~ ^[0-9]+$ ]] || [[ "$RETENTION_DAYS" -lt 1 ]]; then
			err "Retention days must be a positive integer: $RETENTION_DAYS"
			exit 2
		fi
	fi
}

# --------------------------------------------------
# Error handling
# --------------------------------------------------

on_err() {
	local exit_code=$?
	local line_no=${1:-?}
	err "failed (exit=$exit_code) at line $line_no: ${BASH_COMMAND}"
	exit "$exit_code"
}

cleanup() {
	if [[ -n "${TMP_DIR:-}" && -d "${TMP_DIR:-}" ]]; then
		debug "Removing temporary directory: ${TMP_DIR}"
		rm -rf -- "${TMP_DIR}" || true
	fi
}

# --------------------------------------------------
# Logging
# --------------------------------------------------

debug() {
	if [[ -n "${VERBOSE:-}" ]]; then
		log "debug" "user.debug" "$*"
	fi
}
info()  { log "info"  "user.info"  "$*"; }
warn()  { log "warn"  "user.warning" "$*"; }
err()   { log "err"   "user.err"   "$*"; }

log() {
	local level="$1" priority="$2"; shift 2
	local msg="$*"
	logger -t "truenas-config-backup" -p "$priority" -- "[$level] $msg"
}

# --------------------------------------------------
# Entrypoint
# --------------------------------------------------

trap 'on_err $LINENO' ERR
trap cleanup EXIT

main "$@"
