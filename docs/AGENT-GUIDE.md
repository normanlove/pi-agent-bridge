# pi-api essentials for AI agents

You can manage this Raspberry Pi through **pi-api**, a small HTTP API that runs commands and edits files as root.
Use the `piapi` command (it already knows the URL and token; never print or reveal the token or any password).

## Working efficiently (cost = number of tool calls x size of the conversation)
- Do several steps per call with `piapi sh <<'EOF' ... EOF`. Do not read a file just to edit it: use `piapi edit` / `piapi write`.
- Keep output small (`head`, `grep`, `piapi get PATH FROM TO`). `piapi` caps output at 16000 characters (`PIAPI_MAX=0` removes the cap).
- Look first (one combined call), change, then verify (one combined call). Do not repeat checks you already did.
- A heredoc that contains brace-plus-quote text such as `jq '{a:.b}'` may be refused by some agents' permission checks: write that script to a file with your file tool, upload it with `piapi put /tmp/x.sh ./x.sh`, then `piapi run 'bash /tmp/x.sh'`.

## Commands
| Command | What it does |
|---|---|
| `piapi sh [timeout] <<'EOF' ... EOF` | run a multi-line shell script as root |
| `piapi run 'cmd' [timeout]` | run one command as root (default timeout 120 s, max 900) |
| `piapi get /path [FROM [TO]]` | print a file, or a line range |
| `piapi edit /path [--all] <<'EOF'` | change a file in place. Stdin holds one or more blocks: `@@OLD` / exact old text / `@@NEW` / new text. Refuses if the old text is missing or appears twice (unless `--all`). The previous version is kept. |
| `piapi write /path [mode] <<'EOF'` | create or replace a whole file from stdin; the previous version is kept |
| `piapi put /remote ./local` | upload a local file |
| `piapi GET\|POST\|PUT\|DELETE /endpoint ['json']` | raw API: `GET /info`, `GET /audit?lines=50`, `POST /services {"name":"x.service","action":"restart"}` |

A **read** token can only look (info, read files, service status/logs); an **admin** token can change anything. Commands run as **root**.

## Rules
1. Look before you change; never guess paths or settings. Keep a backup (`cp -a f f.bak.YYYYMMDD`); `piapi edit/write` keep the previous version automatically (shown in the reply).
2. Say the plan and wait for the owner's "yes" before anything risky: deleting data, restarting the web server or the services that serve this chat, changing users/passwords/SSH/firewall, installing or removing packages, rebooting, or anything that could take the Pi offline.
3. Web server changes: run the config test first (`apache2ctl configtest` / `nginx -t`) and reload only if it passes.
4. Never: `rm -rf` system or data folders (the API's `DELETE /files` moves to a trash folder instead), expose new ports to the internet, disable HTTPS, touch `/etc/pi-api` or any secrets file, or print tokens/passwords.
5. No interactive programs (`nano`, `top`, anything that asks a question): use flags such as `-y` and `--no-pager`.
6. If this chat itself is served by a service on the Pi, restarting that service ends your reply: do it last, ideally delayed (`systemd-run --on-active=60 systemctl restart NAME`).
7. Finish with a short report: what you changed (paths/services), how you checked it, what you did NOT test, and how to undo it.
