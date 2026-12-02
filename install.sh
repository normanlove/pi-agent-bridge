#!/usr/bin/env bash
# pi-agent-bridge installer - installs pi-api (and optionally the web console) on a Raspberry Pi / Debian-family Linux.
#   sudo ./install.sh                      pi-api only (127.0.0.1:8791) + the `piapi` command + an admin token file
#   sudo ./install.sh --console            also the password-protected web console (127.0.0.1:8822)
# Options: --port N   --console-port N   --console-host ADDR (default 127.0.0.1; 0.0.0.0 = reachable on your network over plain HTTP)   --user NAME (console user, default piagent)   --no-systemd   --prefix DIR (test install into DIR, no users/services)
set -euo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
PORT=8791; CPORT=8822; CHOST=127.0.0.1; CONSOLE=0; NOSYS=0; PREFIX=""; CUSER=piagent
die() { echo "ERROR: $*" >&2; exit 1; }
say() { echo "==> $*"; }
while [ $# -gt 0 ]; do case "$1" in
  --console) CONSOLE=1;; --no-systemd) NOSYS=1;; --port) PORT=$2; shift;; --console-port) CPORT=$2; shift;; --console-host) CHOST=$2; shift;;
  --user) CUSER=$2; shift;; --prefix) PREFIX=$(mkdir -p "$2" && cd "$2" && pwd); NOSYS=1; shift;;
  -h|--help) sed -n 2,6p "$0"; exit 0;; *) die "unknown option $1 (try --help)";; esac; shift; done
[ "$(id -u)" = 0 ] || [ -n "$PREFIX" ] || die "run as root (sudo ./install.sh)"
command -v python3 >/dev/null || die "python3 is required (sudo apt install python3)"
python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3,8) else 1)' || die "Python 3.8+ is required"
command -v curl >/dev/null || die "curl is required (sudo apt install curl)"

OPT=$PREFIX/opt/pi-api; ETC=$PREFIX/etc/pi-api; DATA=$PREFIX/var/lib/pi-api; BIN=$PREFIX/usr/local/bin
mkdir -p "$OPT" "$ETC" "$DATA" "$BIN"; chmod 700 "$ETC" "$DATA"

say "Installing pi-api to $OPT"
install -m 755 "$HERE/pi-api/pi_api.py" "$OPT/pi_api.py"
cat > "$BIN/pi-api" <<EOF
#!/bin/sh
# pi-api helper:  pi-api token create NAME [--read] [--raw] | token list | token revoke NAME | status | log [N] | restart | stop | start
export PI_API_ETC="$ETC" PI_API_DATA="$DATA"
case "\$1" in
  status)  exec systemctl status pi-api --no-pager ;;
  restart|stop|start) exec systemctl "\$1" pi-api ;;
  log)     exec tail -n "\${2:-30}" "$DATA/audit.log" ;;
  *)       exec /usr/bin/env python3 "$OPT/pi_api.py" "\$@" ;;
esac
EOF
chmod 755 "$BIN/pi-api"
sed "s#^BASE=.*#BASE=\${PIAPI_URL:-http://127.0.0.1:$PORT/v1}#" "$HERE/bin/piapi" > "$BIN/piapi"; chmod 755 "$BIN/piapi"
[ -f "$ETC/config.json" ] || { printf '{"host": "127.0.0.1", "port": %s, "allow_ips": []}\n' "$PORT" > "$ETC/config.json"; chmod 600 "$ETC/config.json"; }

unit() { # name, description, user, exec, workdir-or-empty, extra
  cat <<EOF
[Unit]
Description=$2
After=network.target

[Service]
Type=simple
User=$3
ExecStart=$4
Restart=always
RestartSec=3
UMask=0022
$5

[Install]
WantedBy=multi-user.target
EOF
}
if [ "$NOSYS" = 0 ]; then
  command -v systemctl >/dev/null || die "systemd not found: re-run with --no-systemd and start it yourself: python3 $OPT/pi_api.py serve"
  unit pi-api "pi-api remote control API" root "/usr/bin/python3 $OPT/pi_api.py serve" "" > /etc/systemd/system/pi-api.service
  systemctl daemon-reload; systemctl enable --now pi-api
  for i in 1 2 3 4 5 6 7 8 9 10; do curl -fsS -m 2 "http://127.0.0.1:$PORT/v1/health" >/dev/null 2>&1 && break; sleep 1; done
  curl -fsS -m 3 "http://127.0.0.1:$PORT/v1/health" >/dev/null || die "pi-api did not start: journalctl -u pi-api -n 30"
  say "pi-api is running on 127.0.0.1:$PORT"
fi

TOKFILE=$PREFIX/root/.pi-api-admin-token
if ! PI_API_ETC=$ETC PI_API_DATA=$DATA python3 "$OPT/pi_api.py" token list 2>/dev/null | grep -q .; then
  mkdir -p "$(dirname "$TOKFILE")"
  PI_API_ETC=$ETC PI_API_DATA=$DATA python3 "$OPT/pi_api.py" token create admin --raw > "$TOKFILE"; chmod 600 "$TOKFILE"
  say "Created an admin token, saved (not shown) in $TOKFILE"
fi

if [ "$CONSOLE" = 1 ]; then
  command -v node >/dev/null || die "Node.js 18+ is required for the console (sudo apt install nodejs, or see https://nodejs.org)"
  node -e 'process.exit(+process.versions.node.split(".")[0] >= 18 ? 0 : 1)' || die "Node.js 18+ is required for the console (found $(node -v))"
  CHOME=$PREFIX/var/lib/pi-agent-console; COPT=$PREFIX/opt/pi-agent-console; CETC=$PREFIX/etc/pi-agent-console
  say "Installing the web console to $COPT"
  if [ -z "$PREFIX" ] && ! id "$CUSER" >/dev/null 2>&1; then useradd --system --create-home --home-dir "$CHOME" --shell /bin/bash "$CUSER"; fi
  mkdir -p "$COPT/public" "$CETC" "$CHOME"
  install -m 644 "$HERE/console/server.js" "$HERE/console/pi-mcp.js" "$HERE/console/set-password.js" "$COPT/"
  install -m 644 "$HERE/console/public/index.html" "$COPT/public/index.html"
  install -m 644 "$HERE/docs/AGENT-GUIDE.md" "$COPT/agent-guide.md"
  install -m 755 "$HERE/https/setup-https.sh" "$BIN/pi-agent-https"   # kept as a command so HTTPS can be set up or changed later: sudo pi-agent-https tailscale|domain|selfsigned
  TOKRAW() { PI_API_ETC=$ETC PI_API_DATA=$DATA python3 "$OPT/pi_api.py" token create "$1" ${2:+--read} --raw; }
  [ -s "$CHOME/.pi-admin-token" ] || { TOKRAW console-admin > "$CHOME/.pi-admin-token" 2>/dev/null || true; }
  [ -s "$CHOME/.pi-read-token" ]  || { TOKRAW console-read read > "$CHOME/.pi-read-token" 2>/dev/null || true; }
  chmod 600 "$CHOME/.pi-admin-token" "$CHOME/.pi-read-token"
  if [ ! -f "$CETC/config.json" ]; then
    printf '{\n  "host": "%s",\n  "port": %s,\n  "dataDir": "%s",\n  "piapi": "%s",\n  "apiUrl": "http://127.0.0.1:%s/v1",\n  "secret": "%s"\n}\n' "$CHOST" "$CPORT" "$CHOME" "$BIN/piapi" "$PORT" "$(head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n')" > "$CETC/config.json"
  fi
  if [ -z "$PREFIX" ]; then chown -R "$CUSER:$CUSER" "$CHOME"; chown root:"$CUSER" "$CETC" "$CETC/config.json"; chmod 750 "$CETC"; chmod 640 "$CETC/config.json"; fi
  # the console's own sub-URL for pi-api (token files are read by piapi via PIAPI_TOKEN_FILE)
  if [ -t 0 ] && [ -z "${PAC_PASSWORD:-}" ]; then read -rsp "Choose a console password (10+ characters): " PAC_PASSWORD; echo; fi
  if [ -n "${PAC_PASSWORD:-}" ]; then PAC_PASSWORD=$PAC_PASSWORD node "$COPT/set-password.js" "$CETC/config.json" >/dev/null && say "Console password set"; else say "No password set yet: run  sudo PAC_PASSWORD='long passphrase' node $COPT/set-password.js $CETC/config.json"; fi
  if [ "$NOSYS" = 0 ]; then
    unit pi-agent-console "pi-agent-console web chat for AI agents" "$CUSER" "$(command -v node) $COPT/server.js" "Environment=HOME=$CHOME
Environment=PAC_CONFIG=$CETC/config.json
EnvironmentFile=-$CETC/env
WorkingDirectory=$CHOME
NoNewPrivileges=yes
PrivateTmp=yes
ProtectSystem=full" > /etc/systemd/system/pi-agent-console.service
    systemctl daemon-reload; systemctl enable --now pi-agent-console
    say "Console running on 127.0.0.1:$CPORT (put HTTPS in front of it: docs/REVERSE-PROXY.md)"
  fi
fi

cat <<EOF

Done.
  Admin token file : $TOKFILE   (use:  PIAPI_TOKEN_FILE=$TOKFILE piapi run 'uname -a')
  New tokens       : pi-api token create NAME [--read]
  AI agents        : see agents/INSTALL-AGENTS.md  (or: sudo ./agents/install-agent.sh claude)
  Keep pi-api on 127.0.0.1 and put HTTPS or a VPN in front of anything reachable from the internet. Read SECURITY.md first.
EOF
