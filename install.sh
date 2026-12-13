#!/usr/bin/env bash
# Turns a plain Linux server into a live server: LiveKit, its recorder (Egress), Redis, and Caddy for https.
#
#   curl -fsSL https://raw.githubusercontent.com/Kelasora/live-server/main/install.sh | sudo bash -s -- \
#     --domain live.example.com --api https://api.example.com
#
# At the end it prints a connection code to paste in the panel. Running it again updates the server and keeps
# its keys, so the code stays the same. What it was told is remembered; only what changes has to be given again.
set -euo pipefail

LIVEKIT_IMAGE="livekit/livekit-server:v1.13.11"
EGRESS_IMAGE="livekit/egress:v1.14.1"
REDIS_IMAGE="library/redis:7-alpine"
CADDY_IMAGE="library/caddy:2.11.9-alpine"

DIR=/opt/live-server
COMMAND=/usr/local/bin/live-server
# The network of the platform itself, when it runs on this same machine (its nginx has ports 80 and 443 then).
PLATFORM_NETWORK=platform_default
# Docker, the images (the recorder alone is close to 5 GB) and some room to work.
NEEDED_GB=10

say() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33mWarning:\033[0m %s\n' "$*" >&2; }
fail() { printf '\033[1;31mError:\033[0m %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<TEXT
Options:
  --domain NAME      address of this live server, e.g. live.example.com (its DNS must point here)
  --api URL          address of the platform's API, e.g. https://api.example.com
  --capacity N       people at once this server is meant for (default: from its CPU cores)
  --ip ADDRESS       public IPv4 of this server (default: found by itself)
  --mirror HOST      take the images from this Docker Hub mirror, e.g. docker.example.com
  --skip-dns-check   go on although the domain does not point here (behind a CDN, for example)
  -h, --help         this text
TEXT
}

# ── What is asked ────────────────────────────────────────────────────────

# A value of an earlier run; empty when there is none.
saved() { [[ -f $DIR/.env ]] && sed -n "s/^$1=//p" "$DIR/.env" | head -n 1 || true; }

# The script itself comes in through stdin, so questions go to the terminal.
ask() {
  local answer=""
  { : </dev/tty; } 2>/dev/null || fail "$2 is missing. See --help."
  read -r -p "$1: " answer </dev/tty
  printf '%s' "$answer"
}

read_options() {
  DOMAIN=$(saved DOMAIN) API=$(saved API) CAPACITY=$(saved CAPACITY) NODE_IP=$(saved NODE_IP) REGISTRY=$(saved REGISTRY)
  IS_BESIDE=$(saved IS_BESIDE) SKIP_DNS=""
  while (($#)); do
    case $1 in
      --domain | --api | --capacity | --ip | --mirror)
        [[ -n ${2:-} ]] || fail "$1 needs a value."
        case $1 in
          --domain) DOMAIN=$2 ;;
          --api) API=$2 ;;
          --capacity) CAPACITY=$2 ;;
          --ip) NODE_IP=$2 ;;
          --mirror) REGISTRY=$2 ;;
        esac
        shift 2
        ;;
      --skip-dns-check) SKIP_DNS=1; shift ;;
      -h | --help) usage; exit 0 ;;
      *) usage >&2; fail "Unknown option: $1" ;;
    esac
  done

  [[ -n $DOMAIN ]] || DOMAIN=$(ask "Address of this live server (e.g. live.example.com)" --domain)
  [[ -n $API ]] || API=$(ask "Address of the platform's API (e.g. https://api.example.com)" --api)
  # People paste whole addresses.
  DOMAIN=${DOMAIN#*://} DOMAIN=${DOMAIN%%/*} DOMAIN=${DOMAIN,,} API=${API%/}
  REGISTRY=${REGISTRY#*://} REGISTRY=${REGISTRY%/} REGISTRY=${REGISTRY:-docker.io}

  [[ $DOMAIN =~ ^([a-z0-9-]+\.)+[a-z][a-z0-9-]*$ ]] || fail "\"$DOMAIN\" is not a domain name. A certificate needs a domain, not an IP address."
  [[ $API =~ ^https?://[A-Za-z0-9.-]+(:[0-9]+)?$ ]] || fail "\"$API\" is not an address like https://api.example.com"
  [[ $REGISTRY =~ ^[A-Za-z0-9.-]+(:[0-9]+)?(/[A-Za-z0-9._/-]+)?$ ]] || fail "\"$REGISTRY\" is not the address of a registry."
  # About what a class of one picture and many viewers takes, with room to spare; past 500 the network is full first.
  if [[ -z $CAPACITY ]]; then
    CAPACITY=$(($(nproc) * 75))
    ((CAPACITY <= 500)) || CAPACITY=500
  fi
  [[ $CAPACITY =~ ^[1-9][0-9]{1,5}$ ]] || fail "--capacity is a number from 10 up."
}

# ── The server ───────────────────────────────────────────────────────────

check_server() {
  [[ $(uname -s) == Linux ]] || fail "This runs on a Linux server."
  [[ $EUID == 0 ]] || fail "Run it as root (with sudo)."
  [[ $(uname -m) == x86_64 || $(uname -m) == aarch64 ]] || fail "Only x86_64 and arm64 servers are supported."
  [[ -f $DIR/.env ]] && return
  local free
  free=$(df -BG --output=avail /var/lib | tail -n 1 | tr -dc 0-9)
  ((free >= NEEDED_GB)) || fail "Only $free GB of disk is free; $NEEDED_GB GB is needed."
  (($(awk '/MemTotal/ { print int($2 / 1024) }' /proc/meminfo) >= 1800)) || warn "Less than 2 GB of memory: recordings may fail."
}

install_docker() {
  if ! docker compose version >/dev/null 2>&1; then
    command -v apt-get >/dev/null || fail "Install Docker with its compose plugin first, then run this again."
    say "Installing Docker"
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    apt-get install -y -qq ca-certificates curl >/dev/null
    # The server's own package mirror comes first: Docker's site does not answer everywhere.
    apt-get install -y -qq docker.io docker-compose-v2 >/dev/null 2>&1 ||
      curl -fsSL https://get.docker.com | sh >/dev/null ||
      fail "Docker could not be installed. Install it with its compose plugin, then run this again."
  fi
  systemctl enable --now docker >/dev/null 2>&1 || true
  docker info >/dev/null 2>&1 || fail "Docker is installed but not running (systemctl status docker)."
}

is_taken() { [[ -n $(ss -H -ln"$1" "sport = :$2" 2>/dev/null) ]]; }

# Alone on the machine, or beside the platform and behind its nginx.
choose_place() {
  [[ -z $IS_BESIDE ]] || return 0
  IS_BESIDE=0
  if is_taken t 80 || is_taken t 443; then
    docker network inspect "$PLATFORM_NETWORK" >/dev/null 2>&1 ||
      fail "Another web server already uses port 80 or 443 here. A live server needs a machine of its own."
    say "The platform runs on this machine: its nginx will pass $DOMAIN on"
    IS_BESIDE=1
  fi
  ! is_taken t 7881 || fail "Port 7881 (TCP) is already in use."
  ! is_taken u 7882 || fail "Port 7882 (UDP) is already in use."
}

is_private() { [[ $1 =~ ^(10\.|127\.|169\.254\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.|100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.) ]]; }

find_ip() {
  if [[ -z $NODE_IP ]]; then
    NODE_IP=$(ip -4 route get 1.1.1.1 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p' || true)
    if [[ -z $NODE_IP ]] || is_private "$NODE_IP"; then
      local site
      for site in https://api.ipify.org https://ifconfig.me/ip https://checkip.amazonaws.com; do
        NODE_IP=$(curl -4fsS --max-time 6 "$site" 2>/dev/null | tr -d '[:space:]') || true
        [[ ! $NODE_IP =~ ^[0-9.]+$ ]] || break
      done
    fi
  fi
  [[ $NODE_IP =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || fail "The public IP of this server was not found. Give it with --ip."
}

check_dns() {
  [[ -z $SKIP_DNS ]] || return 0
  local found
  found=$(getent ahostsv4 "$DOMAIN" 2>/dev/null | awk '{ print $1 }' | sort -u | xargs || true)
  [[ " $found " != *" $NODE_IP "* ]] || return 0
  fail "$DOMAIN points to ${found:-nothing}, not to this server ($NODE_IP). Add an A record for it and run this again in a few minutes. (--skip-dns-check goes on anyway.)"
}

# ── Files ────────────────────────────────────────────────────────────────

write_files() {
  local key secret
  key=$(saved LIVEKIT_API_KEY) secret=$(saved LIVEKIT_API_SECRET)
  [[ -n $key ]] || key="LK$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"
  [[ -n $secret ]] || secret=$(od -An -v -N32 -tx1 /dev/urandom | tr -d ' \n')

  local webhook="$API/live/webhook" inner="" tls=""
  if [[ $IS_BESIDE == 1 ]]; then
    webhook="http://api:4000/live/webhook"
    inner="http://livekit:7880"
  fi
  # For trying it out on a machine no certificate can be had for.
  [[ ${LIVE_SERVER_TLS:-} != internal ]] || tls="tls internal"

  umask 077
  mkdir -p "$DIR"
  cat >"$DIR/.env" <<ENV
DOMAIN=$DOMAIN
API=$API
CAPACITY=$CAPACITY
NODE_IP=$NODE_IP
REGISTRY=$REGISTRY
IS_BESIDE=$IS_BESIDE
LIVEKIT_API_KEY=$key
LIVEKIT_API_SECRET=$secret
ENV

  cat >"$DIR/compose.yaml" <<YAML
# Written by install.sh; a new run writes it again.
name: live-server

x-service: &service
  restart: unless-stopped
  logging:
    driver: json-file
    options: { max-size: 10m, max-file: "5" }

services:
  # How the recorder gets its orders. Nothing in it is worth keeping.
  live-redis:
    <<: *service
    image: $REGISTRY/$REDIS_IMAGE
    command: ["redis-server", "--save", "", "--appendonly", "no"]

  livekit:
    <<: *service
    image: $REGISTRY/$LIVEKIT_IMAGE
    depends_on: [live-redis]
    environment:
      LIVEKIT_KEYS: "\${LIVEKIT_API_KEY}: \${LIVEKIT_API_SECRET}"
      LIVEKIT_CONFIG: |
        port: 7880
        rtc:
          # Voice and picture of everyone go through one UDP port; TCP is for networks that let no UDP out.
          udp_port: 7882
          tcp_port: 7881
          node_ip: \${NODE_IP}
          # The recorder sits next to it and cannot always reach the public address from inside.
          advertise_internal_ip: true
        redis:
          address: live-redis:6379
        # Who comes and goes (attendance), what is published and which recorded files are finished.
        webhook:
          api_key: \${LIVEKIT_API_KEY}
          urls: ["$webhook"]
        logging:
          level: info
    ports:
      - "7881:7881"
      - "7882:7882/udp"
YAML
  if [[ $IS_BESIDE == 1 ]]; then
    cat >>"$DIR/compose.yaml" <<YAML
    networks: [default, platform]
YAML
  fi
  cat >>"$DIR/compose.yaml" <<YAML

  # Writes every microphone, camera and shared screen of a recorded class to its own file, straight to the bucket.
  egress:
    <<: *service
    image: $REGISTRY/$EGRESS_IMAGE
    depends_on: [livekit]
    environment:
      EGRESS_CONFIG_BODY: |
        api_key: \${LIVEKIT_API_KEY}
        api_secret: \${LIVEKIT_API_SECRET}
        ws_url: ws://livekit:7880
        redis:
          address: live-redis:6379
        # A track is copied, not encoded, so many fit on one machine.
        cpu_cost:
          track_cpu_cost: 0.1
YAML
  if [[ $IS_BESIDE == 1 ]]; then
    cat >>"$DIR/compose.yaml" <<YAML

networks:
  platform:
    name: $PLATFORM_NETWORK
    external: true
YAML
  else
    cat >>"$DIR/compose.yaml" <<YAML

  # Gets the certificate and renews it by itself.
  caddy:
    <<: *service
    image: $REGISTRY/$CADDY_IMAGE
    depends_on: [livekit]
    ports:
      - "80:80"
      - "443:443"
    configs:
      - source: caddyfile
        target: /etc/caddy/Caddyfile
    volumes:
      - caddy_data:/data

# Part of this file, so that another domain makes the container anew.
configs:
  caddyfile:
    content: |
      $DOMAIN {
        $tls
        reverse_proxy livekit:7880
      }

volumes:
  caddy_data:
YAML
  fi

  # Everything the panel needs, in one piece. All of it was checked above, so nothing has to be escaped.
  printf '{"url":"wss://%s","inner":"%s","key":"%s","secret":"%s","capacity":%s}' "$DOMAIN" "$inner" "$key" "$secret" "$CAPACITY" |
    base64 -w0 | tr '+/' '-_' | tr -d '=' | sed 's/^/LIVE1./' >"$DIR/code"

  umask 022
  cat >"$COMMAND" <<'CLI'
#!/usr/bin/env bash
set -euo pipefail
cd /opt/live-server 2>/dev/null && [[ -r .env ]] || { echo "Run it as root (with sudo)." >&2; exit 1; }
case ${1:-} in
  code) cat code; echo ;;
  status) docker compose ps ;;
  logs) shift; docker compose logs --tail 100 -f "$@" ;;
  restart) docker compose up -d --force-recreate ;;
  remove)
    echo "Turn this server off in the panel first, so its classes go elsewhere."
    read -r -p "Type \"remove\" to take the live server off this machine: " answer
    [[ $answer == remove ]] || exit 1
    docker compose down --volumes
    rm -rf /opt/live-server /etc/sysctl.d/90-live-server.conf /usr/local/bin/live-server
    ;;
  *) echo "Usage: live-server code | status | logs [livekit|egress|caddy] | restart | remove" ;;
esac
CLI
  chmod 755 "$COMMAND"

  # Without a larger buffer packets of voice and picture are lost in busy moments.
  printf 'net.core.rmem_max = 5000000\nnet.core.wmem_max = 5000000\n' >/etc/sysctl.d/90-live-server.conf
  # sysctl says it went well even when it did not.
  sysctl -q -p /etc/sysctl.d/90-live-server.conf >/dev/null 2>&1 || true
  (($(sysctl -n net.core.rmem_max 2>/dev/null || echo 0) >= 5000000)) || warn "The UDP buffer of the system could not be made larger (net.core.rmem_max)."
}

# ── Start ────────────────────────────────────────────────────────────────

start() {
  cd "$DIR"
  say "Downloading the images (about 2 GB the first time)"
  # On a slow line this takes long, so whoever waits sees it move; a log gets only the result.
  local quiet=()
  [[ -t 2 ]] || quiet=(--quiet)
  docker compose pull "${quiet[@]}" || docker compose pull "${quiet[@]}" ||
    fail "The images could not be downloaded from $REGISTRY. Where Docker Hub is closed, give a mirror with --mirror."
  say "Starting"
  docker compose up -d --remove-orphans --quiet-pull
}

# Answers once LiveKit can be reached the way a browser will.
answers() {
  if [[ $IS_BESIDE == 1 ]]; then
    docker compose exec -T livekit wget -qO- http://127.0.0.1:7880/ >/dev/null 2>&1
  else
    curl -fsS ${LIVE_SERVER_TLS:+--insecure} --max-time 5 --resolve "$DOMAIN:443:127.0.0.1" "https://$DOMAIN/" >/dev/null 2>&1
  fi
}

check_running() {
  local i
  say "Waiting for $DOMAIN"
  for ((i = 0; i < 60; i++)); do
    ! answers || break
    sleep 2
  done
  if ! answers; then
    docker compose logs --tail 15 "$([[ $IS_BESIDE == 1 ]] && echo livekit || echo caddy)" >&2
    fail "https://$DOMAIN does not answer. Ports 80 and 443 have to be open for the certificate. After fixing it, run this again."
  fi
  # That nginx looks for new containers every few seconds.
  if [[ $IS_BESIDE == 1 ]] && ! curl -fsS --max-time 8 --retry 5 --retry-delay 2 --retry-all-errors "https://$DOMAIN/" >/dev/null 2>&1; then
    warn "https://$DOMAIN does not answer through the platform's nginx yet: check its DNS and certificate."
  fi
  # The platform refuses a message without a signature, which is how we know it is there.
  local status
  status=$(curl -s -o /dev/null -w '%{http_code}' --max-time 8 -X POST "$API/live/webhook" || true)
  [[ $status == 401 ]] || warn "The platform did not answer at $API (${status:-000}). Attendance and recordings need this server to reach it."
}

main() {
  read_options "$@"
  check_server
  choose_place
  find_ip
  [[ $IS_BESIDE == 1 ]] || check_dns
  install_docker
  write_files
  start
  check_running

  say "The live server is ready."
  echo
  [[ $IS_BESIDE == 1 ]] && echo "Open these ports in the firewall of your provider: 7881/tcp, 7882/udp" ||
    echo "Open these ports in the firewall of your provider: 80/tcp, 443/tcp, 7881/tcp, 7882/udp"
  echo "Paste this connection code in the panel. It holds the key of the server, so give it to no one else:"
  echo
  cat "$DIR/code"
  echo
  echo
  echo "To see it again: sudo live-server code"
}

# Read to the end before anything runs, so a broken download does nothing.
main "$@"
