#!/usr/bin/env bash
#
# mysql-recover.sh - recover a MySQL 8 database from the data files of a
# crashed server (InnoDB .ibd files, MyISAM .MYD/.MYI/.sdi files).
#
# The tables are first recreated from a structure-only .sql dump, then the
# old data files are swapped in:
#   InnoDB: DISCARD TABLESPACE -> copy .ibd -> IMPORT TABLESPACE
#   MyISAM: DROP TABLE -> copy .MYD/.MYI -> IMPORT TABLE FROM the .sdi file
#
# https://github.com/SyMihad/mysql-crash-recovery
# MIT License

set -uo pipefail

VERSION="1.0.0"

# ---------- output ----------
if [ -t 1 ]; then
    RED=$'\033[0;31m'; GREEN=$'\033[0;32m'; YELLOW=$'\033[1;33m'
    BLUE=$'\033[0;34m'; BOLD=$'\033[1m'; NC=$'\033[0m'
else
    RED=""; GREEN=""; YELLOW=""; BLUE=""; BOLD=""; NC=""
fi

info() { printf '%s\n' "${BLUE}==>${NC} ${BOLD}$*${NC}"; }
ok()   { printf '%s\n' "  ${GREEN}OK${NC}      $*"; }
warn() { printf '%s\n' "  ${YELLOW}WARN${NC}    $*"; }
bad()  { printf '%s\n' "  ${RED}FAILED${NC}  $*"; }
die()  { printf '%s\n' "${RED}Error:${NC} $*" >&2; exit 1; }

usage() {
    cat <<EOF
Usage: $(basename "$0") -d DATABASE -b BACKUP_DATADIR (-s SCHEMA.sql | --skip-schema) [options]

Recover a MySQL 8 database from the data files of a crashed server.

Required:
  -d, --database NAME     Database to restore into (created if it doesn't exist)
  -b, --backup-dir DIR    Copy of the crashed server's data directory, i.e. the
                          folder that holds one sub-folder per database
  -s, --schema FILE       Structure-only .sql dump (CREATE TABLE statements)
                          for this database, matching the crashed tables exactly
      --skip-schema       The tables already exist in DATABASE; don't load a schema

Options:
  -S, --source-db NAME    Folder name of the database inside BACKUP_DIR, if it
                          differs from DATABASE (default: same as DATABASE)
  -u, --user USER         MySQL user (default: root)
  -t, --tables LIST       Only restore these tables (comma separated)
      --check             Run CHECK TABLE on every restored table at the end
  -y, --yes               Don't ask for confirmation
  -h, --help              Show this help
  -V, --version           Show the version

The MySQL password is read from the MYSQL_PWD environment variable if set,
otherwise you are asked for it (press Enter if the account has none, e.g.
root with auth_socket when the script is run with sudo).

Example:
  $(basename "$0") -d shop -b /mnt/old-disk/var/lib/mysql -s shop-schema.sql
EOF
}

# ---------- arguments ----------
DB=""; BACKUP_DIR=""; SCHEMA=""; SKIP_SCHEMA=false; SOURCE_DB=""
DB_USER="root"; ONLY_TABLES=""; RUN_CHECK=false; ASSUME_YES=false

need_value() { [ $# -ge 2 ] && [ -n "$2" ] || die "Option $1 needs a value (see --help)"; }

while [ $# -gt 0 ]; do
    case "$1" in
        -d|--database)   need_value "$@"; DB="$2"; shift 2 ;;
        -b|--backup-dir) need_value "$@"; BACKUP_DIR="${2%/}"; shift 2 ;;
        -s|--schema)     need_value "$@"; SCHEMA="$2"; shift 2 ;;
        --skip-schema)   SKIP_SCHEMA=true; shift ;;
        -S|--source-db)  need_value "$@"; SOURCE_DB="$2"; shift 2 ;;
        -u|--user)       need_value "$@"; DB_USER="$2"; shift 2 ;;
        -t|--tables)     need_value "$@"; ONLY_TABLES="$2"; shift 2 ;;
        --check)         RUN_CHECK=true; shift ;;
        -y|--yes)        ASSUME_YES=true; shift ;;
        -h|--help)       usage; exit 0 ;;
        -V|--version)    echo "mysql-recover $VERSION"; exit 0 ;;
        *)               die "Unknown option: $1 (see --help)" ;;
    esac
done

[ -n "$DB" ]         || die "Missing -d DATABASE (see --help)"
[ -n "$BACKUP_DIR" ] || die "Missing -b BACKUP_DIR (see --help)"
SOURCE_DB="${SOURCE_DB:-$DB}"

# Names with other characters are stored under encoded file names
# (e.g. "-" becomes "@002d"), which this script does not handle.
NAME_RE='^[A-Za-z0-9_]+$'
[[ "$DB" =~ $NAME_RE ]]        || die "Database name may only contain letters, digits and _"
[[ "$SOURCE_DB" =~ $NAME_RE ]] || die "Source database name may only contain letters, digits and _"

if $SKIP_SCHEMA; then
    [ -z "$SCHEMA" ] || die "Use either -s SCHEMA or --skip-schema, not both"
else
    [ -n "$SCHEMA" ] || die "Missing -s SCHEMA.sql (or --skip-schema if the tables already exist)"
    [ -f "$SCHEMA" ] || die "Schema file not found: $SCHEMA"
fi

# ---------- preflight ----------
command -v mysql >/dev/null 2>&1 || die "mysql client not found in PATH"

if [ "$EUID" -eq 0 ]; then
    SUDO=""
else
    command -v sudo >/dev/null 2>&1 || die "sudo is needed to write into the MySQL data directory"
    SUDO="sudo"
    info "Checking sudo access"
    sudo -v || die "sudo access is required"
fi

SRC_PATH="$BACKUP_DIR/$SOURCE_DB"
$SUDO test -d "$SRC_PATH" || die "Backup folder not found: $SRC_PATH"

if [ -n "${MYSQL_PWD:-}" ]; then
    DB_PASS="$MYSQL_PWD"
    unset MYSQL_PWD
else
    read -r -s -p "MySQL password for '$DB_USER' (Enter for none): " DB_PASS
    echo
fi

# Credentials go in a private temporary option file, so the password
# never appears on a command line or in the process list.
CNF="$(mktemp)"
chmod 600 "$CNF"
trap 'rm -f "$CNF"' EXIT
{
    echo "[client]"
    echo "user=$DB_USER"
    if [ -n "$DB_PASS" ]; then
        pw="${DB_PASS//\\/\\\\}"
        pw="${pw//\"/\\\"}"
        echo "password=\"$pw\""
    fi
} > "$CNF"
unset DB_PASS pw

mysql_cmd() { mysql --defaults-extra-file="$CNF" "$@"; }
sql()       { mysql_cmd -N -B -e "$1"; }
sql_db()    { mysql_cmd -N -B -D "$DB" -e "$1"; }

SERVER_VERSION="$(sql "SELECT VERSION()" 2>&1)" \
    || die "Could not connect to MySQL as '$DB_USER': $SERVER_VERSION"

DATADIR="$(sql "SELECT @@datadir")"; DATADIR="${DATADIR%/}"
SECURE_DIR="$(sql "SELECT @@secure_file_priv")"; SECURE_DIR="${SECURE_DIR%/}"

IS_MARIADB=false
case "$SERVER_VERSION" in *MariaDB*) IS_MARIADB=true ;; esac

# Find out which MySQL version wrote the backup. Older 8.0 releases write
# mysql_upgrade_info; every table definition (.sdi file, or the SDI inside an
# .ibd file) also records "mysqld_version_id", e.g. 80036 = 8.0.36.
version_from_id() {
    local id="$1"
    printf '%d.%d.%d' $((id / 10000)) $((id / 100 % 100)) $((id % 100))
}
BACKUP_VERSION=""
if $SUDO test -f "$BACKUP_DIR/mysql_upgrade_info"; then
    BACKUP_VERSION="$($SUDO cat "$BACKUP_DIR/mysql_upgrade_info" | tr -d '\0\r\n')"
fi
if [ -z "$BACKUP_VERSION" ]; then
    vid=""
    sdi_file="$($SUDO find "$SRC_PATH" -maxdepth 1 -type f -name '*.sdi' 2>/dev/null | head -n 1)"
    if [ -n "$sdi_file" ]; then
        vid="$($SUDO grep -o '"mysqld_version_id": *[0-9]*' "$sdi_file" | head -n 1 | grep -o '[0-9]*$')"
    fi
    if [ -z "$vid" ] && command -v ibd2sdi >/dev/null 2>&1; then
        ibd_file="$($SUDO find "$SRC_PATH" -maxdepth 1 -type f -name '*.ibd' 2>/dev/null | head -n 1)"
        if [ -n "$ibd_file" ]; then
            vid="$($SUDO ibd2sdi "$ibd_file" 2>/dev/null | grep -o '"mysqld_version_id": *[0-9]*' | head -n 1 | grep -o '[0-9]*$')"
        fi
    fi
    [ -n "$vid" ] && BACKUP_VERSION="$(version_from_id "$vid")"
    unset vid sdi_file ibd_file
fi

# ---------- plan ----------
EXISTING="$(sql "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA='$DB'")"
if $SKIP_SCHEMA; then
    [ "$EXISTING" -gt 0 ] || die "--skip-schema was given, but database '$DB' has no tables"
else
    [ "$EXISTING" -eq 0 ] || die "Database '$DB' already has $EXISTING tables. Restore into an empty database, or use --skip-schema if these are the recreated tables."
fi

echo
info "Recovery plan"
echo "  Server:        $SERVER_VERSION (data directory $DATADIR)"
echo "  Restore into:  $DB"
echo "  Data files:    $SRC_PATH"
if $SKIP_SCHEMA; then
    echo "  Tables:        already created in $DB"
else
    echo "  Schema:        $SCHEMA"
fi
[ -n "$ONLY_TABLES" ] && echo "  Only tables:   $ONLY_TABLES"
echo

if [ -n "$BACKUP_VERSION" ]; then
    if [ "${SERVER_VERSION%%-*}" != "${BACKUP_VERSION%%-*}" ]; then
        warn "The backup was made by MySQL $BACKUP_VERSION, this server is $SERVER_VERSION."
        warn "Importing data files works most reliably on exactly the same version."
    fi
else
    warn "Could not tell which MySQL version wrote the backup. Use the same version as the crashed server if you can."
fi
$IS_MARIADB && warn "This is MariaDB. MyISAM restore (IMPORT TABLE ... .sdi) needs MySQL 8.0+; only InnoDB tables are likely to work."

echo "  Every InnoDB table in '$DB' will have its tablespace discarded and replaced,"
echo "  and every MyISAM table will be dropped and re-imported from the backup files."
echo "  The files in $SRC_PATH are only read, never changed."
echo

if ! $ASSUME_YES; then
    read -r -p "Type the database name ($DB) to continue: " answer
    [ "$answer" = "$DB" ] || die "Cancelled"
fi

# ---------- create tables ----------
if ! $SKIP_SCHEMA; then
    info "Creating database and tables from $SCHEMA"
    out="$(sql "CREATE DATABASE IF NOT EXISTS \`$DB\`" 2>&1)" || die "CREATE DATABASE failed: $out"
    out="$(mysql_cmd -D "$DB" < "$SCHEMA" 2>&1)" || die "Loading the schema failed: $out"
fi

$SUDO test -d "$DATADIR/$DB" || die "Database folder not found in the data directory: $DATADIR/$DB"

TABLE_ROWS="$(sql "SELECT TABLE_NAME, ENGINE FROM information_schema.TABLES WHERE TABLE_SCHEMA='$DB' AND TABLE_TYPE='BASE TABLE' ORDER BY TABLE_NAME")"

declare -A WANTED=()
if [ -n "$ONLY_TABLES" ]; then
    IFS=',' read -r -a list <<< "$ONLY_TABLES"
    for t in "${list[@]}"; do
        t="${t// /}"
        [ -n "$t" ] && WANTED["$t"]=1
    done
fi

# ---------- results ----------
declare -A STATUS=() REASON=()
ORDER=()
record() { STATUS["$1"]="$2"; REASON["$1"]="${3:-}"; ORDER+=("$1"); }
first_line() { printf '%s' "$1" | grep -v '^mysql: \[Warning\]' | head -n 1; }

# ---------- InnoDB ----------
restore_innodb() {
    local t="$1" out
    local src="$SRC_PATH/$t.ibd" dst="$DATADIR/$DB/$t.ibd"

    if ! $SUDO test -f "$src"; then
        record "$t" MISSING "no $t.ibd in the backup"
        warn "$t: no $t.ibd in the backup, skipped"
        return
    fi

    out="$(sql_db "SET FOREIGN_KEY_CHECKS=0; ALTER TABLE \`$t\` DISCARD TABLESPACE;" 2>&1)" || {
        record "$t" FAILED "discard: $(first_line "$out")"
        bad "$t: discard failed: $(first_line "$out")"
        return
    }

    if ! $SUDO cp "$src" "$dst" || ! $SUDO chown mysql:mysql "$dst"; then
        record "$t" FAILED "could not copy $t.ibd (tablespace is discarded, table has no data)"
        bad "$t: could not copy $t.ibd"
        return
    fi
    if $SUDO test -f "$SRC_PATH/$t.cfg"; then
        $SUDO cp "$SRC_PATH/$t.cfg" "$DATADIR/$DB/$t.cfg" && $SUDO chown mysql:mysql "$DATADIR/$DB/$t.cfg"
    fi

    out="$(sql_db "SET FOREIGN_KEY_CHECKS=0; ALTER TABLE \`$t\` IMPORT TABLESPACE;" 2>&1)"
    local rc=$?
    $SUDO rm -f "$DATADIR/$DB/$t.cfg"
    if [ $rc -ne 0 ]; then
        # Remove the copied file so the table can be recreated and retried.
        $SUDO rm -f "$dst"
        record "$t" FAILED "import: $(first_line "$out") (tablespace is discarded, table has no data)"
        bad "$t: import failed: $(first_line "$out")"
        return
    fi

    record "$t" OK "InnoDB"
    ok "$t (InnoDB)"
}

# ---------- MyISAM ----------
# MySQL 8 stores a MyISAM table's definition in <name>_<id>.sdi, where
# <name> is the table name cut to its first 16 characters.
find_sdi() {
    local t="$1" prefix="${1:0:16}" f base
    local re="^${prefix}_[0-9]+\.sdi$"
    local candidates=() matches=()

    while IFS= read -r f; do
        base="${f##*/}"
        [[ "$base" =~ $re ]] && candidates+=("$f")
    done < <($SUDO find "$SRC_PATH" -maxdepth 1 -type f -name "${prefix}_*.sdi" 2>/dev/null)

    if [ ${#candidates[@]} -eq 1 ]; then
        printf '%s' "${candidates[0]}"
        return 0
    fi
    # Several tables share the first 16 characters: pick the file whose
    # JSON names this table.
    for f in "${candidates[@]}"; do
        $SUDO grep -q "\"name\": *\"$t\"" "$f" && matches+=("$f")
    done
    if [ ${#matches[@]} -eq 1 ]; then
        printf '%s' "${matches[0]}"
        return 0
    fi
    return 1
}

restore_myisam() {
    local t="$1" out sdi import_dir

    if [ "$SECURE_DIR" = "NULL" ]; then
        record "$t" FAILED "secure_file_priv is NULL, so IMPORT TABLE is disabled"
        bad "$t: secure_file_priv is NULL, IMPORT TABLE is disabled on this server"
        return
    fi
    if [ -n "$SECURE_DIR" ]; then
        import_dir="$SECURE_DIR/$DB"
    elif $SUDO test -d /var/lib/mysql-files; then
        import_dir="/var/lib/mysql-files/$DB"
    else
        record "$t" FAILED "no import folder: set secure_file_priv in the MySQL config"
        bad "$t: no folder to import .sdi files from (set secure_file_priv)"
        return
    fi

    if ! $SUDO test -f "$SRC_PATH/$t.MYD" || ! $SUDO test -f "$SRC_PATH/$t.MYI"; then
        record "$t" MISSING "no $t.MYD / $t.MYI in the backup"
        warn "$t: no $t.MYD / $t.MYI in the backup, skipped"
        return
    fi
    if ! sdi="$(find_sdi "$t")"; then
        record "$t" MISSING "no matching .sdi file in the backup"
        warn "$t: no matching .sdi file in the backup, skipped"
        return
    fi

    $SUDO mkdir -p "$import_dir" && $SUDO chown mysql:mysql "$import_dir"
    if ! $SUDO cp "$sdi" "$import_dir/$t.sdi" || ! $SUDO chown mysql:mysql "$import_dir/$t.sdi"; then
        record "$t" FAILED "could not copy the .sdi file to $import_dir"
        bad "$t: could not copy the .sdi file to $import_dir"
        return
    fi

    out="$(sql_db "SET FOREIGN_KEY_CHECKS=0; DROP TABLE \`$t\`;" 2>&1)" || {
        record "$t" FAILED "drop: $(first_line "$out")"
        bad "$t: drop failed: $(first_line "$out")"
        return
    }

    local ext
    for ext in MYD MYI; do
        if ! $SUDO cp "$SRC_PATH/$t.$ext" "$DATADIR/$DB/$t.$ext" \
           || ! $SUDO chown mysql:mysql "$DATADIR/$DB/$t.$ext"; then
            record "$t" FAILED "could not copy $t.$ext (table was dropped)"
            bad "$t: could not copy $t.$ext"
            return
        fi
    done

    # The .sdi file names the database the table belonged to. When restoring
    # under another name (-S), point it at the new database.
    if [ "$SOURCE_DB" != "$DB" ]; then
        $SUDO sed -i -E "s/\"schema_ref\": *\"$SOURCE_DB\"/\"schema_ref\":\"$DB\"/" "$import_dir/$t.sdi"
    fi

    out="$(sql_db "IMPORT TABLE FROM '$import_dir/$t.sdi';" 2>&1)" || {
        # Remove the copied files so the table can be recreated and retried.
        $SUDO rm -f "$DATADIR/$DB/$t.MYD" "$DATADIR/$DB/$t.MYI" "$import_dir/$t.sdi"
        record "$t" FAILED "import: $(first_line "$out") (table was dropped)"
        bad "$t: import failed: $(first_line "$out")"
        return
    }
    $SUDO rm -f "$import_dir/$t.sdi"

    record "$t" OK "MyISAM"
    ok "$t (MyISAM)"
}

# ---------- run ----------
info "Restoring tables"
COUNT=0
while IFS=$'\t' read -r t engine; do
    [ -n "$t" ] || continue
    if [ ${#WANTED[@]} -gt 0 ] && [ -z "${WANTED[$t]:-}" ]; then
        continue
    fi
    COUNT=$((COUNT + 1))
    if ! [[ "$t" =~ $NAME_RE ]]; then
        record "$t" SKIPPED "name has special characters"
        warn "$t: name has special characters, skipped"
        continue
    fi
    case "$engine" in
        InnoDB) restore_innodb "$t" ;;
        MyISAM) restore_myisam "$t" ;;
        *)      record "$t" SKIPPED "engine $engine is not supported"
                warn "$t: engine $engine is not supported, skipped" ;;
    esac
done <<< "$TABLE_ROWS"

[ "$COUNT" -gt 0 ] || die "No tables to restore in '$DB'"

if [ ${#WANTED[@]} -gt 0 ]; then
    for t in "${!WANTED[@]}"; do
        [ -n "${STATUS[$t]:-}" ] || warn "$t: not found in database '$DB'"
    done
fi

if $RUN_CHECK; then
    echo
    info "Checking restored tables"
    for t in "${ORDER[@]}"; do
        [ "${STATUS[$t]}" = OK ] || continue
        msg="$(sql_db "CHECK TABLE \`$t\`" 2>&1 | tail -n 1 | awk -F'\t' '{print $NF}')"
        if [ "$msg" = "OK" ]; then
            ok "$t"
        else
            STATUS["$t"]=CHECK
            REASON["$t"]="CHECK TABLE: $msg"
            warn "$t: $msg"
        fi
    done
fi

# ---------- summary ----------
n_ok=0; n_failed=0; n_missing=0; n_skipped=0; n_check=0
for t in "${ORDER[@]}"; do
    case "${STATUS[$t]}" in
        OK)      n_ok=$((n_ok + 1)) ;;
        FAILED)  n_failed=$((n_failed + 1)) ;;
        MISSING) n_missing=$((n_missing + 1)) ;;
        SKIPPED) n_skipped=$((n_skipped + 1)) ;;
        CHECK)   n_check=$((n_check + 1)) ;;
    esac
done

echo
info "Summary for $DB"
echo "  ${GREEN}Restored:${NC}        $n_ok"
[ $n_check -gt 0 ]   && echo "  ${YELLOW}Check warnings:${NC}  $n_check"
[ $n_missing -gt 0 ] && echo "  ${YELLOW}Not in backup:${NC}   $n_missing"
[ $n_skipped -gt 0 ] && echo "  ${YELLOW}Skipped:${NC}         $n_skipped"
[ $n_failed -gt 0 ]  && echo "  ${RED}Failed:${NC}          $n_failed"

if [ $((n_failed + n_missing + n_skipped + n_check)) -gt 0 ]; then
    echo
    for t in "${ORDER[@]}"; do
        [ "${STATUS[$t]}" = OK ] && continue
        printf '  %-8s %s: %s\n' "${STATUS[$t]}" "$t" "${REASON[$t]}"
    done
fi

[ $n_failed -eq 0 ] || exit 2
exit 0
