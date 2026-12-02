#!/usr/bin/env bash
# Put HTTPS on the web console.   sudo ./https/setup-https.sh MODE [options]
#   tailscale                 install Tailscale (if needed), sign this Pi in, and publish the console on your tailnet with a real certificate. (recommended)
#   domain --domain NAME [--email ADDR]   Let's Encrypt certificate for NAME via certbot (NAME must point at this Pi; ports 80 and 443 must reach it)
#   selfsigned                self-signed certificate for this network (encrypted; browsers warn once)
# Options: --port N (the HTTPS port for selfsigned/domain)   --prefix DIR (test install made with install.sh --prefix)
# Environment: TS_AUTHKEY (Tailscale auth key, for a non-interactive sign-in)
# Prints  HTTPS_URL=...  on success. On failure it exits non-zero and leaves the console on plain local HTTP (127.0.0.1), as before.
set -euo pipefail
MODE=${1:-}; shift || true
DOMAIN=""; EMAIL=""; PORT=""; PREFIX=""; CUSER=piagent
while [ $# -gt 0 ]; do case "$1" in
  --domain) DOMAIN=$2; shift;; --email) EMAIL=$2; shift;; --port) PORT=$2; shift;; --prefix) PREFIX=$2; shift;; --user) CUSER=$2; shift;;
  *) echo "unknown option $1" >&2; exit 1;; esac; shift; done
die() { echo "ERROR: $*" >&2; exit 1; }
say() { echo "==> $*"; }
case "$MODE" in tailscale|domain|selfsigned) ;; *) sed -n 2,9p "$0"; exit 1;; esac
[ "$(id -u)" = 0 ] || [ -n "$PREFIX" ] || die "run as root (sudo)"
CETC=$PREFIX/etc/pi-agent-console; CFG=$CETC/config.json; TLS=$CETC/tls
[ -f "$CFG" ] || die "the web console is not installed ($CFG missing) - run install.sh --console first"
SYSTEMD=0; [ -z "$PREFIX" ] && command -v systemctl >/dev/null && SYSTEMD=1

cfg_set() { python3 - "$CFG" "$@" <<'PY'
import json, sys
f = sys.argv[1]; d = json.load(open(f))
for kv in sys.argv[2:]:
    k, v = kv.split('=', 1); d[k] = json.loads(v)
open(f, 'w').write(json.dumps(d, indent=2) + '\n')
PY
}
cfg_get() { python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get(sys.argv[2], ""))' "$CFG" "$1"; }
restart_console() {
  [ "$SYSTEMD" = 1 ] || return 0
  systemctl restart pi-agent-console; sleep 2
  systemctl is-active --quiet pi-agent-console || die "the console did not restart: journalctl -u pi-agent-console -n 30   (to undo: set tlsCert and tlsKey to \"\" and host to 127.0.0.1 in $CFG, then restart it)"
}
lan_ip() { hostname -I 2>/dev/null | awk '{print $1}'; }
tls_dir() { mkdir -p "$TLS"; chmod 750 "$TLS"; [ -n "$PREFIX" ] || chown root:"$CUSER" "$TLS"; }
tls_perm() { chmod 644 "$TLS/cert.pem"; chmod 640 "$TLS/key.pem"; [ -n "$PREFIX" ] || chown root:"$CUSER" "$TLS/cert.pem" "$TLS/key.pem"; }

case "$MODE" in
# ------------------------------------------------------------------------------------------------ self-signed
selfsigned)
  command -v openssl >/dev/null || { [ -n "$PREFIX" ] || apt-get install -y openssl >/dev/null 2>&1; }; command -v openssl >/dev/null || die "openssl is required (sudo apt install openssl)"
  PORT=${PORT:-8443}; H=$(hostname); SAN="DNS:$H,DNS:$H.local,DNS:localhost,IP:127.0.0.1"
  for ip in $(hostname -I 2>/dev/null); do SAN="$SAN,IP:$ip"; done
  say "Creating a self-signed certificate for $H (valid ~2 years)"
  tls_dir
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 825 -subj "/CN=$H" -addext "subjectAltName=$SAN" \
    -keyout "$TLS/key.pem" -out "$TLS/cert.pem" 2>/dev/null || die "openssl could not create the certificate"
  tls_perm
  cfg_set host='"0.0.0.0"' port="$PORT" tlsCert="\"$TLS/cert.pem\"" tlsKey="\"$TLS/key.pem\"" secureCookie=true hsts=false
  restart_console
  FP=$(openssl x509 -in "$TLS/cert.pem" -noout -fingerprint -sha256 | cut -d= -f2)
  IP=$(lan_ip); URL="https://${IP:-$H}:$PORT"
  echo; echo "Your browser will say the certificate is not trusted, because this Pi signed it itself. That is expected: the traffic IS encrypted."
  echo "Check the warning page shows this fingerprint, then accept it once:  SHA-256 $FP"
  echo "HTTPS_URL=$URL";;

# ------------------------------------------------------------------------------------------------ Let's Encrypt
domain)
  [ -n "$DOMAIN" ] || die "domain mode needs --domain NAME"
  [[ "$DOMAIN" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]] && [[ "$DOMAIN" == *.* ]] || die "'$DOMAIN' does not look like a domain name"
  [ -n "$PREFIX" ] && die "domain mode cannot be tested with --prefix"
  PORT=${PORT:-443}
  PUB=$(curl -fsS -m 8 https://api.ipify.org 2>/dev/null || true); RES=$(getent ahostsv4 "$DOMAIN" 2>/dev/null | awk 'NR==1{print $1}')
  [ -n "$RES" ] || die "$DOMAIN does not resolve to an address yet: create the DNS record (an A record to your home's public IP${PUB:+, currently $PUB}) and try again"
  [ -z "$PUB" ] || [ "$RES" = "$PUB" ] || echo "WARNING: $DOMAIN points to $RES but this network's public address looks like $PUB. Let's Encrypt will fail unless that is intended (CGNAT, a proxy, or a changed IP)."
  if ss -ltn 2>/dev/null | awk '{print $4}' | grep -qE '(:|\])80$'; then die "something already listens on port 80 (a web server?). certbot's standalone mode needs port 80 free while it issues and renews. Stop that service, or use --https tailscale instead."; fi
  if ss -ltn 2>/dev/null | awk '{print $4}' | grep -qE "(:|\\])$PORT\$"; then die "something already listens on port $PORT"; fi
  say "Installing certbot"; DEBIAN_FRONTEND=noninteractive apt-get install -y certbot >/dev/null 2>&1 || die "could not install certbot"
  tls_dir
  HOOK=/etc/letsencrypt/renewal-hooks/deploy/pi-agent-console; mkdir -p "$(dirname "$HOOK")"
  cat > "$HOOK" <<EOF
#!/bin/sh
# copies the renewed certificate where the (unprivileged) console can read it, then restarts the console
install -m 644 "/etc/letsencrypt/live/$DOMAIN/fullchain.pem" "$TLS/cert.pem"
install -m 640 -g $CUSER "/etc/letsencrypt/live/$DOMAIN/privkey.pem" "$TLS/key.pem"
systemctl restart pi-agent-console
EOF
  chmod 755 "$HOOK"
  say "Asking Let's Encrypt for a certificate for $DOMAIN (needs ports 80 and 443 forwarded to this Pi)"
  CB=(certbot certonly --standalone --non-interactive --agree-tos --no-eff-email -d "$DOMAIN"); if [ -n "$EMAIL" ]; then CB+=(-m "$EMAIL"); else CB+=(--register-unsafely-without-email); fi
  "${CB[@]}" || die "Let's Encrypt refused or could not reach this Pi. Check: DNS for $DOMAIN, router forwarding of ports 80 and 443 to this Pi, and that nothing else uses port 80. Nothing was changed on the console."
  "$HOOK" 2>/dev/null || true; tls_perm 2>/dev/null || true
  [ -s "$TLS/cert.pem" ] && [ -s "$TLS/key.pem" ] || die "the certificate was issued but could not be copied to $TLS"
  if [ "$SYSTEMD" = 1 ] && [ "$PORT" -lt 1024 ]; then
    mkdir -p /etc/systemd/system/pi-agent-console.service.d
    printf '[Service]\nAmbientCapabilities=CAP_NET_BIND_SERVICE\nCapabilityBoundingSet=CAP_NET_BIND_SERVICE\n' > /etc/systemd/system/pi-agent-console.service.d/https.conf
    systemctl daemon-reload
  fi
  cfg_set host='"0.0.0.0"' port="$PORT" tlsCert="\"$TLS/cert.pem\"" tlsKey="\"$TLS/key.pem\"" secureCookie=true hsts=true
  restart_console
  echo; echo "The console is now on the internet at this address. Use a long password, keep ports 80/443 forwarded (80 is needed for renewals), and read SECURITY.md."
  [ "$PORT" = 443 ] && echo "HTTPS_URL=https://$DOMAIN" || echo "HTTPS_URL=https://$DOMAIN:$PORT";;

# ------------------------------------------------------------------------------------------------ Tailscale
tailscale)
  [ -n "$PREFIX" ] && die "tailscale mode cannot be tested with --prefix"
  command -v systemctl >/dev/null || die "Tailscale needs systemd"
  if ! command -v tailscale >/dev/null; then say "Installing Tailscale (official installer: https://tailscale.com/install.sh)"; curl -fsSL https://tailscale.com/install.sh | sh || die "the Tailscale installer failed"; fi
  if ! tailscale status >/dev/null 2>&1; then
    say "Sign this Pi in to Tailscale"
    if [ -n "${TS_AUTHKEY:-}" ]; then tailscale up --authkey "$TS_AUTHKEY" || die "tailscale up failed"
    elif [ -r /dev/tty ]; then echo "Tailscale will print a link: open it on your phone or laptop and sign in (a free account is fine)."; tailscale up < /dev/tty || die "tailscale up did not finish"
    else die "Tailscale needs you to sign in: run  sudo tailscale up  (or set TS_AUTHKEY), then run this script again"; fi
  fi
  DNS=$(tailscale status --json 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["Self"]["DNSName"].rstrip("."))' 2>/dev/null || true)
  [ -n "$DNS" ] || die "could not read this Pi's Tailscale name (is MagicDNS on? https://login.tailscale.com/admin/dns)"
  CPORT=$(cfg_get port); CPORT=${CPORT:-8822}
  say "Publishing the console on your tailnet with HTTPS"
  OUT=$(tailscale serve --bg --https=443 "http://127.0.0.1:$CPORT" 2>&1) || { echo "$OUT"; die "tailscale serve failed"; }
  echo "$OUT" | head -8
  cfg_set host='"127.0.0.1"' port="$CPORT" tlsCert='""' tlsKey='""' secureCookie=true hsts=false
  restart_console
  echo
  echo "ONE-TIME STEP (if the address below shows a certificate error): in the Tailscale admin console open https://login.tailscale.com/admin/dns , make sure MagicDNS is on and press 'Enable HTTPS' under HTTPS Certificates."
  echo "Install Tailscale on your phone/laptop and sign in to the same account to reach it. Only your own devices can; it is not on the public internet."
  echo "HTTPS_URL=https://$DNS";;
esac
