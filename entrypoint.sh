#!/bin/sh
# Generate config.json from env and exec xray (VLESS + WS, no TLS inside
# the container — TLS is terminated by the platform's HTTPS domain /
# reverse proxy in the VLESS+WS+TLS deployment shape).
#
# Env:
#   PORT       listen port, injected by platform (default 8080, never hardcoded in config template)
#   UUID       VLESS user id; if unset, one is generated at startup and
#              printed to the process log only (never committed / baked in)
#   WS_PATH    WebSocket path (default /ws, leading slash enforced)
#   XRAY_BIN   xray binary path (default: /usr/local/bin/xray, ./xray, or PATH)
#   XRAY_CONFIG  where to write config (default /tmp/config.json)
set -eu

PORT="${PORT:-8080}"
WS_PATH="${WS_PATH:-/ws}"

case "$WS_PATH" in
  /*) : ;;
  *) WS_PATH="/$WS_PATH" ;;
esac

# Resolve xray binary (default to the lazy-download path; tolerate a
# missing exec bit by chmod-ing it first)
XRAY_BIN="${XRAY_BIN:-$HOME/xray-core/xray}"
if [ -e "$XRAY_BIN" ]; then
  [ -x "$XRAY_BIN" ] || chmod +x "$XRAY_BIN" 2>/dev/null || true
  BIN="$XRAY_BIN"
elif [ -x /usr/local/bin/xray ]; then
  BIN="/usr/local/bin/xray"
elif [ -x ./xray ]; then
  BIN="./xray"
elif command -v xray >/dev/null 2>&1; then
  BIN="$(command -v xray)"
else
  echo "[entrypoint] xray binary not found; use runtime-wrapper.sh (Route A) or the Dockerfile (Route B)" >&2
  exit 1
fi

# UUID: injected, or generated at startup
if [ -z "${UUID:-}" ]; then
  if UUID="$("$BIN" uuid 2>/dev/null)" && [ -n "$UUID" ]; then
    :
  else
    UUID="$(cat /proc/sys/kernel/random/uuid)"
  fi
  echo "[entrypoint] UUID not set via env; generated for this run: $UUID" >&2
  echo "[entrypoint] Persist this UUID in the local credential file (0600) if you need a stable node." >&2
fi

CONFIG="${XRAY_CONFIG:-/tmp/config.json}"

cat > "$CONFIG" <<EOF
{
  "log": { "loglevel": "warning" },
  "inbounds": [
    {
      "listen": "0.0.0.0",
      "port": $PORT,
      "protocol": "vless",
      "settings": {
        "clients": [ { "id": "$UUID", "flow": "" } ],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "ws",
        "security": "none",
        "wsSettings": { "path": "$WS_PATH" }
      },
      "sniffing": {
        "enabled": true,
        "destOverride": ["http", "tls", "quic"]
      }
    }
  ],
  "outbounds": [
    { "protocol": "freedom", "tag": "direct",
      "settings": { "domainStrategy": "UseIPv4" } },
    { "protocol": "blackhole", "tag": "blocked" }
  ]
}
EOF

echo "[entrypoint] xray VLESS+WS listening on 0.0.0.0:$PORT path=$WS_PATH" >&2
exec "$BIN" run -config "$CONFIG"
