#!/usr/bin/env bash
# Deploy an Open Speedify relay onto any Ubuntu/Debian VPS and add it to local relays.json.
# Usage: [SSH_OPTS="-i ~/.ssh/key -o IdentitiesOnly=yes"] ./deploy-relay.sh user@YOUR_VPS_IP ["🇩🇪 Germany"] [443]
set -euo pipefail
cd "$(dirname "$0")"

TARGET="${1:-}"
NAME="${2:-}"
PORT="${3:-}"
RAW="https://raw.githubusercontent.com/eminogrande/open-speedify/main/install.sh"

if [[ -z "$TARGET" ]]; then
  cat >&2 <<'EOF'
Usage: ./deploy-relay.sh <user@vps-ip> [display-name] [udp-port]

Examples:
  ./deploy-relay.sh root@203.0.113.10 "🇩🇪 Germany"
  ./deploy-relay.sh ubuntu@198.51.100.20 "🇰🇪 Nairobi" 4545
  SSH_OPTS="-i ~/.ssh/mykey -o IdentitiesOnly=yes" ./deploy-relay.sh root@203.0.113.10 "🇿🇦 JNB"
EOF
  exit 1
fi

SSH_EXTRA=()
if [[ -n "${SSH_OPTS:-}" ]]; then
  # shellcheck disable=SC2206
  SSH_EXTRA=( $SSH_OPTS )
fi

HOST="${TARGET##*@}"
[[ -n "$NAME" ]] || NAME="🌐 $HOST"

# Resolve hostname to IPv4 so reconnects after Mac sleep never depend on DNS
RELAY_HOST="$HOST"
if ! [[ "$HOST" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  RESOLVED="$(dig +short "$HOST" A 2>/dev/null | grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' | head -n 1 || true)"
  [[ -n "$RESOLVED" ]] && RELAY_HOST="$RESOLVED"
fi

echo "==> Installing relay on $TARGET via install.sh..."
REMOTE_ARGS=(relay --name "$NAME")
if [[ -n "$PORT" ]]; then
  REMOTE_ARGS+=(--port "$PORT")
fi

# The remote installer prints pin/token; keep that output off the local terminal.
OUT="$(ssh -o StrictHostKeyChecking=accept-new ${SSH_EXTRA[@]+"${SSH_EXTRA[@]}"} "$TARGET" \
  "curl -fsSL '$RAW' | bash -s -- $(printf '%q ' "${REMOTE_ARGS[@]}")")"

PIN="$(printf '%s\n' "$OUT" | awk '/^[[:space:]]*pin[[:space:]]/{print $2; exit}')"
TOKEN="$(printf '%s\n' "$OUT" | awk '/^[[:space:]]*token[[:space:]]/{print $2; exit}')"
SERVER_LINE="$(printf '%s\n' "$OUT" | awk '/Relay is live on UDP /{print $NF; exit}')"
if [[ -n "$SERVER_LINE" ]]; then
  SERVER="$SERVER_LINE"
else
  SERVER="${RELAY_HOST}:${PORT:-443}"
fi

[[ -n "$PIN" && -n "$TOKEN" ]] || { echo "Failed to read PIN/TOKEN from remote installer" >&2; exit 1; }

CFG="${SPEEDBOND_CONFIG:-$PWD/relays.json}"
python3 - "$CFG" "$NAME" "$SERVER" "$PIN" "$TOKEN" <<'PY'
import json, os, sys
path, name, server, pin, token = sys.argv[1:]
cfg = {"selected": "auto", "relays": []}
if os.path.exists(path):
    with open(path) as f:
        cfg = json.load(f)
relays = [r for r in cfg.get("relays", []) if r.get("server") != server]
relays.append({"name": name, "server": server, "pin": pin, "token": token})
cfg["relays"] = relays
cfg.setdefault("selected", "auto")
os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
with open(path, "w") as f:
    json.dump(cfg, f, indent=2)
    f.write("\n")
os.chmod(path, 0o600)
PY

echo ""
echo "✅ Relay deployed & added to $CFG (gitignored, chmod 600):"
echo "   Name:   $NAME"
echo "   Server: $SERVER"
echo "   Pin:    $PIN"
echo ""
echo "Test all relays and pick fastest:"
echo "   ./speedbond pick"
