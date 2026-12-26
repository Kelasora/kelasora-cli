#!/usr/bin/env bash
# What `kelasora update` does when something fails, without the private images: docker and the hub are stand-ins that
# answer as told. Writes to /opt/kelasora, so it runs in a container or on a CI machine:
#   docker run --rm -v "$PWD:/src:ro" ubuntu:24.04 bash /src/test/update.sh
set -uo pipefail

SRC=$(cd "$(dirname "$0")/.." && pwd)
DIR=/opt/kelasora
[[ $(uname -s) == Linux && $EUID == 0 ]] || { echo "Run it as root on Linux, in a container." >&2; exit 1; }
[[ ! -e $DIR ]] || { echo "$DIR is there already: this is a real server, or an earlier run." >&2; exit 1; }

# On an existing installation the CLI refreshes the managed cron file.
if [[ -e /etc/cron.d/kelasora ]]; then echo "An existing timer was found. Use a fresh container." >&2; exit 1; fi
mkdir -p /etc/cron.d
touch /etc/cron.d/kelasora
BIN=$(mktemp -d)
CALLS=$BIN/calls
trap 'rm -rf "$BIN" "$DIR" /etc/cron.d/kelasora' EXIT

# BACKUP and MIGRATE: the code they end with. BROKEN: a version whose API never answers.
cat >"$BIN/docker" <<'FAKE'
#!/usr/bin/env bash
running=$(sed -n 's/^VERSION=//p' /opt/kelasora/.env)
echo "[$running] $*" >>"$CALLS"
case "$*" in
  *"server.js backup") [[ ${BACKUP:-0} == 0 ]] && echo database/one.dump; exit "${BACKUP:-0}" ;;
  *migrate.js) [[ ${MIGRATE:-0} == 0 ]] || echo 'column "x" does not exist' >&2; exit "${MIGRATE:-0}" ;;
  *"/api/health") [[ $running == "${BROKEN:-}" ]] || echo "{\"status\":\"ok\",\"version\":\"$running\"}" ;;
  *"--status running --services") printf 'api\napp\nredis\ncaddy\n'; [[ -n ${NO_WORKER:-} ]] || echo worker ;;
  *"--entrypoint tar"*) cd "$(mktemp -d)" && touch compose.yaml Caddyfile maintenance.html && printf '## 1.1.0\nNew.\n' >CHANGELOG.md && tar -c . ;;
esac
FAKE
printf '#!/bin/sh\nexit 0\n' >"$BIN/sleep"
chmod +x "$BIN/docker" "$BIN/sleep"
export PATH=$BIN:$PATH CALLS

failed=0
check() { if [[ $2 == "$3" ]]; then echo "  ok   $1"; else echo "  FAIL $1: \"$2\", not \"$3\""; failed=1; fi; }
holds() { grep -qF -- "$2" "$BIN/out" || { echo "  FAIL $1: \"$2\" is not said"; cat "$BIN/out"; failed=1; }; }
value() { sed -n "s/^$1=//p" $DIR/.env; }

# A server on 1.0.8 (1.0.7 before it) is told to go to 1.1.0.
update() {
  echo "$1"; shift
  rm -rf "$DIR" && mkdir -p "$DIR/state" "$DIR/releases/1.0.8"
  touch "$DIR/compose.yaml" "$DIR/releases/1.0.8/"{compose.yaml,Caddyfile,maintenance.html}
  printf 'VERSION=%s\nPREVIOUS_VERSION=1.0.7\nLAST_BACKUP=database/previous.dump\nREGISTRY=registry.test/kelasora\n' "${FROM:-1.0.8}" >"$DIR/.env"
  : >"$CALLS"
  env "$@" bash "$SRC/kelasora" update 1.1.0 --yes ${FLAG:+"$FLAG"} >"$BIN/out" 2>&1
  code=$?
  away=$([[ -e $DIR/state/maintenance ]] && echo yes || echo no)
  started=$(grep -c '^\[1.1.0\].* up -d' "$CALLS")
}

update "Everything works" BACKUP=0
check "ends with 0" $code 0
check "runs the new version" "$(value VERSION) $(value PREVIOUS_VERSION) $(value LAST_BACKUP)" "1.1.0 1.0.8 database/one.dump"
check "is open again" "$away" no

check "refreshes service checks" "$(grep -c 'watch.lock' /etc/cron.d/kelasora)" 1
check "schedules isolated restore" "$(grep -c 'verify-backup' /etc/cron.d/kelasora)" 1

update "The migration fails" MIGRATE=1
check "ends with an error" $code 1
check "never starts the new version" "$started" 0
check "is on the old version, and knows the one before it" "$(value VERSION) $(value PREVIOUS_VERSION)" "1.0.8 1.0.7"
check "is open again" "$away" no
check "writes it down" "$(cut -d' ' -f2- $DIR/state/history)" "failed-update 1.0.8 1.1.0 database/one.dump"
check "keeps the preceding rollback backup" "$(value LAST_BACKUP)" database/previous.dump
holds "says why" 'column "x" does not exist'

update "The new version does not answer" BROKEN=1.1.0
check "ends with an error" $code 1
check "is on the old version" "$(value VERSION)" 1.0.8
check "is open again" "$away" no

update "The backup fails" BACKUP=1
check "ends with an error" $code 1
check "changes nothing" "$(value VERSION) $(grep -c 'migrate.js\| up -d' "$CALLS")" "1.0.8 0"
check "was never away" "$away" no
holds "says how to go on without one" "--no-backup"

FLAG=--no-backup update "Without a backup, on purpose" BACKUP=1
check "ends with 0" $code 0
check "runs the new version" "$(value VERSION) $(value LAST_BACKUP)" "1.1.0 "
FLAG=

update "The backup bucket is not set up yet" BACKUP=4
check "ends with 0" $code 0
check "runs the new version" "$(value VERSION)" 1.1.0
holds "says so" "the backup bucket is not set up yet"

FROM=1.0.5 update "After sealing, an unhealthy release cannot restart the old reader" BROKEN=1.1.0
check "ends with an error" "$code" 1
check "keeps maintenance on" "$away" yes
check "keeps the new reader" "$(value VERSION)" 1.1.0
check "keeps matching backup" "$(value LAST_BACKUP)" database/one.dump
holds "explains why" "rollback --restore-backup"
bash "$SRC/kelasora" rollback --yes >"$BIN/out" 2>&1
check "refuses old reader without restore" "$?" 1
holds "explains incompatibility" "cannot read sealed identities"
bash "$SRC/kelasora" update 1.1.0 --yes >"$BIN/out" 2>&1
check "retries health without migration" "$?" 0
check "opens after recovery" "$([[ -e $DIR/state/maintenance ]] && echo yes || echo no)" no
check "only one migration" "$(grep -c 'migrate.js' "$CALLS")" 1
FROM=1.0.5 update "Sealing needs a backup" BACKUP=4
check "stops before migration" "$code" 1
check "keeps old release" "$(value VERSION)" 1.0.5
check "never in maintenance" "$away" no

echo "The look every five minutes"
FROM=1.0.8 update "(a healthy platform)"
watch() { : >"$CALLS"; env "$@" bash "$SRC/kelasora" watch >"$BIN/out" 2>&1; }
texts() { grep -c 'tell-admins' "$CALLS"; }
said() { grep -c "$1" $DIR/state/history; }
watch A=1; check "says nothing when all is well" "$? $(texts)" "0 0"
watch NO_WORKER=1; check "texts the admin" "$? $(texts) $(said 'unhealthy: worker')" "1 1 1"
watch NO_WORKER=1; check "once an hour, written down once" "$? $(texts) $(said 'unhealthy: worker')" "1 0 1"
watch A=1; check "writes down that it is back" "$? $(said 'services recovered')" "0 1"
touch $DIR/state/maintenance
watch NO_WORKER=1; check "keeps quiet during an update" "$? $(texts)" "0 0"
touch -d '1 hour ago' $DIR/state/maintenance
watch NO_WORKER=1; check "not when it is stuck" "$? $(texts)" "1 1"

echo "The look every morning"
FROM=1.0.8 update "(a healthy platform)"
# ghcr.io answers this question with 405, and the clock of this server is an hour behind it.
cat >"$BIN/curl" <<'FAKE'
#!/usr/bin/env bash
case "$*" in *https://ghcr.io) ;; *) exit 7 ;; esac
[[ $1 != -f* ]] || exit 22
printf 'HTTP/2 405 \r\ndate: %s\r\n' "$(date -uR -d '1 hour')"
FAKE
chmod +x "$BIN/curl"
bash "$SRC/kelasora" check >"$BIN/out" 2>&1
check "ends with an error" "$?" 1
holds "goes on without a certificate" "The https certificate could not be read"
holds "reads the clock" "seconds off"

exit $failed
