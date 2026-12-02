#!/usr/bin/env bash
# Install an AI agent CLI for the console user (default: piagent). Run as root:   sudo ./agents/install-agent.sh claude|codex|gemini|copilot|opencode|goose|aider|qwen|ollama [--user NAME]
# Each agent still needs signing in once afterwards: see agents/INSTALL-AGENTS.md. Commands come from each project's own documentation (checked 2026-12-02);
# every installer except ollama was run on a Raspberry Pi 5 (Debian 13) and the program started; only claude and codex have been used for chats through the console.
set -euo pipefail
AGENT=${1:-}; shift || true
CUSER=piagent
while [ $# -gt 0 ]; do case "$1" in --user) CUSER=$2; shift;; *) echo "unknown option $1"; exit 1;; esac; shift; done
[ -n "$AGENT" ] || { sed -n 2,2p "$0"; exit 1; }
[ "$(id -u)" = 0 ] || { echo "run as root"; exit 1; }
id "$CUSER" >/dev/null 2>&1 || { echo "user $CUSER does not exist (install the console first, or pass --user)"; exit 1; }
HOME_DIR=$(getent passwd "$CUSER" | cut -d: -f6)
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd); . "$HERE/lib/node.sh"
as_user() { runuser -u "$CUSER" -- env HOME="$HOME_DIR" bash -c "cd '$HOME_DIR' && export PATH='$PATH:$HOME_DIR/.local/bin:$HOME_DIR/.npm-global/bin:/usr/local/bin:/usr/bin:/bin'; $1"; }
need_node() { ensure_node "$1" "${2:-}" || { echo "Could not get Node.js $1+ for $AGENT - see https://nodejs.org"; exit 1; }; }   # installs a private Node under /opt/pab-node when the system one is too old
npm_user() { # install an npm package into the user's own prefix (no sudo needed)
  need_node "$2" npm; as_user "mkdir -p ~/.npm-global && npm config set prefix ~/.npm-global && npm install -g $1"
}
case "$AGENT" in
  claude)   as_user 'curl -fsSL https://claude.ai/install.sh | bash';;                    # native installer, no Node needed; 64-bit OS, 4 GB RAM recommended
  codex)    npm_user @openai/codex 18;;                                                       # alternative: curl -fsSL https://chatgpt.com/codex/install.sh | sh
  gemini)   npm_user @google/gemini-cli 20;;                                                  # Google has announced a successor (Antigravity CLI); check upstream
  copilot)  apt-get install -y libssl3 >/dev/null 2>&1 || true; npm_user @github/copilot 22;;  # needs Node 22+ and a Copilot subscription
  qwen)     npm_user @qwen-code/qwen-code@latest 22;;                                         # needs Node 22+
  opencode) as_user 'curl -fsSL https://opencode.ai/install | bash && mkdir -p ~/.local/bin && ln -sf ~/.opencode/bin/opencode ~/.local/bin/opencode';;   # the installer uses ~/.opencode/bin, which is not on PATH                         # v1; upstream also has a v2 installer (opencode.ai/v2/install)
  goose)    apt-get install -y bzip2 >/dev/null 2>&1 || true; as_user 'curl -fsSL https://github.com/aaif-goose/goose/releases/download/stable/download_cli.sh | CONFIGURE=false bash';;
  aider)    as_user 'curl -LsSf https://astral.sh/uv/install.sh | sh && ~/.local/bin/uv tool install --python 3.12 aider-chat';;   # uv fetches Python 3.12: pipx fails on Python 3.13 (numpy). A code-editing tool, not an ops agent
  ollama)   curl -fsSL https://ollama.com/install.sh | sh;;                                  # local models; commonly used as the back-end for opencode / goose / aider
  *) echo "unknown agent '$AGENT'"; exit 1;;
esac
echo
echo "Installed $AGENT for user $CUSER. Now sign in once (see agents/INSTALL-AGENTS.md), e.g.:  sudo -u $CUSER -H $AGENT"
