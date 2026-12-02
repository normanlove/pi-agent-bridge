#!/usr/bin/env bash
# End-to-end self test on throwaway ports and a throwaway directory (nothing outside $TMPDIR is touched).
#   sudo ./tests/selftest.sh       (root: pi-api chowns the files it writes). Uses a fake "claude" program for the console chat test
set -uo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
T=$(mktemp -d); PASS=0; FAIL=0; PIDS=()
cleanup() { for p in "${PIDS[@]}"; do kill "$p" 2>/dev/null; done; rm -rf "$T"; }
trap cleanup EXIT
ok()  { PASS=$((PASS+1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL $1  ${2:-}"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "(got '$2', wanted '$3')"; fi; }
has() { if printf '%s' "$2" | grep -q -- "$3"; then ok "$1"; else bad "$1" "(missing '$3' in: ${2:0:200})"; fi; }
AP=18791; CP=18822
echo "== install into $T"
PAC_PASSWORD='correct horse battery staple' bash "$HERE/install.sh" --prefix "$T" --console --port $AP --console-port $CP >"$T/install.log" 2>&1 && ok "install.sh --prefix --console" || { bad "install.sh" "$(tail -5 "$T/install.log")"; exit 1; }
export PI_API_ETC=$T/etc/pi-api PI_API_DATA=$T/var/lib/pi-api
python3 "$T/opt/pi-api/pi_api.py" serve >"$T/api.log" 2>&1 & PIDS+=($!)
for i in $(seq 1 20); do curl -fsS -m 1 http://127.0.0.1:$AP/v1/health >/dev/null 2>&1 && break; sleep 0.3; done
echo "== pi-api"
has "health (no token)" "$(curl -s http://127.0.0.1:$AP/v1/health)" '"ok": true'
ADM=$(cat "$T/root/.pi-api-admin-token"); RD=$(PI_API_ETC=$T/etc/pi-api python3 "$T/opt/pi-api/pi_api.py" token create ro --read --raw)
A() { curl -s -H "Authorization: Bearer $ADM" "$@"; }
check "no token -> 401" "$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:$AP/v1/info)" 401
has "info" "$(A http://127.0.0.1:$AP/v1/info)" '"hostname"'
has "exec" "$(A -X POST http://127.0.0.1:$AP/v1/exec -d '{"command":"echo hello-$((6*7))"}')" 'hello-42'
check "read token cannot exec -> 403" "$(curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $RD" -X POST http://127.0.0.1:$AP/v1/exec -d '{"command":"id"}')" 403
A -X PUT http://127.0.0.1:$AP/v1/files -d "{\"path\":\"$T/f.txt\",\"content\":\"one\"}" >/dev/null
has "overwrite keeps history" "$(A -X PUT http://127.0.0.1:$AP/v1/files -d "{\"path\":\"$T/f.txt\",\"content\":\"two\"}")" 'previous_version'
has "delete -> trash" "$(A -X DELETE "http://127.0.0.1:$AP/v1/files?path=$T/f.txt")" 'moved_to_trash'
echo "== piapi"
export PIAPI_URL=http://127.0.0.1:$AP/v1 PIAPI_TOKEN_FILE=$T/root/.pi-api-admin-token
P=$T/usr/local/bin/piapi
printf 'alpha\nbeta\nbeta\n' | "$P" write "$T/p.txt" >/dev/null; check "piapi write/get" "$("$P" get "$T/p.txt" 1 1)" alpha
printf '@@OLD\nalpha\n@@NEW\nALPHA\n' | "$P" edit "$T/p.txt" >/dev/null 2>&1; check "piapi edit" "$("$P" get "$T/p.txt" 1 1)" ALPHA
printf '@@OLD\nbeta\n@@NEW\nB\n' | "$P" edit "$T/p.txt" >/dev/null 2>&1; check "piapi edit refuses ambiguous" "$?" 1
has "piapi sh (multi-line, exit code)" "$(printf 'x=3\necho sum=$((x+4))\n' | "$P" sh 20 2>&1)" 'sum=7'
echo "== console"
mkdir -p "$T/fakebin" "$T/home"
cat > "$T/fakebin/claude" <<'EOF'
#!/bin/sh
cat >/dev/null
echo '{"type":"result","subtype":"success","result":"fake reply from claude","session_id":"sess1"}'
EOF
chmod +x "$T/fakebin/claude"
PATH="$T/fakebin:$PATH" HOME="$T/home" PAC_CONFIG="$T/etc/pi-agent-console/config.json" node "$T/opt/pi-agent-console/server.js" >"$T/console.log" 2>&1 & CPID=$!; PIDS+=($!)
for i in $(seq 1 20); do curl -s -m 1 http://127.0.0.1:$CP/ >/dev/null 2>&1 && break; sleep 0.3; done
C() { curl -s -b "$T/jar" -c "$T/jar" -H 'X-Requested-With: pac' -H 'Content-Type: application/json' "$@"; }
check "login page served" "$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:$CP/)" 200
check "api needs login -> 401" "$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:$CP/api/agents)" 401
check "wrong password -> 401" "$(C -o /dev/null -w '%{http_code}' -X POST http://127.0.0.1:$CP/api/login -d '{"password":"nope nope nope"}')" 401
has "right password" "$(C -X POST http://127.0.0.1:$CP/api/login -d '{"password":"correct horse battery staple"}')" '"ok":true'
has "agents list" "$(C http://127.0.0.1:$CP/api/agents)" '"id":"claude"'
check "POST without header refused" "$(curl -s -o /dev/null -w '%{http_code}' -b "$T/jar" -X POST http://127.0.0.1:$CP/api/chat -d '{}')" 403
R=$(C -X POST http://127.0.0.1:$CP/api/chat -d '{"text":"hi","agent":"claude","pi":"off"}'); JOB=$(printf '%s' "$R" | sed -n 's/.*"job":"\([a-f0-9]*\)".*/\1/p'); CONV=$(printf '%s' "$R" | sed -n 's/.*"conv":"\([a-f0-9]*\)".*/\1/p')
for i in $(seq 1 25); do J=$(C "http://127.0.0.1:$CP/api/job?id=$JOB"); printf '%s' "$J" | grep -q '"done":true' && break; sleep 0.3; done
has "chat reply relayed" "$J" 'fake reply from claude'
has "conversation saved" "$(C "http://127.0.0.1:$CP/api/conv?id=$CONV")" '"assistant"'
has "unknown Pi access level refused" "$(C -X POST http://127.0.0.1:$CP/api/chat -d '{"text":"x","agent":"claude","pi":"bogus"}')" 'no token installed'
echo "== https (self-signed)"
bash "$HERE/https/setup-https.sh" selfsigned --prefix "$T" --port 18443 >"$T/https.log" 2>&1 && ok "setup-https.sh selfsigned" || bad "setup-https.sh selfsigned" "$(tail -3 "$T/https.log")"
has "reports the https address" "$(cat "$T/https.log")" 'HTTPS_URL=https://'
check "private key not world-readable" "$(stat -c %a "$T/etc/pi-agent-console/tls/key.pem")" 640
has "certificate covers 127.0.0.1" "$(openssl x509 -in "$T/etc/pi-agent-console/tls/cert.pem" -noout -ext subjectAltName 2>/dev/null)" '127.0.0.1'
kill "$CPID" 2>/dev/null; wait "$CPID" 2>/dev/null
PATH="$T/fakebin:$PATH" HOME="$T/home" PAC_CONFIG="$T/etc/pi-agent-console/config.json" node "$T/opt/pi-agent-console/server.js" >"$T/console-tls.log" 2>&1 & PIDS+=($!)
for i in $(seq 1 20); do curl -sk -m 1 https://127.0.0.1:18443/ >/dev/null 2>&1 && break; sleep 0.3; done
check "page served over HTTPS" "$(curl -sk -o /dev/null -w '%{http_code}' https://127.0.0.1:18443/)" 200
check "certificate is not trusted without -k (self-signed)" "$(curl -s -o /dev/null -w '%{http_code}' -m 5 https://127.0.0.1:18443/)" 000
check "plain HTTP no longer works on that port" "$(curl -s -o /dev/null -w '%{http_code}' -m 5 http://127.0.0.1:18443/)" 000
has "login cookie is Secure over HTTPS" "$(curl -sk -i -H 'X-Requested-With: pac' -H 'Content-Type: application/json' -X POST https://127.0.0.1:18443/api/login -d '{"password":"correct horse battery staple"}' | tr -d '\r')" 'Secure'
echo "== https (certificate missing -> refuses to start rather than fall back to HTTP)"
rm -f "$T/etc/pi-agent-console/tls/key.pem"; kill $(jobs -p 2>/dev/null) 2>/dev/null
OUT=$(PAC_CONFIG="$T/etc/pi-agent-console/config.json" timeout 5 node "$T/opt/pi-agent-console/server.js" 2>&1); has "refuses to start without its certificate" "$OUT" 'refusing to start'
echo; echo "passed: $PASS   failed: $FAIL"; [ "$FAIL" = 0 ]
