#!/usr/bin/env bash
# Install an AI agent CLI for the console user (default: piagent). Run as root:   sudo ./agents/install-agent.sh claude|codex|gemini|copilot|opencode|goose|aider|qwen|ollama [--user NAME]
# Each agent still needs signing in once afterwards: see agents/INSTALL-AGENTS.md. Commands come from each project's own documentation (checked 2026-12-02);
# only claude and codex have been run end-to-end by the authors of this package.
set -euo pipefail
AGENT=${1:-}; shift || true
CUSER=piagent
while [ $# -gt 0 ]; do case "$1" in --user) CUSER=$2; shift;; *) echo "unknown option $1"; exit 1;; esac; shift; done
[ -n "$AGENT" ] || { sed -n 2,2p "$0"; exit 1; }
[ "$(id -u)" = 0 ] || { echo "run as root"; exit 1; }
id "$CUSER" >/dev/null 2>&1 || { echo "user $CUSER does not exist (install the console first, or pass --user)"; exit 1; }
HOME_DIR=$(getent passwd "$CUSER" | cut -d: -f6)
as_user() { runuser -u "$CUSER" -- env HOME="$HOME_DIR" PATH="$HOME_DIR/.local/bin:$HOME_DIR/.npm-global/bin:/usr/local/bin:/usr/bin:/bin" bash -lc "$1"; }
need_node() { # $1 = minimum major version
  command -v node >/dev/null && node -e "process.exit(+process.versions.node.split('.')[0] >= $1 ? 0 : 1)" ||
    { echo "Node.js $1+ is required for $AGENT (found: $(node -v 2>/dev/null || echo none)). Install a newer Node first - see https://nodejs.org or NodeSource."; exit 1; }
}
npm_user() { # install an npm package into the user's own prefix (no sudo needed)
  need_node "$2"; as_user "mkdir -p ~/.npm-global && npm config set prefix ~/.npm-global && npm install -g $1"
}
case "$AGENT" in
  claude)   as_user 'curl -fsSL https://claude.ai/install.sh | bash';;                    # native installer, no Node needed; 64-bit OS, 4 GB RAM recommended
  codex)    npm_user @openai/codex 18;;                                                       # alternative: curl -fsSL https://chatgpt.com/codex/install.sh | sh
  gemini)   npm_user @google/gemini-cli 20;;                                                  # Google has announced a successor (Antigravity CLI); check upstream
  copilot)  apt-get install -y libssl3 >/dev/null 2>&1 || true; npm_user @github/copilot 22;;  # needs Node 22+ and a Copilot subscription
  qwen)     npm_user @qwen-code/qwen-code@latest 22;;                                         # needs Node 22+
  opencode) as_user 'curl -fsSL https://opencode.ai/install | bash';;                         # v1; upstream also has a v2 installer (opencode.ai/v2/install)
  goose)    apt-get install -y bzip2 >/dev/null 2>&1 || true; as_user 'curl -fsSL https://github.com/aaif-goose/goose/releases/download/stable/download_cli.sh | CONFIGURE=false bash';;
  aider)    apt-get install -y pipx >/dev/null 2>&1 || true; as_user 'pipx install aider-chat';;   # Python 3.9-3.12 per upstream; it is a code-editing tool, not an ops agent
  ollama)   curl -fsSL https://ollama.com/install.sh | sh;;                                  # local models; commonly used as the back-end for opencode / goose / aider
  *) echo "unknown agent '$AGENT'"; exit 1;;
esac
echo
echo "Installed $AGENT for user $CUSER. Now sign in once (see agents/INSTALL-AGENTS.md), e.g.:  sudo -u $CUSER -H $AGENT"
