#!/usr/bin/env bash
# pi-agent-bridge one-line installer.   Paste this into a terminal on the Pi:
#
#   curl -fsSL https://raw.githubusercontent.com/normanlove/pi-agent-bridge/main/get.sh | sudo bash
#
# It installs pi-api, the password-protected web console and the AI agents you choose, then offers to sign them in.
# Options go after "bash -s --":   curl -fsSL .../get.sh | sudo bash -s -- --agents claude,codex --lan
#   --agents LIST   comma list of: claude codex gemini copilot opencode goose qwen aider ollama   (or "all" / "none"; default: ask, or claude,codex when there is no terminal)
#   --no-console    install pi-api only (no web chat, no agents)
#   --lan           let the console be reached from your home network over plain HTTP (default: this Pi only; see docs/REVERSE-PROXY.md for HTTPS)
#   --no-signin     do not offer to sign the agents in
#   --yes           never ask questions (use defaults; a password is generated if PAC_PASSWORD is not set)
#   --ref REF       install a branch or tag instead of main            --prefix DIR   test install into DIR (no users, services or agents)
# Read this script before running it: curl ... | sudo bash runs whatever it downloads.
set -euo pipefail
REPO=${PAB_REPO:-normanlove/pi-agent-bridge}; REF=${PAB_REF:-main}
AGENTS=""; CONSOLE=1; LAN=0; SIGNIN=1; YES=0; PREFIX=""
while [ $# -gt 0 ]; do case "$1" in
  --agents) AGENTS=$2; shift;; --no-console) CONSOLE=0;; --lan) LAN=1;; --no-signin) SIGNIN=0;; --yes|-y) YES=1;;
  --ref) REF=$2; shift;; --prefix) PREFIX=$2; shift;; -h|--help) sed -n 2,14p "$0"; exit 0;;
  *) echo "unknown option $1 (try --help)" >&2; exit 1;; esac; shift; done
say() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
die() { echo "ERROR: $*" >&2; exit 1; }
[ "$(id -u)" = 0 ] || [ -n "$PREFIX" ] || die "run as root:  curl -fsSL https://raw.githubusercontent.com/$REPO/$REF/get.sh | sudo bash"
TTY=0; [ "$YES" = 0 ] && [ -r /dev/tty ] && { : < /dev/tty; } 2>/dev/null && TTY=1
ask() { local a; read -r -p "$1" a < /dev/tty; printf '%s' "$a"; }

# ---- 1. prerequisites
if [ -z "$PREFIX" ]; then
  say "Checking prerequisites"
  if command -v apt-get >/dev/null; then
    need=""; for p in curl ca-certificates python3 tar xz-utils; do dpkg -s "$p" >/dev/null 2>&1 || need="$need $p"; done
    if [ -n "$need" ]; then apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq $need >/dev/null; fi
  fi
  for c in curl python3 tar; do command -v "$c" >/dev/null || die "$c is required (install it with your package manager and run this again)"; done
  case "$(uname -m)" in aarch64|arm64|x86_64) ;; *) echo "WARNING: $(uname -m) is not 64-bit; most agents need a 64-bit OS." >&2;; esac
fi

# ---- 2. download this repository
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
if [ -n "${PAB_SRC:-}" ]; then say "Using local source $PAB_SRC"; mkdir -p "$WORK/src"; cp -a "$PAB_SRC/." "$WORK/src/"
else
  say "Downloading pi-agent-bridge ($REPO @ $REF)"
  mkdir -p "$WORK/src"; curl -fsSL "https://github.com/$REPO/archive/$REF.tar.gz" | tar -xz -C "$WORK/src" --strip-components=1 || die "download failed - check the network and that github.com/$REPO exists"
fi
cd "$WORK/src"; [ -f install.sh ] || die "the download does not look right (no install.sh)"
# shellcheck disable=SC1091
. lib/node.sh

# ---- 3. password for the web console
if [ "$CONSOLE" = 1 ] && [ -z "${PAC_PASSWORD:-}" ]; then
  if [ "$TTY" = 1 ]; then
    while :; do
      read -rs -p "Choose a password for the web console (10+ characters): " p1 < /dev/tty; echo
      [ "${#p1}" -ge 10 ] || { echo "Too short."; continue; }
      read -rs -p "Type it again: " p2 < /dev/tty; echo
      [ "$p1" = "$p2" ] && break; echo "They did not match."
    done; PAC_PASSWORD=$p1
  else
    PAC_PASSWORD=$(head -c 24 /dev/urandom | base64 | tr -d '/+=\n' | head -c 20); GENERATED=1
  fi
fi
export PAC_PASSWORD="${PAC_PASSWORD:-}"

# ---- 4. which agents
if [ "$CONSOLE" = 1 ] && [ -z "$AGENTS" ]; then
  if [ "$TTY" = 1 ]; then
    cat > /dev/tty <<'MENU'

Which AI agents should I install?  (they run on the Pi; each needs its own account or API key, you sign in afterwards)
  1) Claude Code            2) OpenAI Codex          3) Gemini CLI (experimental)   4) GitHub Copilot CLI (experimental)
  5) OpenCode (experimental) 6) Goose (experimental)  7) Qwen Code (experimental)    8) Aider (editor, not used by the console)
  9) Ollama (local models)   0) none for now
MENU
    sel=$(ask "Numbers separated by commas [1,2]: "); sel=${sel:-1,2}
    names=(none claude codex gemini copilot opencode goose qwen aider ollama); AGENTS=""
    IFS=', ' read -ra picks <<< "$sel"; for n in "${picks[@]}"; do [[ "$n" =~ ^[0-9]$ ]] && [ "$n" != 0 ] && AGENTS="$AGENTS,${names[$n]}"; done; AGENTS=${AGENTS#,}
  else AGENTS="claude,codex"; fi
fi
[ "$AGENTS" = all ] && AGENTS="claude,codex,gemini,copilot,opencode,goose,qwen,aider,ollama"
[ "$AGENTS" = none ] && AGENTS=""

# ---- 5. install pi-api (+ console)
ARGS=()
[ "$CONSOLE" = 1 ] && ARGS+=(--console)
[ "$LAN" = 1 ] && ARGS+=(--console-host 0.0.0.0)
[ -n "$PREFIX" ] && ARGS+=(--prefix "$PREFIX")
if [ "$CONSOLE" = 1 ] && [ -z "$PREFIX" ]; then ensure_node 18 || die "could not get Node.js 18+ (needed by the web console)"; fi
say "Installing pi-api$([ "$CONSOLE" = 1 ] && echo ' and the web console')"
bash ./install.sh ${ARGS[@]+"${ARGS[@]}"}

# ---- 6. agents
FAILED=(); DONE=()
if [ -n "$AGENTS" ] && [ -z "$PREFIX" ]; then
  IFS=',' read -ra LIST <<< "$AGENTS"
  for a in "${LIST[@]}"; do
    say "Installing agent: $a"
    if bash ./agents/install-agent.sh "$a"; then DONE+=("$a"); else FAILED+=("$a"); echo "!! $a failed to install (the rest continue) - see agents/INSTALL-AGENTS.md"; fi
  done
fi

# ---- 7. sign-in
login_cmd() { case "$1" in claude) echo "claude auth login";; codex) echo "codex login";; opencode) echo "opencode auth login";; goose) echo "goose configure";;
  gemini) echo "";; copilot) echo "copilot";; qwen) echo "qwen";; *) echo "";; esac; }
if [ "${#DONE[@]}" -gt 0 ] && [ "$SIGNIN" = 1 ] && [ "$TTY" = 1 ]; then
  for a in "${DONE[@]}"; do
    c=$(login_cmd "$a"); [ -n "$c" ] || continue
    r=$(ask "Sign $a in now? It prints a link to open on your phone or laptop. [Y/n] ")
    case "${r:-y}" in [Yy]*) runuser -u piagent -- env HOME="$(getent passwd piagent | cut -d: -f6)" PATH="/opt/pab-node/bin:$(getent passwd piagent | cut -d: -f6)/.local/bin:$(getent passwd piagent | cut -d: -f6)/.npm-global/bin:/usr/local/bin:/usr/bin:/bin" bash -lc "$c" < /dev/tty || echo "(sign-in did not finish - run it later: sudo -u piagent -H $c)";; esac
  done
fi

# ---- 8. summary
IP=$(hostname -I 2>/dev/null | awk '{print $1}')
say "All done"
if [ "$CONSOLE" = 1 ]; then
  echo "Web console : $([ "$LAN" = 1 ] && echo "http://${IP:-<pi-ip>}:8822  (plain HTTP on your home network - do not expose it to the internet)" || echo "http://127.0.0.1:8822  (this Pi only; for your phone/laptop use --lan or see docs/REVERSE-PROXY.md)")"
  [ "${GENERATED:-0}" = 1 ] && echo "Password    : $PAC_PASSWORD     <- generated for you, shown once; change it with: sudo node /opt/pi-agent-console/set-password.js /etc/pi-agent-console/config.json"
fi
echo "Admin token : saved in /root/.pi-api-admin-token   (read it with: sudo cat /root/.pi-api-admin-token)"
[ "${#DONE[@]}" -gt 0 ] && echo "Agents      : installed ${DONE[*]}"
[ "${#FAILED[@]}" -gt 0 ] && echo "Agents      : FAILED ${FAILED[*]}  (see agents/INSTALL-AGENTS.md)"
if [ "${#DONE[@]}" -gt 0 ] && { [ "$SIGNIN" = 0 ] || [ "$TTY" = 0 ]; }; then echo "Sign in     : run  sudo -u piagent -H <claude auth login | codex login | ...>  once per agent (agents/INSTALL-AGENTS.md)"; fi
echo "Docs        : https://github.com/$REPO   - read SECURITY.md: Full access means the agent can change anything on this Pi."
