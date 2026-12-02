# Installing AI agents on the Pi

Run everything as the console user (`piagent`), not root: `sudo ./agents/install-agent.sh NAME` does that for you. After installing, **sign in once** so the console can use the agent. Commands below were taken from each project's own documentation on 2026-12-02; agents change fast, so if one fails check the linked upstream page. The `install-agent.sh` installers for every agent except Ollama were run on a Raspberry Pi 5 and each program started (`--version`). **Only Claude Code and Codex have been used for real chats through the console**; the other adapters follow each project's documented non-interactive flags but are untested.

Requirements: a **64-bit** Raspberry Pi OS / Debian (`uname -m` should say `aarch64`). Pi 4/5 with 4 GB+ RAM for the agents that run locally as a Node/native program; the models themselves run in the vendor's cloud (except Ollama).

| Agent | Install (as piagent) | Sign in | Non-interactive mode the console uses | Needs | Status |
|---|---|---|---|---|---|
| **Claude Code** | `curl -fsSL https://claude.ai/install.sh \| bash` ([docs](https://code.claude.com/docs/en/quickstart)) | `claude auth login` (prints a link; open it on any device and paste the code back) or set `ANTHROPIC_API_KEY` | `claude -p --output-format stream-json` | Claude subscription or API key; 4 GB RAM; no Node needed | tested |
| **OpenAI Codex CLI** | `npm install -g @openai/codex` or `curl -fsSL https://chatgpt.com/codex/install.sh \| sh` ([repo](https://github.com/openai/codex)) | `codex login` (for a headless Pi try `codex login --device-auth`) or set `OPENAI_API_KEY` | `codex exec --json` (Pi tools via the bundled MCP server) | ChatGPT plan or API key; Node 18+ for npm | tested |
| **Gemini CLI** | `npm install -g @google/gemini-cli` ([docs](https://geminicli.com/docs/get-started/installation/)) | set `GEMINI_API_KEY` (headless use generally needs a key) | `gemini -p "..." --yolo` | Node 20+. Google has said a successor (Antigravity CLI) exists: check upstream | installer tested; console adapter untested |
| **GitHub Copilot CLI** | `npm install -g @github/copilot` or `curl -fsSL https://gh.io/copilot-install \| bash` ([docs](https://docs.github.com/en/copilot/how-tos/copilot-cli/set-up-copilot-cli/install-copilot-cli)) | run `copilot` and use `/login`, or set `GH_TOKEN` | `copilot -p "..." --allow-tool='shell(piapi:*)'` | Node 22+ (npm route), `libssl3`, Copilot subscription | installer tested; console adapter untested |
| **OpenCode** | `curl -fsSL https://opencode.ai/install \| bash` (v2: `.../v2/install`) ([repo](https://github.com/anomalyco/opencode)) | `opencode auth login` | `opencode run "..."` | any provider key, or a local Ollama | installer tested; console adapter untested |
| **Goose** | `curl -fsSL https://github.com/aaif-goose/goose/releases/download/stable/download_cli.sh \| CONFIGURE=false bash` ([docs](https://goose-docs.ai/docs/getting-started/installation/)) | `goose configure` | `goose run -t "..."` | `bzip2`; provider key or Ollama | installer tested; console adapter untested |
| **Qwen Code** | `npm install -g @qwen-code/qwen-code@latest` ([repo](https://github.com/QwenLM/qwen-code)) | run `qwen` and `/auth`, or an OpenAI-compatible key / local model | `qwen -p "..." --yolo` | Node 22+ | installer tested; console adapter untested |
| **Aider** | `curl -LsSf https://astral.sh/uv/install.sh \| sh && uv tool install --python 3.12 aider-chat` ([docs](https://aider.chat/docs/install.html)) | provider key in the environment | `aider --message "..." --yes-always` | `uv` supplies Python 3.12 (plain `pipx install` failed on Python 3.13 in our test) | not in the console: it edits a git project, it is not an ops agent |
| **Ollama** (local models) | `curl -fsSL https://ollama.com/install.sh \| sh` ([ollama.com](https://ollama.com)) | none; `ollama pull MODEL` | `ollama run MODEL "..."` | not verified against current docs. A Pi 5 only runs small (1-4B) models at usable speed. Best used as the back-end for OpenCode / Goose / Aider | untested |

Node.js: Raspberry Pi OS ships Node 18-20. Agents marked Node 22+ need a newer Node: install it from [NodeSource](https://github.com/nodesource/distributions) or [nodejs.org](https://nodejs.org) (the Pi needs `linux-arm64` builds), then re-run the installer.

## API keys

Put keys in `/etc/pi-agent-console/env` (create it: `sudo install -m 640 -o root -g piagent /dev/null /etc/pi-agent-console/env`), one `NAME=value` per line, then `sudo systemctl restart pi-agent-console`:

```
ANTHROPIC_API_KEY=...
OPENAI_API_KEY=...
GEMINI_API_KEY=...
```

## Signing in on a headless Pi

Agents that use a browser login print a link (and sometimes a code). Run the login command over SSH as `piagent`, e.g. `sudo -u piagent -H claude auth login`, open the printed link in a browser on your laptop or phone, sign in, and paste the code back into the terminal. Credentials are stored in `/var/lib/pi-agent-console` (the `piagent` home).

## Which agent for what

- **Claude Code** and **Codex** are the best-tested here and handle multi-step Pi administration well.
- For a **free / local** setup use OpenCode or Goose pointed at Ollama; expect slower, less reliable answers on a Pi.
- Anything you add yourself: copy one `args:` entry in `console/server.js` (`AGENTS`), set `parse: 'text'`, and the console will relay its stdout.

## Adding Pi access to an agent that is not in the console

Any agent that can run shell commands can use `piapi` (`PIAPI_TOKEN_FILE=/var/lib/pi-agent-console/.pi-admin-token piapi ...`): paste [docs/AGENT-GUIDE.md](../docs/AGENT-GUIDE.md) into its instructions file (`CLAUDE.md`, `AGENTS.md`, `GEMINI.md`, ...). Any agent that speaks MCP can use `console/pi-mcp.js` (stdio; env `PI_TOKEN_FILE`, and `PI_MODE=full` for the write tools).
