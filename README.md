# pi-agent-bridge

Give AI agents safe-ish hands on a Raspberry Pi, and a web page to talk to them from your phone.

* **pi-api** - a tiny, dependency-free HTTP API (Python standard library only) that lets an authorised client run commands, read and write files, and control services on the Pi. Token auth with *read* and *admin* scopes, an audit log, automatic version history for every overwritten file, and a trash instead of real deletes.
* **`piapi`** - a one-word command that AI agents use as their "hands": `piapi sh`, `piapi edit`, `piapi write`, `piapi get`. Built so an agent can do a whole task in a handful of tool calls (important for usage limits).
* **pi-mcp.js** - the same abilities as an MCP tool server, for agents that prefer tools to a shell (used for Codex).
* **pi-agent-console** - a small password-protected web chat (with built-in HTTPS setup) (no dependencies, Node 18+) that talks to Claude Code, OpenAI Codex, Gemini CLI, GitHub Copilot CLI, OpenCode, Goose and Qwen Code running on the Pi, with a Pi-access switch: *Off / Read-only / Full*.
* **Install guides** for every agent above (plus Aider and Ollama) in [`agents/INSTALL-AGENTS.md`](agents/INSTALL-AGENTS.md), and a one-line installer for each.

> **Read [SECURITY.md](SECURITY.md) before installing.** pi-api runs commands as **root**. Anyone with an admin token, or who can log in to the console with Pi access on, owns the machine. Keep both on `127.0.0.1` and publish them only behind HTTPS or a private network (Tailscale, WireGuard).

## Install (one line)

On a 64-bit Raspberry Pi OS / Debian (Pi 4 or 5 recommended; 4 GB+ RAM if you want Claude Code on it), paste this into a terminal:

```bash
curl -fsSL https://raw.githubusercontent.com/normanlove/pi-agent-bridge/main/get.sh | sudo bash
```

It installs the prerequisites (and a private Node.js if yours is too old), pi-api, the web console, and the AI agents you pick from a short menu, then **sets up HTTPS for the console** and offers to sign each agent in (it prints a link to open on your phone or laptop). All its questions come first, so you can walk away afterwards. **HTTPS is very strongly recommended and you should not skip it:** without it your password and everything you tell the agent cross the network in clear text. The choices are Tailscale (recommended: a trusted certificate, private to your devices, no router changes), your own domain with Let's Encrypt, or a self-signed certificate for your home network; skipping needs you to type `SKIP`. With no terminal it uses defaults: Claude Code + Codex, a self-signed HTTPS certificate and a generated password, printed once at the end. Options go after `bash -s --`, for example:

```bash
curl -fsSL https://raw.githubusercontent.com/normanlove/pi-agent-bridge/main/get.sh | sudo bash -s -- --agents claude,codex,opencode --lan
```

`--agents` takes any of `claude codex gemini copilot opencode goose qwen aider ollama` (or `all` / `none`); `--https tailscale|domain|selfsigned|skip` chooses the HTTPS mode without asking (`--domain NAME --email ADDR` for a domain); `--lan` is only for people who skip HTTPS: it makes the console reachable from your home network over *plain HTTP*; `--no-console` installs pi-api alone; `--help` lists the rest. Prefer to read before running? Download `get.sh`, read it, then `sudo bash get.sh`. Manual install: clone the repo and run `sudo ./install.sh --console`, then `sudo ./agents/install-agent.sh claude`.

Then open the console address it prints, sign in with your console password, pick an agent, set **Pi access**, and ask it to do something ("what is using the disk?").

What the installer does: copies pi-api to `/opt/pi-api`, creates `/etc/pi-api` (tokens, hashed) and `/var/lib/pi-api` (audit log, file history, trash), installs `pi-api` and `piapi` to `/usr/local/bin`, creates an admin token saved to `/root/.pi-api-admin-token`, and starts `pi-api.service` on `127.0.0.1:8791`. With `--console` it also creates an unprivileged `piagent` user, a read and an admin token for it, and `pi-agent-console.service` on `127.0.0.1:8822`.

## Using pi-api directly

```bash
pi-api token create laptop            # admin token, shown once      (add --read for a look-only token)
pi-api token list | pi-api token revoke laptop
T=$(sudo cat /root/.pi-api-admin-token)
curl -s -H "Authorization: Bearer $T" http://127.0.0.1:8791/v1/info
curl -s -H "Authorization: Bearer $T" -X POST http://127.0.0.1:8791/v1/exec -d '{"command":"df -h /"}'
sudo PIAPI_TOKEN_FILE=/root/.pi-api-admin-token piapi sh <<'EOF'
uptime
systemctl --failed --no-pager
EOF
```

Endpoints (`GET /v1/help` lists them): `GET /v1/health` (no auth), `/v1/info`, `POST /v1/exec`, `GET|PUT|DELETE /v1/files`, `POST /v1/services`, `GET /v1/audit`, `/v1/tokens`. Full agent-facing guide: [docs/AGENT-GUIDE.md](docs/AGENT-GUIDE.md).

## Layout

```
install.sh / uninstall.sh      installer (supports --prefix DIR for a test install and --no-systemd)
pi-api/pi_api.py               the API server
bin/piapi                      the agent command
console/                       web console: server.js, public/index.html, pi-mcp.js, set-password.js
agents/                        INSTALL-AGENTS.md and install-agent.sh
https/setup-https.sh           HTTPS for the console: tailscale | domain | selfsigned (installed as the command `pi-agent-https`)
docs/                          AGENT-GUIDE.md, HTTPS.md, REVERSE-PROXY.md
tests/selftest.sh              end-to-end test of pi-api + piapi + console on a throwaway port
```

## Status - what has and has not been tested

Tested by the authors on a Raspberry Pi 5 (Debian 13, Python 3.13, system Node 20 without npm): pi-api (all endpoints, token scopes), `piapi` (every subcommand), the MCP tool server, the console login, chat, stop and conversation storage with **Claude Code** (Full access) and **OpenAI Codex** (Read-only), a sandboxed `install.sh --prefix` run and the `get.sh` options (`tests/selftest.sh`), and the **agent installers for Claude Code, Codex, Gemini CLI, Copilot CLI, OpenCode, Goose, Qwen Code and Aider** (each installed for a fresh user, including the automatic download of a private Node.js 22 where the system one is too old, and `--version` run).
**HTTPS:** the *selfsigned* mode is covered by `tests/selftest.sh` (certificate, permissions, HTTPS served, plain HTTP refused, Secure cookie, refuses to start without its certificate). The *tailscale* and *domain* modes need a Tailscale account / a real domain and have **not** been run by the authors.
**Not tested:** the console adapters for Gemini, Copilot, OpenCode, Goose and Qwen (they use each project's documented non-interactive flags and are labelled *experimental* in the UI), signing any agent in, the Ollama installer, a complete `get.sh` run (non-sandbox) on a clean SD card, and 32-bit OS. Agent CLIs change quickly: if a flag has moved, the adapter lives in one object in `console/server.js`.

## Uninstall

`sudo ./uninstall.sh` removes the services, `/opt` files and the commands; it keeps `/etc/pi-api`, `/var/lib/pi-api` and `/var/lib/pi-agent-console` unless you add `--purge`.

## Licence

MIT - see [LICENSE](LICENSE). Each AI agent is a separate product with its own licence and terms; you need your own account or API key for it. Provided as is, with no warranty: you are giving software remote control of your computer.
