#!/usr/bin/env bash
# Puts the `kelasor` command on this server, then runs it with whatever follows:
#   curl -fsSL https://raw.githubusercontent.com/Kelasora/kelasor/main/get.sh | sudo bash
#   curl -fsSL https://raw.githubusercontent.com/Kelasora/kelasor/main/get.sh | sudo bash -s -- liveserver install --platform https://dana.ir
set -euo pipefail

SOURCE=https://raw.githubusercontent.com/Kelasora/kelasor/main/kelasor
COMMAND=/usr/local/bin/kelasor

main() {
  [[ $(uname -s) == Linux ]] || { echo "kelasor runs on a Linux server." >&2; exit 1; }
  [[ $EUID == 0 ]] || { echo "Run it as root: ... | sudo bash" >&2; exit 1; }
  command -v curl >/dev/null || { apt-get update -qq && apt-get install -y -qq curl >/dev/null; }
  local new
  new=$(mktemp)
  curl -fsSL --retry 3 --max-time 60 "$SOURCE" -o "$new" || { echo "kelasor could not be downloaded from GitHub." >&2; exit 1; }
  bash -n "$new" || { echo "The download is broken; try again." >&2; exit 1; }
  install -m 755 "$new" "$COMMAND"
  rm -f "$new"
  if (($#)); then
    exec "$COMMAND" "$@"
  fi
  echo "kelasor $("$COMMAND" version --short) is installed. Next: sudo kelasor install"
}

# Read to the end before anything runs, so a broken download does nothing.
main "$@"
