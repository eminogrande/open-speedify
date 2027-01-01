#!/usr/bin/env bash
# Open Speedify one-liner installer.
#
#   Client (laptop):  curl -fsSL https://raw.githubusercontent.com/eminogrande/open-speedify/main/install.sh | bash
#   Relay (VPS):      curl -fsSL https://raw.githubusercontent.com/eminogrande/open-speedify/main/install.sh | bash -s -- relay
#
# Environment:
#   SPEEDBOND_FROM_SOURCE=1   build the binary with Go instead of downloading a Release
#   SPEEDBOND_PORT=4545       force the relay UDP port (relay mode)
set -euo pipefail

REPO="eminogrande/open-speedify"
RAW="https://raw.githubusercontent.com/${REPO}/main"
RELEASES="https://github.com/${REPO}/releases/latest/download"
SERVICE_FILE="speedbond-relay.service"
PREFIX="${PREFIX:-/usr/local}"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

MODE="client"
PORT="${SPEEDBOND_PORT:-}"
NAME=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    relay|client) MODE="$1"; shift ;;
    --port) PORT="${2:-}"; shift 2 ;;
    --name) NAME="${2:-}"; shift 2 ;;
    -h|--help)
      echo "Usage: install.sh [client|relay] [--port N] [--name LABEL]"
      exit 0 ;;
    *) echo "Unknown argument: $1" >&2; exit 2 ;;
  esac
done

SUDO=""
if [[ "$(id -u)" -ne 0 ]]; then
  mkdir -p "$PREFIX/bin" "$PREFIX/libexec" "$PREFIX/sbin" 2>/dev/null || true
  if [[ -w "$PREFIX" ]]; then
    SUDO=""
  elif command -v sudo >/dev/null 2>&1; then
    SUDO="sudo"
  else
    echo "Need root (or sudo) to install into $PREFIX." >&2; exit 1
  fi
fi

need() {
  command -v "$1" >/dev/null 2>&1 || { echo "Missing required command: $1" >&2; exit 1; }
}

detect_platform() {
  case "$(uname -s)" in
    Linux) OS="linux" ;;
    Darwin) OS="darwin" ;;
    *) echo "Unsupported OS: $(uname -s)" >&2; exit 1 ;;
  esac
  case "$(uname -m)" in
    x86_64|amd64) ARCH="amd64" ;;
    aarch64|arm64) ARCH="arm64" ;;
    *) echo "Unsupported arch: $(uname -m)" >&2; exit 1 ;;
  esac
  ASSET="speedbond-${OS}-${ARCH}"
}

fetch_binary() {
  local dest="$1"
  if [[ "${SPEEDBOND_FROM_SOURCE:-0}" != "1" ]] && command -v curl >/dev/null 2>&1; then
    if curl -fsSL --retry 2 -o "$dest" "${RELEASES}/${ASSET}"; then
      chmod 755 "$dest"
      return 0
    fi
    echo "Release download failed; falling back to building from source." >&2
  fi
  if command -v go >/dev/null 2>&1; then
    local src
    src="$(mktemp -d)"
    git clone --depth 1 "https://github.com/${REPO}.git" "$src/repo" >/dev/null 2>&1
    (cd "$src/repo" && GOOS="$OS" GOARCH="$ARCH" CGO_ENABLED=0 go build -o "$dest" .)
    chmod 755 "$dest"
    rm -rf "$src"
    return 0
  fi
  echo "No Release asset and no Go toolchain to build one." >&2
  exit 1
}

fetch_raw() {
  local path="$1" dest="$2"
  curl -fsSL --retry 2 -o "$dest" "${RAW}/${path}"
}

install_client() {
  need curl

  echo "==> Downloading ${ASSET}..."
  fetch_binary "$TMP_DIR/speedbond"

  echo "==> Installing binary, TUI and launcher into $PREFIX..."
  $SUDO mkdir -p "$PREFIX/libexec" "$PREFIX/bin"
  $SUDO install -m 755 "$TMP_DIR/speedbond" "$PREFIX/libexec/speedbond"
  if [[ "${SPEEDBOND_NO_TUI:-0}" != "1" ]]; then
    fetch_raw "speedbond-tui.py" "$TMP_DIR/speedbond-tui.py"
    $SUDO install -m 755 "$TMP_DIR/speedbond-tui.py" "$PREFIX/libexec/speedbond-tui.py"
    $SUDO tee "$PREFIX/bin/speedbond" >/dev/null <<WRAPPER
#!/bin/sh
# speedbond: with arguments runs the CLI; with none opens the TUI.
if [ \$# -gt 0 ]; then exec $PREFIX/libexec/speedbond "\$@"; fi
exec python3 $PREFIX/libexec/speedbond-tui.py "\$@"
WRAPPER
    $SUDO chmod 755 "$PREFIX/bin/speedbond"
  fi

  echo ""
  echo "✅ Client installed: speedbond"
  echo "Next: speedbond join <code from your relay>"
  echo "Then: speedbond   (TUI)  or  speedbond pick  (test the relay)"
}

relay_host() {
  local ip=""
  if command -v curl >/dev/null 2>&1; then
    ip="$(curl -fsS --max-time 3 https://api.ipify.org || true)"
  fi
  if [[ -z "$ip" ]]; then
    ip="$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src"){print $(i+1); exit}}' || true)"
  fi
  [[ -n "$ip" ]] || { echo "Could not detect the public IP; rerun with SPEEDBOND_HOST set." >&2; exit 1; }
  printf '%s' "$ip"
}

install_relay() {
  [[ "$OS" == "linux" ]] || { echo "Relay mode supports Linux only." >&2; exit 1; }
  need curl
  need openssl

  echo "==> Downloading ${ASSET}..."
  fetch_binary "$TMP_DIR/speedbond"

  if [[ -z "$PORT" ]]; then
    # Keep an already-running speedbond relay on its current UDP port so a
    # reinstall cannot silently move it from 4545 to 443.
    local existing=""
    existing="$(ss -ulnp 2>/dev/null | awk '/users:\(\("speedbond"/ {
      n = split($4, a, ":"); print a[n]; exit
    }')"
    if [[ -n "$existing" ]]; then
      PORT="$existing"
      echo "==> Keeping existing speedbond relay on UDP :${PORT}."
    elif ss -ulnp 2>/dev/null | grep -qE ":443\b"; then
      PORT=4545
      echo "==> UDP :443 already in use — using UDP :4545."
    else
      PORT=443
    fi
  fi

  echo "==> Installing relay binary and systemd service on UDP :${PORT}..."
  $SUDO mkdir -p "$PREFIX/sbin" /etc/speedbond
  $SUDO install -m 755 "$TMP_DIR/speedbond" "$PREFIX/sbin/speedbond"

  if [[ ! -f /etc/speedbond/relay.crt || ! -f /etc/speedbond/relay.key ]]; then
    $SUDO "$PREFIX/sbin/speedbond" cert -cert /etc/speedbond/relay.crt -key /etc/speedbond/relay.key >/dev/null
    $SUDO chmod 600 /etc/speedbond/relay.key
  fi
  local PIN
  PIN="$($SUDO openssl x509 -in /etc/speedbond/relay.crt -outform DER | sha256sum | awk '{print $1}')"

  local TOKEN
  if [[ ! -f /etc/speedbond/environment ]]; then
    TOKEN="$(openssl rand -hex 24)"
    printf 'SPEEDBOND_TOKEN=%s\n' "$TOKEN" | $SUDO tee /etc/speedbond/environment >/dev/null
    $SUDO chmod 600 /etc/speedbond/environment
  else
    TOKEN="$($SUDO awk -F= '/^SPEEDBOND_TOKEN=/{print $2; exit}' /etc/speedbond/environment)"
  fi

  fetch_raw "$SERVICE_FILE" "$TMP_DIR/speedbond-relay.service"
  sed "s|-listen :[0-9]*|-listen :${PORT}|g" "$TMP_DIR/speedbond-relay.service" \
    | $SUDO tee /etc/systemd/system/speedbond-relay.service >/dev/null

  if command -v ufw >/dev/null 2>&1 && $SUDO ufw status 2>/dev/null | grep -q "Status: active"; then
    $SUDO ufw allow "${PORT}/udp" >/dev/null || true
  fi

  $SUDO tee /etc/sysctl.d/99-speedbond-udp.conf >/dev/null <<'SYSCTL'
net.core.rmem_max = 26214400
net.core.wmem_max = 26214400
net.core.netdev_max_backlog = 10000
SYSCTL
  $SUDO sysctl --system >/dev/null 2>&1 || true

  $SUDO systemctl daemon-reload
  $SUDO systemctl enable --now speedbond-relay
  $SUDO systemctl restart speedbond-relay
  sleep 1
  $SUDO systemctl is-active --quiet speedbond-relay

  local HOST SERVER CODE LABEL
  HOST="${SPEEDBOND_HOST:-$(relay_host)}"
  SERVER="${HOST}:${PORT}"
  LABEL="${NAME:-🌐 $HOST}"
  CODE="speedbond:$(printf '%s|%s|%s' "$SERVER" "$PIN" "$TOKEN" | base64 | tr -d '\n=' | tr '+/' '-_')"

  echo ""
  echo "✅ Relay is live on UDP ${SERVER}"
  echo ""
  echo "On the client, paste this once:"
  echo "  speedbond join ${CODE}"
  echo ""
  echo "Or add it by hand (name ${LABEL}, server ${SERVER}):"
  echo "  pin   ${PIN}"
  echo "  token ${TOKEN}"
}

detect_platform
case "$MODE" in
  client) install_client ;;
  relay) install_relay ;;
esac
