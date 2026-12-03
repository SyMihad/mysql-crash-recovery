#!/usr/bin/env bash
#
# docker-demo.sh - try mysql-recover.sh safely, end to end, in throwaway
# Docker containers. Nothing on your machine's own MySQL is touched.
#
#   1. Start MySQL 8 ("old server") and load the demo_shop database
#   2. Record a checksum of every table
#   3. Stop the old server, as if it had died. Its data directory is kept.
#   4. Start a fresh MySQL 8 ("new server") with the old data directory
#      mounted read-only at /crashed
#   5. Run mysql-recover.sh on the new server
#   6. Compare the checksums: every table must match
#
# Usage: examples/docker-demo.sh [--keep] [--image mysql:8.0]
#   --keep    leave the containers running afterwards, to look around
#   --image   MySQL image to use (default mysql:8.0; mysql:8.4 also works)

set -euo pipefail

IMAGE="mysql:8.0"
KEEP=false
while [ $# -gt 0 ]; do
    case "$1" in
        --keep)  KEEP=true; shift ;;
        --image) IMAGE="$2"; shift 2 ;;
        -h|--help) sed -n '3,19p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "Unknown option: $1" >&2; exit 1 ;;
    esac
done

command -v docker >/dev/null 2>&1 || { echo "Docker is required for this demo." >&2; exit 1; }

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
PREFIX="mcr-demo-$$"
OLD="$PREFIX-old"
NEW="$PREFIX-new"
VOLUME="$PREFIX-data"
DB="demo_shop"
PASS="demo"

if [ -t 1 ]; then
    GREEN=$'\033[0;32m'; RED=$'\033[0;31m'; BOLD=$'\033[1m'; NC=$'\033[0m'; TTY="-t"
else
    GREEN=""; RED=""; BOLD=""; NC=""; TTY=""
fi
step() { printf '\n%s\n' "${BOLD}### $*${NC}"; }

cleanup() {
    if $KEEP; then
        echo
        echo "Containers kept: $OLD (stopped), $NEW (running). Password: $PASS"
        echo "  docker exec -it $NEW mysql -uroot -p$PASS $DB"
        echo "Remove them with:"
        echo "  docker rm -f $OLD $NEW && docker volume rm $VOLUME"
    else
        docker rm -f "$OLD" "$NEW" >/dev/null 2>&1 || true
        docker volume rm "$VOLUME" >/dev/null 2>&1 || true
    fi
}
trap cleanup EXIT

q() {   # q CONTAINER SQL  -> run SQL, tab-separated output without headers
    docker exec -e MYSQL_PWD="$PASS" "$1" mysql -uroot -N -B -e "$2"
}

wait_ready() {
    printf 'Waiting for MySQL in %s ' "$1"
    for _ in $(seq 1 120); do
        # The image's init step runs a temporary server without networking,
        # so a TCP connection only succeeds once the real server is up.
        if docker exec -e MYSQL_PWD="$PASS" "$1" mysql -uroot -h127.0.0.1 -e 'SELECT 1' >/dev/null 2>&1; then
            echo " ready"
            return 0
        fi
        printf '.'
        sleep 2
    done
    echo
    echo "MySQL did not start in $1:" >&2
    docker logs --tail 30 "$1" >&2
    exit 1
}

checksums() {   # checksums CONTAINER -> "table<TAB>rows<TAB>checksum" per table
    local c="$1" t rows sum
    for t in $(q "$c" "SELECT TABLE_NAME FROM information_schema.TABLES WHERE TABLE_SCHEMA='$DB' ORDER BY TABLE_NAME"); do
        rows="$(q "$c" "SELECT COUNT(*) FROM \`$DB\`.\`$t\`")"
        sum="$(q "$c" "CHECKSUM TABLE \`$DB\`.\`$t\`" | awk -F'\t' '{print $2}')"
        printf '%s\t%s\t%s\n' "$t" "$rows" "$sum"
    done
}

step "1. Starting the old server ($IMAGE) and loading $DB"
docker volume create "$VOLUME" >/dev/null
docker run -d --name "$OLD" \
    -e MYSQL_ROOT_PASSWORD="$PASS" \
    -v "$VOLUME:/var/lib/mysql" \
    -v "$HERE/demo_shop:/demo:ro" \
    "$IMAGE" >/dev/null
wait_ready "$OLD"
q "$OLD" "CREATE DATABASE $DB"
docker exec -e MYSQL_PWD="$PASS" "$OLD" sh -c "mysql -uroot $DB < /demo/schema.sql && mysql -uroot $DB < /demo/data.sql"
q "$OLD" "SELECT TABLE_NAME, ENGINE FROM information_schema.TABLES WHERE TABLE_SCHEMA='$DB' ORDER BY ENGINE, TABLE_NAME" \
    | awk -F'\t' '{printf "  %-26s %s\n", $1, $2}'

step "2. Recording checksums on the old server"
BEFORE="$(checksums "$OLD")"
printf '%s\n' "$BEFORE" | awk -F'\t' '{printf "  %-26s %6s rows  checksum %s\n", $1, $2, $3}'

step "3. Stopping the old server (its data directory stays in volume $VOLUME)"
docker stop "$OLD" >/dev/null
echo "  stopped"

step "4. Starting a fresh server with the old data directory at /crashed (read-only)"
docker run -d --name "$NEW" \
    -e MYSQL_ROOT_PASSWORD="$PASS" \
    -v "$VOLUME:/crashed:ro" \
    -v "$REPO:/work:ro" \
    "$IMAGE" >/dev/null
wait_ready "$NEW"
echo "  Tables in $DB on the new server: $(q "$NEW" "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA='$DB'")"

step "5. Running mysql-recover.sh on the new server"
echo "  mysql-recover.sh -y --check -d $DB -b /crashed -s examples/demo_shop/schema.sql"
echo
set +e
docker exec $TTY -e MYSQL_PWD="$PASS" "$NEW" \
    bash /work/mysql-recover.sh -y --check -d "$DB" -b /crashed -s /work/examples/demo_shop/schema.sql
RECOVER_RC=$?
set -e

step "6. Comparing old and recovered tables"
AFTER="$(checksums "$NEW")"
FAILS=0
while IFS=$'\t' read -r t rows sum; do
    new_line="$(printf '%s\n' "$AFTER" | awk -F'\t' -v t="$t" '$1 == t')"
    new_rows="$(printf '%s' "$new_line" | cut -f2)"
    new_sum="$(printf '%s' "$new_line" | cut -f3)"
    if [ "$rows" = "$new_rows" ] && [ "$sum" = "$new_sum" ]; then
        printf '  %s%-6s%s %-26s %6s rows\n' "$GREEN" "MATCH" "$NC" "$t" "$rows"
    else
        printf '  %s%-6s%s %-26s %6s rows before, %s after\n' "$RED" "DIFF" "$NC" "$t" "$rows" "${new_rows:-none}"
        FAILS=$((FAILS + 1))
    fi
done <<< "$BEFORE"

echo
if [ "$FAILS" -eq 0 ] && [ "$RECOVER_RC" -eq 0 ]; then
    echo "${GREEN}${BOLD}PASS${NC}: every table was recovered with identical data."
    exit 0
else
    echo "${RED}${BOLD}FAIL${NC}: $FAILS table(s) differ, mysql-recover.sh exited with $RECOVER_RC."
    exit 1
fi
