#!/usr/bin/env bash
set -euo pipefail

KEY="${PDSO_KEY:-$HOME/.ssh/pdso_lab_ed25519}"
HOST="${PDSO_HOST:-pdso-lab}"
LAB_USER="${PDSO_USER:-root}"
TAG="${PDSO_TAG:-tag:pdso-lab}"
MARKER="${PDSO_MARKER:-/tmp/pdso-bridge.lab}"
PIDFILE="${PDSO_PIDFILE:-/tmp/pdso-tailscaled.pid}"
COMMENT="pdso-lab-bridge"

usage() {
  cat <<EOF
Usage: $(basename "$0") <local|lab|connect|cleanup> [args]
  local                     Generate ed25519 key ($KEY) and print lab command
  lab [authkey] [pubkey]    Join lab to tailnet ($TAG) and authorize SSH key
  connect [user@host] [...] SSH to lab with $KEY
  cleanup [lab|local|all]   Remove lab session and/or local SSH key
Env: PDSO_KEY PDSO_HOST PDSO_USER PDSO_TAG TS_AUTHKEY PDSO_PUBKEY
EOF
}

cmd_local() {
  mkdir -p "$(dirname "$KEY")" && chmod 700 "$(dirname "$KEY")"
  [[ -f "$KEY" ]] || ssh-keygen -t ed25519 -N "" -C "$COMMENT" -f "$KEY" >/dev/null
  local pub; pub="$(cat "${KEY}.pub")"
  echo "Key: $KEY"
  echo "Run on devsecops-box:"
  echo "  TS_AUTHKEY=tskey-auth-... ./pdso-bridge.sh lab \"\" '$pub'"
}

cmd_lab() {
  local auth="${1:-${TS_AUTHKEY:-}}" pub="${2:-${PDSO_PUBKEY:-}}"
  [[ -n "$auth" ]] || { echo "Error: missing TS_AUTHKEY" >&2; exit 1; }
  [[ -n "$pub" ]]  || { echo "Error: missing PDSO_PUBKEY" >&2; exit 1; }

  command -v tailscale >/dev/null 2>&1 || curl -fsSL https://tailscale.com/install.sh | sh
  if ! pgrep -x tailscaled >/dev/null 2>&1; then
    mkdir -p /var/run/tailscale /var/lib/tailscale
    local tun=(); [[ -c /dev/net/tun && -w /dev/net/tun ]] || tun=(--tun=userspace-networking)
    nohup tailscaled --state=mem: "${tun[@]}" >/tmp/pdso-tailscaled.log 2>&1 &
    echo $! >"$PIDFILE"; sleep 2
  fi

  tailscale up --authkey="$auth" --hostname="$HOST" --advertise-tags="$TAG" --accept-routes=false --ssh=false
  mkdir -p "$HOME/.ssh" && chmod 700 "$HOME/.ssh"
  touch "$HOME/.ssh/authorized_keys" && chmod 600 "$HOME/.ssh/authorized_keys"
  grep -qxF "$pub" "$HOME/.ssh/authorized_keys" || echo "$pub" >>"$HOME/.ssh/authorized_keys"
  if ! pgrep -x sshd >/dev/null 2>&1; then
    mkdir -p /run/sshd
    if command -v sshd >/dev/null 2>&1; then "$(command -v sshd)"; else service ssh start; fi
  fi
  echo "$COMMENT" >"$MARKER"
  echo "Lab ready: $(tailscale ip -4 | head -n1) (host: $HOST, user: $(whoami))"
}

cmd_connect() {
  local target="${1:-$HOST}"; [[ $# -gt 0 ]] && shift
  [[ -f "$KEY" ]] || { echo "Error: key not found ($KEY). Run 'local' first." >&2; exit 1; }
  [[ "$target" == *@* ]] || target="${LAB_USER}@${target}"
  exec ssh -i "$KEY" -o IdentitiesOnly=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null "$target" "$@"
}

cmd_cleanup() {
  local mode="${1:-auto}"
  [[ "$mode" == "auto" ]] && { [[ -f "$MARKER" ]] && mode="lab" || mode="local"; }
  if [[ "$mode" == "lab" || "$mode" == "all" ]]; then
    [[ -f "$HOME/.ssh/authorized_keys" ]] && sed -i "/${COMMENT}\$/d" "$HOME/.ssh/authorized_keys"
    command -v tailscale >/dev/null 2>&1 && tailscale logout >/dev/null 2>&1 || true
    [[ -f "$PIDFILE" ]] && { kill "$(cat "$PIDFILE")" >/dev/null 2>&1 || true; rm -f "$PIDFILE"; }
    rm -f "$MARKER" /tmp/pdso-tailscaled.log
    echo "Lab bridge cleaned up."
  fi
  if [[ "$mode" == "local" || "$mode" == "all" ]]; then
    rm -f "$KEY" "${KEY}.pub" && echo "Local key removed: $KEY"
  fi
}

case "${1:-}" in
  local|lab|connect|cleanup) cmd="$1"; shift; "cmd_${cmd}" "$@" ;;
  *) usage; exit 1 ;;
esac
