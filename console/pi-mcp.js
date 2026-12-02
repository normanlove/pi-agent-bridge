#!/usr/bin/env node
/* pi-mcp - MCP tool server (stdio) that lets an AI agent look at, and with PI_MODE=full change, the Pi through pi-api. No dependencies.
 * Speaks MCP over stdio (newline-delimited JSON-RPC). With a *read* token (file in PI_TOKEN_FILE) it can
 * never run commands or change anything. A read token can read ANY file as root, so this server refuses secrets itself:
 * blocked folders, blocked file names, blocked service logs. Keep these rules strict - they are the safety net.
 */
'use strict';
const fs = require('fs'), path = require('path');

const API = process.env.PI_API || 'http://127.0.0.1:8791/v1';
const TOKEN_FILE = process.env.PI_TOKEN_FILE || '/var/lib/pi-agent-console/.pi-read-token';
const MAX_CHARS = 16000;   // keeps tool results small: every result is re-read on each later step of a chat
// PI_MODE=full (set by the relay only when an admin token file is installed) turns on command, write, delete and
// service-control tools and lifts the secret filters below. Without it this stays strictly read-only.
const FULL = process.env.PI_MODE === 'full';

// ---------------------------------------------------------------- what may NOT be read
const BLOCK_PREFIXES = ['/root', '/etc/letsencrypt', '/etc/pi-api', '/var/lib/pi-api', '/etc/ssh', '/etc/ssl/private',
  '/var/lib/pi-agent-console', '/var/lib/samba/private', '/etc/wpa_supplicant', '/etc/NetworkManager/system-connections',
  '/etc/sudoers.d', '/dev', '/etc/shadow', '/etc/gshadow', '/etc/sudoers',
  '/etc/security', '/etc/ppp', '/etc/openvpn', '/etc/wireguard', '/var/lib/private', '/var/spool/cron', '/etc/crontab', '/etc/cron.d'];
const PROC_OK = new Set(['/proc/cpuinfo', '/proc/meminfo', '/proc/loadavg', '/proc/uptime', '/proc/version']);
const BAD_NAME = /(token|secret|passw|credential|private|shadow|\.pem$|\.key$|\.p12$|\.pfx$|\.kdbx$|id_rsa|id_ed25519|id_ecdsa|\.env$|auth\.json|\.htpasswd|\.netrc|git-credentials|\.pgpass|\.npmrc|history|xauthority|keyring|wallet|authorized_keys|known_hosts)/i;
const BAD_DIR = /^\.(ssh|gnupg|aws|kube|docker|password-store|mozilla|config)$/;
const BAD_SERVICES = new Set(['pi-api.service', 'ssh.service', 'sshd.service']);

function underPrefix(p, pre) { return p === pre || p.startsWith(pre + '/'); }
function blockedReason(p) {
  if (!p || typeof p !== 'string') return 'a path is needed';
  if (p.includes('\0')) return 'invalid path';
  if (!p.startsWith('/')) return 'use an absolute path starting with /';
  if (FULL) return null;   // full access: the secret filters below apply to read-only mode only
  if (p.split('/').includes('..')) return "paths may not contain '..'";
  const n = path.posix.normalize(p).replace(/\/+$/, '') || '/';
  const cands = [n];
  try { const r = fs.realpathSync(n); if (r && r !== n) cands.push(r); } catch (e) { /* unreadable or missing here: the server decides */ }
  for (const c of cands) {
    if (underPrefix(c, '/proc') && !PROC_OK.has(c) && c !== '/proc') return 'that part of /proc is not available';
    for (const pre of BLOCK_PREFIXES) if (underPrefix(c, pre)) return 'that location is private and blocked';
    const parts = c.split('/').filter(Boolean);
    for (const seg of parts) if (BAD_DIR.test(seg)) return 'that location is private and blocked';
    const base = parts[parts.length - 1] || '';
    if (BAD_NAME.test(base)) return 'files that look like secrets (tokens, keys, passwords, credentials) are blocked';
  }
  return null;
}
function entryHidden(dir, name) { return !!blockedReason((dir.replace(/\/+$/, '') || '') + '/' + name); }

// ---------------------------------------------------------------- pi-api calls (read token)
function token() { return fs.readFileSync(TOKEN_FILE, 'utf8').trim(); }
async function api(method, p, body, ms = 25000) {
  const r = await fetch(API + p, { method, signal: AbortSignal.timeout(ms),
    headers: Object.assign({ Authorization: 'Bearer ' + token() }, body ? { 'Content-Type': 'application/json' } : {}),
    body: body ? JSON.stringify(body) : undefined });
  let j = null; try { j = await r.json(); } catch (e) { }
  if (!r.ok) throw new Error((j && j.error) || ('pi-api said ' + r.status));
  return j;
}
const cut = s => { s = String(s); return s.length > MAX_CHARS ? s.slice(0, MAX_CHARS) + '\n…[cut: ' + (s.length - MAX_CHARS) + ' more characters - ask for a narrower result or a line range]' : s; };
// command output: keep the start and the end (errors are usually at the end)
const cutMid = s => { s = String(s); if (s.length <= MAX_CHARS) return s; const h = Math.floor(MAX_CHARS * 0.6), t = MAX_CHARS - h; return s.slice(0, h) + '\n…[' + (s.length - MAX_CHARS) + ' characters omitted - narrow the command]…\n' + s.slice(-t); };

// ---------------------------------------------------------------- tools
const TOOLS = {
  pi_info: {
    description: 'System summary of the Raspberry Pi: hostname, OS, uptime, disk, memory, CPU temperature and the state of the custom services. Call this first.',
    schema: { type: 'object', properties: {}, additionalProperties: false },
    run: async () => cut(JSON.stringify(await api('GET', '/info'), null, 2)),
  },
  pi_read_file: {
    description: 'Read a text file on the Pi (read-only). Secrets (tokens, keys, passwords, credentials, /root, SSH, certificates) are blocked.',
    schema: { type: 'object', properties: { path: { type: 'string', description: 'Absolute path, e.g. /etc/apache2/conf-available/ask.conf' }, from_line: { type: 'integer', description: 'optional first line (1-based) - read only a range of a big file' }, to_line: { type: 'integer', description: 'optional last line (default from_line+199)' } }, required: ['path'], additionalProperties: false },
    run: async a => {
      const why = blockedReason(a.path); if (why) throw new Error('Refused: ' + why + '.');
      const j = await api('GET', '/files?path=' + encodeURIComponent(a.path));
      if (j.entries) throw new Error('That is a folder - use pi_list_folder.');
      if (j.encoding && j.encoding !== 'utf-8') return 'Binary file (' + (j.size || '?') + ' bytes) - not shown.';
      let txt = String(j.content == null ? '' : j.content);
      if (a.from_line) { const L = txt.split('\n'), f = Math.max(1, parseInt(a.from_line, 10) || 1), t = parseInt(a.to_line, 10) || f + 199; txt = L.slice(f - 1, t).join('\n') + (t < L.length ? '\n…[lines ' + f + '-' + t + ' of ' + L.length + ']' : ''); }
      return cut(txt) + (j.truncated ? '\n…[file was truncated by the API]' : '');
    },
  },
  pi_list_folder: {
    description: 'List the files in a folder on the Pi (read-only). Private entries are hidden.',
    schema: { type: 'object', properties: { path: { type: 'string', description: 'Absolute folder path, e.g. /var/www/html' } }, required: ['path'], additionalProperties: false },
    run: async a => {
      const why = blockedReason(a.path); if (why) throw new Error('Refused: ' + why + '.');
      const j = await api('GET', '/files?path=' + encodeURIComponent(a.path));
      if (!j.entries) throw new Error('That is a file - use pi_read_file.');
      const shown = j.entries.filter(e => !entryHidden(a.path, e.name));
      const lines = shown.map(e => (e.type === 'dir' || e.type === 'directory' ? 'd ' : '- ') + (e.mode || '') + ' ' + String(e.size == null ? '' : e.size).padStart(9) + ' ' + e.name);
      return cut(lines.join('\n') + (shown.length < j.entries.length ? '\n(' + (j.entries.length - shown.length) + ' private entries hidden)' : ''));
    },
  },
  pi_service: {
    description: FULL ? 'Check or control a systemd service on the Pi: status, logs, start, stop, restart, reload, enable or disable.' : 'Check a systemd service on the Pi (read-only): its status, or its recent log lines.',
    schema: { type: 'object', properties: { name: { type: 'string', description: 'e.g. nginx.service' }, action: { type: 'string', enum: FULL ? ['status', 'logs', 'start', 'stop', 'restart', 'reload', 'enable', 'disable'] : ['status', 'logs'] }, lines: { type: 'integer', description: 'log lines, 1-200 (default 50)' } }, required: ['name', 'action'], additionalProperties: false },
    run: async a => {
      if (!/^[A-Za-z0-9@._-]{1,80}\.service$/.test(String(a.name || ''))) throw new Error('Refused: give a service name ending in .service.');
      if (!FULL && BAD_SERVICES.has(a.name)) throw new Error('Refused: that service is private.');
      const ACTIONS = FULL ? ['status', 'logs', 'start', 'stop', 'restart', 'reload', 'enable', 'disable'] : ['status', 'logs'];
      if (!ACTIONS.includes(a.action)) throw new Error('Refused: only ' + ACTIONS.join(', ') + ' are allowed.');
      const lines = Math.max(1, Math.min(200, parseInt(a.lines, 10) || 50));
      const j = await api('POST', '/services', { name: a.name, action: a.action, lines });
      return cut(typeof j === 'string' ? j : (j.output || j.stdout || j.logs || j.status || JSON.stringify(j, null, 2)));
    },
  },
};

if (FULL) Object.assign(TOOLS, {
  pi_exec: {
    write: true,
    description: 'Run a shell command or a multi-line bash script on the Pi as root and get its exit code, stdout and stderr (long output keeps its start and end). Put several steps in ONE call (separate lines or &&) instead of many small calls. Timeout in seconds (default 120, max 900).',
    schema: { type: 'object', properties: { command: { type: 'string' }, timeout: { type: 'integer', description: 'seconds, 1-900 (default 120)' }, cwd: { type: 'string', description: 'working folder (default /root)' } }, required: ['command'], additionalProperties: false },
    run: async a => {
      const t = Math.max(1, Math.min(900, parseInt(a.timeout, 10) || 120));
      const body = { command: String(a.command || ''), timeout: t };
      if (a.cwd) body.cwd = String(a.cwd);
      if (!body.command.trim()) throw new Error('A command is needed.');
      const j = await api('POST', '/exec', body, (t + 20) * 1000);
      const so = String(j.stdout || '').split('country before use.\n').pop().replace(/^\n+/, '');   // drop the Pi's Wi-Fi login banner
      return cutMid((j.exit_code ? 'exit code: ' + j.exit_code + '\n' : '') + so + (j.stderr ? '\n--- stderr ---\n' + j.stderr : '') + (j.timed_out ? '\n[timed out]' : '') || '(no output, exit code 0)');
    },
  },
  pi_write_file: {
    write: true,
    description: 'Create or overwrite a text file on the Pi (parent folders are created). pi-api keeps the previous version, so an overwrite can be undone.',
    schema: { type: 'object', properties: { path: { type: 'string', description: 'Absolute path' }, content: { type: 'string' } }, required: ['path', 'content'], additionalProperties: false },
    run: async a => {
      const why = blockedReason(a.path); if (why) throw new Error('Refused: ' + why + '.');
      const j = await api('PUT', '/files', { path: a.path, content: String(a.content), mkdirs: true });
      return 'saved ' + j.path + ' (' + j.bytes + ' bytes)' + (j.previous_version ? '; previous version kept at ' + j.previous_version : ' - new file');
    },
  },
  pi_edit_file: {
    write: true,
    description: 'Change part of a text file in place: replaces the exact text old with new. Fails (and changes nothing) if old is missing or occurs more than once, unless replace_all is true. Use this instead of reading a whole file and rewriting it. pi-api keeps the previous version.',
    schema: { type: 'object', properties: { path: { type: 'string', description: 'Absolute path' }, old: { type: 'string', description: 'exact existing text (with enough context to be unique)' }, new: { type: 'string', description: 'replacement text' }, replace_all: { type: 'boolean' } }, required: ['path', 'old', 'new'], additionalProperties: false },
    run: async a => {
      const why = blockedReason(a.path); if (why) throw new Error('Refused: ' + why + '.');
      const j = await api('GET', '/files?path=' + encodeURIComponent(a.path));
      if (j.entries) throw new Error('That is a folder.');
      if (j.encoding && j.encoding !== 'utf-8') throw new Error('Binary file - cannot edit.');
      if (j.truncated) throw new Error('File is too large to edit safely this way.');
      const txt = String(j.content == null ? '' : j.content), old = String(a.old), n = txt.split(old).length - 1;
      if (!old) throw new Error('old must not be empty.');
      if (n === 0) throw new Error('old text not found - nothing changed.');
      if (n > 1 && !a.replace_all) throw new Error('old text occurs ' + n + ' times - add more context or set replace_all; nothing changed.');
      const out = txt.split(old).join(String(a.new));
      const r = await api('PUT', '/files', { path: a.path, content: out });
      return 'edited ' + r.path + ' (' + n + ' replacement' + (n > 1 ? 's' : '') + ', ' + r.bytes + ' bytes); previous version kept at ' + r.previous_version;
    },
  },
  pi_delete_file: {
    write: true,
    description: 'Delete a file or folder on the Pi. It is moved to the trash, and the reply says how to undo it.',
    schema: { type: 'object', properties: { path: { type: 'string', description: 'Absolute path' } }, required: ['path'], additionalProperties: false },
    run: async a => {
      const why = blockedReason(a.path); if (why) throw new Error('Refused: ' + why + '.');
      return cut(JSON.stringify(await api('DELETE', '/files?path=' + encodeURIComponent(a.path)), null, 2));
    },
  },
});

// ---------------------------------------------------------------- MCP over stdio
function reply(id, result) { process.stdout.write(JSON.stringify({ jsonrpc: '2.0', id, result }) + '\n'); }
function fail(id, code, message) { process.stdout.write(JSON.stringify({ jsonrpc: '2.0', id, error: { code, message } }) + '\n'); }
async function handle(m) {
  const { id, method, params } = m;
  if (method === 'initialize') return reply(id, { protocolVersion: (params && params.protocolVersion) || '2024-11-05', capabilities: { tools: {} }, serverInfo: { name: FULL ? 'pi-full' : 'pi-readonly', version: '1.2.0' } });
  if (method === 'ping') return reply(id, {});
  if (method === 'tools/list') return reply(id, { tools: Object.entries(TOOLS).map(([name, t]) => ({ name, description: t.description, inputSchema: t.schema, annotations: t.write ? { readOnlyHint: false, destructiveHint: true, openWorldHint: false } : { readOnlyHint: true, destructiveHint: false, openWorldHint: false } })) });
  if (method === 'tools/call') {
    const t = TOOLS[params && params.name];
    if (!t) return reply(id, { content: [{ type: 'text', text: 'Unknown tool.' }], isError: true });
    try { return reply(id, { content: [{ type: 'text', text: await t.run((params && params.arguments) || {}) }] }); }
    catch (e) { return reply(id, { content: [{ type: 'text', text: String(e && e.message || e) }], isError: true }); }
  }
  if (id !== undefined && id !== null) return fail(id, -32601, 'Method not found');
}
if (require.main === module) {
  let buf = '';
  process.stdin.on('data', ch => {
    buf += ch; let i;
    while ((i = buf.indexOf('\n')) >= 0) {
      const line = buf.slice(0, i).trim(); buf = buf.slice(i + 1); if (!line) continue;
      let m; try { m = JSON.parse(line); } catch (e) { continue; }
      handle(m).catch(e => { if (m.id != null) fail(m.id, -32603, String(e && e.message || e)); });
    }
  });
  process.stdin.on('end', () => process.exit(0));
} else {
  module.exports = { blockedReason, entryHidden, TOOLS };
}
