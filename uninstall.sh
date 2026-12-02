#!/usr/bin/env bash
# Remove pi-agent-bridge services and programs. Keeps tokens, audit log, history, trash and chats unless --purge is given.
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run as root"; exit 1; }
PURGE=0; [ "${1:-}" = "--purge" ] && PURGE=1
for s in pi-agent-console pi-api; do
  systemctl disable --now "$s" 2>/dev/null || true; rm -f "/etc/systemd/system/$s.service"
done
systemctl daemon-reload 2>/dev/null || true
rm -rf /opt/pi-api /opt/pi-agent-console; rm -f /usr/local/bin/pi-api /usr/local/bin/piapi /usr/local/bin/pi-agent-https
if [ "$PURGE" = 1 ]; then
  rm -rf /etc/pi-api /var/lib/pi-api /etc/pi-agent-console /var/lib/pi-agent-console /root/.pi-api-admin-token
  userdel piagent 2>/dev/null || true
  echo "Removed everything, including tokens, history, trash and chats."
else
  echo "Removed services and programs. Kept /etc/pi-api, /var/lib/pi-api, /etc/pi-agent-console, /var/lib/pi-agent-console (add --purge to delete them) and the piagent user."
fi
