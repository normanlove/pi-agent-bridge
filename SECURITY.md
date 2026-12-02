# Security

pi-api is **remote root access by design**. Treat it like an SSH key with no passphrase.

## Model
- `pi-api` listens on `127.0.0.1` only (config in `/etc/pi-api/config.json`). Do not change `host` to `0.0.0.0` unless you also set `allow_ips` and put TLS in front.
- Every request needs `Authorization: Bearer <token>`. Tokens are stored only as SHA-256 hashes in `/etc/pi-api/tokens.json` (mode 600). Ten wrong tokens from one address in 15 minutes locks that address out for 15 minutes.
- **read** tokens can look (info, read any file as root, service status and logs). Note a read token can read *any* file as root, including secrets: do not hand read tokens to untrusted software (the MCP tool server in `console/pi-mcp.js` adds a secret-file filter for its read-only mode, but pi-api itself does not).
- **admin** tokens can do anything. Every request is logged in `/var/lib/pi-api/audit.log`; every overwritten file is copied to `/var/lib/pi-api/history`; deletes go to `/var/lib/pi-api/trash`.

## The web console
- One password (scrypt-hashed in `/etc/pi-agent-console/config.json`), signed HttpOnly `SameSite=Strict` cookie, login throttling, and a required `X-Requested-With` header on state-changing requests.
- It runs as an unprivileged user (`piagent`). The *Pi access* switch decides which token the agent gets: **Off** (no token), **Read-only** (read token) or **Full** (admin token). Anyone who can sign in can use Full, so choose a long passphrase and publish the console only over HTTPS or a VPN.
- AI agents can be tricked (prompt injection from web pages or files they read). With Full access a hijacked agent can damage the Pi. Prefer Read-only for anything that browses the web, keep backups, and read the agent's plan before you say "yes" to risky steps.
- Agent API keys live in `/etc/pi-agent-console/env` (create it yourself, mode 640 root:piagent) or in the agent's own login files in `/var/lib/pi-agent-console`.

## Hardening checklist
1. **Use HTTPS** (the installer asks; see `docs/HTTPS.md`). Skipping it sends your password and every message in clear text. Keep `127.0.0.1` bindings otherwise; alternatives are Caddy/nginx/Apache with TLS, a tunnel, or Tailscale (`docs/REVERSE-PROXY.md`).
2. Add a second layer in front of the console (HTTP basic auth, Tailscale ACLs, or Cloudflare Access).
3. Use separate tokens per client (`pi-api token create NAME`), revoke what you do not use, and review `pi-api log 100`.
4. Back up the Pi. `history/` and `trash/` help with single mistakes, not with a wiped disk.
5. Do not run the console as root, and do not give the `piagent` user sudo.

## Reporting problems
Open a GitHub issue; for something sensitive, use GitHub's private vulnerability reporting on the repository.
