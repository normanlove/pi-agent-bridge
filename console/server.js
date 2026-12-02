#!/usr/bin/env node
/* pi-agent-console - a small password-protected web chat that relays messages to AI agent CLIs
 * (Claude Code, Codex, Gemini CLI, ...) running on this Raspberry Pi, and gives them pi-api access.
 * No dependencies; Node 18+. Config: /etc/pi-agent-console/config.json (override with PAC_CONFIG).
 * SECURITY: with Pi access on, whoever can log in here can make the agent change anything on the Pi. Keep it
 * behind HTTPS or a private network (see docs/REVERSE-PROXY.md) and use a long password. */
'use strict';
const http = require('http'), https = require('https'), fs = require('fs'), path = require('path'), crypto = require('crypto');
const { spawn } = require('child_process');

const CONFIG_FILE = process.env.PAC_CONFIG || '/etc/pi-agent-console/config.json';
const readJSON = (f, d) => { try { return JSON.parse(fs.readFileSync(f, 'utf8')); } catch (e) { return d; } };
const cfg = Object.assign({ host: '127.0.0.1', port: 8822, dataDir: '/var/lib/pi-agent-console', piapi: '/usr/local/bin/piapi',
  tokenFull: '', tokenRead: '', sessionHours: 12, mcp: path.join(__dirname, 'pi-mcp.js'), passwordHash: '', secret: '', enabledAgents: null, apiUrl: 'http://127.0.0.1:8791/v1', tlsCert: '', tlsKey: '', secureCookie: false, hsts: false }, readJSON(CONFIG_FILE, {}));
cfg.tokenFull = cfg.tokenFull || path.join(cfg.dataDir, '.pi-admin-token');
cfg.tokenRead = cfg.tokenRead || path.join(cfg.dataDir, '.pi-read-token');
const SECRET = cfg.secret || crypto.randomBytes(32).toString('hex');
const CONVS = path.join(cfg.dataDir, 'convs'), WORK = path.join(cfg.dataDir, 'work');
fs.mkdirSync(CONVS, { recursive: true }); fs.mkdirSync(WORK, { recursive: true });
const writeJSON = (f, v) => { fs.writeFileSync(f + '.tmp', JSON.stringify(v)); fs.renameSync(f + '.tmp', f); };

// ------------------------------------------------------------------ prompts
let GUIDE = ''; try { GUIDE = fs.readFileSync(path.join(__dirname, 'agent-guide.md'), 'utf8'); } catch (e) { }
const SYS_CHAT = 'You are used through a private web chat on the owner\'s Raspberry Pi. You have no tools here: just answer. Use Markdown and British English.';
const sysPi = mode => 'You are used through a private web chat on the owner\'s Raspberry Pi and you can manage that Pi through pi-api, '
  + (mode === 'read' ? 'with a READ-ONLY token (you can look but not change anything). ' : 'with an ADMIN token (commands run as root). ')
  + 'Use the `piapi` command in your shell (it holds the token - never print or reveal tokens or passwords):\n'
  + '  piapi sh [timeout] <<\'EOF\' ... EOF   run a multi-line shell script as root (several steps per call)\n'
  + '  piapi run \'cmd\' [timeout]            one command as root\n'
  + '  piapi get /path [FROM [TO]]           print a file or a line range\n'
  + '  piapi edit /path [--all] <<\'EOF\'      in-place change: blocks "@@OLD" / exact old text / "@@NEW" / new text (old version kept)\n'
  + '  piapi write /path [mode] <<\'EOF\'      create or replace a whole file from stdin (old version kept)\n'
  + 'For risky actions state the plan and wait for the owner to say yes. End with a short report: what changed, how you checked it, how to undo it.\n\n' + GUIDE;

// ------------------------------------------------------------------ auth
function verifyPassword(pw) {
  const m = /^scrypt:([0-9a-f]+):([0-9a-f]+)$/.exec(cfg.passwordHash || ''); if (!m) return false;
  const h = crypto.scryptSync(String(pw), Buffer.from(m[1], 'hex'), 32);
  const want = Buffer.from(m[2], 'hex'); return h.length === want.length && crypto.timingSafeEqual(h, want);
}
const sign = s => crypto.createHmac('sha256', SECRET).update(s).digest('hex');
function newSession() { const exp = Date.now() + cfg.sessionHours * 3600e3; return exp + '.' + sign('s' + exp); }
function sessionOk(req) {
  const m = /(?:^|;\s*)pac_sess=([^;]+)/.exec(req.headers.cookie || ''); if (!m) return false;
  const [exp, sig] = m[1].split('.'); if (!exp || !sig || +exp < Date.now()) return false;
  const want = sign('s' + exp); return sig.length === want.length && crypto.timingSafeEqual(Buffer.from(sig), Buffer.from(want));
}
const FAILS = new Map();   // ip -> [times]
function ipOf(req) { return req.socket.remoteAddress || '?'; }   // behind a proxy this is the proxy: limit is then global, which is fine for one owner
function tooMany(ip) { const a = (FAILS.get(ip) || []).filter(t => Date.now() - t < 600e3); FAILS.set(ip, a); return a.length >= 8; }

// ------------------------------------------------------------------ conversations
const convFile = id => path.join(CONVS, id.replace(/[^a-z0-9]/g, '') + '.json');
const loadConv = id => (/^[a-z0-9]{12}$/.test(id || '') ? readJSON(convFile(id), null) : null);
const saveConv = c => { c.updated = Date.now(); writeJSON(convFile(c.id), c); };
const listConvs = () => fs.readdirSync(CONVS).filter(f => f.endsWith('.json')).map(f => readJSON(path.join(CONVS, f), null)).filter(Boolean)
  .map(c => ({ id: c.id, title: c.title, updated: c.updated, agent: c.agent })).sort((a, b) => b.updated - a.updated);
function historyPrompt(conv, text) {
  const before = conv.messages.slice(0, -1).map(m => (m.role === 'user' ? 'User: ' : 'Assistant: ') + m.text);
  let h = before.join('\n\n'); if (h.length > 60000) h = '...' + h.slice(-60000);
  return (h ? '=== Conversation so far ===\n' + h + '\n\n=== New message from the user ===\n' : '') + text;
}

// ------------------------------------------------------------------ agents
const HOME = process.env.HOME || cfg.dataDir;
const SEARCH = ['/opt/pab-node/bin', path.dirname(cfg.piapi), path.join(HOME, '.local/bin'), path.join(HOME, '.npm-global/bin'), '/usr/local/bin', '/usr/bin', '/bin'];
const PATH_ENV = SEARCH.concat((process.env.PATH || '').split(':')).filter(Boolean).join(':');
function which(bin) { for (const d of PATH_ENV.split(':')) { try { fs.accessSync(path.join(d, bin), fs.constants.X_OK); return path.join(d, bin); } catch (e) { } } return null; }
const tokenFor = mode => (mode === 'read' ? cfg.tokenRead : cfg.tokenFull);
const envFor = mode => Object.assign({}, process.env, { PATH: PATH_ENV, PIAPI_TOKEN_FILE: tokenFor(mode), PIAPI_URL: cfg.apiUrl, DISABLE_TELEMETRY: '1' });

// Each agent: label, bin, models, how: 'tools' (shell + piapi) or 'mcp' (pi-mcp.js) or 'chat'; run(ctx) -> spawns, returns child
const AGENTS = {
  claude: { label: 'Claude Code', bin: 'claude', models: ['sonnet', 'opus', 'haiku'], tested: true,
    args: (c) => {
      const a = ['-p', '--output-format', 'stream-json', '--verbose', '--include-partial-messages', '--model', c.model || 'sonnet',
        '--strict-mcp-config', '--disable-slash-commands', '--exclude-dynamic-system-prompt-sections', '--append-system-prompt', c.pi ? sysPi(c.pi) : SYS_CHAT];
      if (c.pi) a.push('--tools', 'Bash,Read,Write,Edit', '--allowedTools', 'Bash(piapi:*) Read Write Edit'); else a.push('--tools', '');
      if (c.conv.sessions && c.conv.sessions.claude) a.push('--resume', c.conv.sessions.claude);
      return a;
    }, stdin: c => c.text, parse: 'claude' },
  codex: { label: 'OpenAI Codex', bin: 'codex', models: [''], tested: true,
    args: (c) => {
      const a = ['exec', '--disable', 'shell_tool', '--disable', 'unified_exec', '--disable', 'apps', '--disable', 'plugins', '--json', '--ephemeral', '--skip-git-repo-check', '--sandbox', 'read-only', '-C', WORK];
      if (c.model) a.push('-m', c.model);
      if (c.pi) a.push('-c', 'mcp_servers.pi.command=' + JSON.stringify(process.execPath), '-c', 'mcp_servers.pi.args=' + JSON.stringify([cfg.mcp]),
        '-c', 'mcp_servers.pi.env={PI_API=' + JSON.stringify(cfg.apiUrl) + ',PI_TOKEN_FILE=' + JSON.stringify(tokenFor(c.pi)) + (c.pi === 'full' ? ',PI_MODE="full"' : '') + '}', '-c', 'mcp_servers.pi.tool_timeout_sec=930',
        '-c', 'approval_policy="never"', '-c', 'mcp_servers.pi.default_tools_approval_mode="approve"');
      a.push('-'); return a;
    }, stdin: c => (c.pi ? sysPiMcp(c.pi) : SYS_CHAT) + '\n\n' + historyPrompt(c.conv, c.text), parse: 'codex' },
  // Experimental presets: the flags follow each project's documented non-interactive mode but have NOT been run here. They rely on the agent's own shell tool to call `piapi`.
  gemini: { label: 'Gemini CLI (experimental)', bin: 'gemini', models: [''], args: c => ['-p', preamble(c) + historyPrompt(c.conv, c.text)].concat(c.pi ? ['--yolo'] : [], c.model ? ['-m', c.model] : []), parse: 'text' },
  copilot: { label: 'GitHub Copilot CLI (experimental)', bin: 'copilot', models: [''], args: c => ['-p', preamble(c) + historyPrompt(c.conv, c.text)].concat(c.pi ? ['--allow-tool=shell(piapi:*)'] : []), parse: 'text' },
  opencode: { label: 'OpenCode (experimental)', bin: 'opencode', models: [''], args: c => ['run', preamble(c) + historyPrompt(c.conv, c.text)].concat(c.model ? ['--model', c.model] : []), parse: 'text' },
  goose: { label: 'Goose (experimental)', bin: 'goose', models: [''], args: c => ['run', '-t', preamble(c) + historyPrompt(c.conv, c.text)], parse: 'text' },
  qwen: { label: 'Qwen Code (experimental)', bin: 'qwen', models: [''], args: c => ['-p', preamble(c) + historyPrompt(c.conv, c.text)].concat(c.pi ? ['--yolo'] : []), parse: 'text' },
};
const preamble = c => (c.pi ? sysPi(c.pi) : SYS_CHAT) + '\n\n';
const sysPiMcp = mode => 'You are used through a private web chat on the owner\'s Raspberry Pi. You manage the Pi through the pi_* tools ('
  + (mode === 'read' ? 'READ-ONLY: pi_info, pi_read_file, pi_list_folder, pi_service status/logs' : 'FULL, as root: pi_exec, pi_edit_file, pi_write_file, pi_read_file, pi_list_folder, pi_service, pi_delete_file') + '). '
  + 'Be efficient: batch several steps into one pi_exec script, change files with pi_edit_file, read line ranges. For risky actions state the plan and wait for the owner to say yes. '
  + 'End with a short report: what changed, how you checked it, how to undo it. Never print secrets.\n\n' + GUIDE;
const enabled = id => !cfg.enabledAgents || cfg.enabledAgents.includes(id);

// ------------------------------------------------------------------ jobs
const JOBS = new Map();
function startJob(conv, text, agentId, model, pi) {
  const A = AGENTS[agentId], bin = which(A.bin);
  const id = crypto.randomBytes(8).toString('hex');
  const job = { id, conv: conv.id, text: '', status: 'Thinking…', done: false, error: null, proc: null };
  JOBS.set(id, job); conv.busy = id; conv.agent = agentId;
  conv.messages.push({ role: 'user', text, t: Date.now() }); saveConv(conv);
  const c = { conv, text, model, pi };
  const finish = () => {
    conv.messages.push({ role: 'assistant', text: job.text || '', t: Date.now(), agent: agentId, error: job.error || undefined });
    delete conv.busy; saveConv(conv); job.done = true; job.proc = null; job.status = ''; setTimeout(() => JOBS.delete(id), 1800e3);
  };
  if (!bin) { job.error = A.label + ' is not installed on this Pi (see agents/INSTALL-AGENTS.md).'; finish(); return job; }
  let p; try { p = spawn(bin, A.args(c), { cwd: WORK, env: envFor(pi), stdio: ['pipe', 'pipe', 'pipe'] }); } catch (e) { job.error = String(e.message || e); finish(); return job; }
  job.proc = p; p.stdin.on('error', () => { });
  p.stdin.end(A.stdin ? A.stdin(c) : '');
  let buf = '', streamed = '', finalText = null, errText = '', lastErr = '';
  p.stdout.on('data', ch => {
    buf += ch;
    if (A.parse === 'text') { streamed += ch; job.text = streamed; job.status = 'Writing…'; buf = ''; return; }
    let i;
    while ((i = buf.indexOf('\n')) >= 0) {
      const line = buf.slice(0, i).trim(); buf = buf.slice(i + 1); if (!line) continue;
      let m; try { m = JSON.parse(line); } catch (e) { continue; }
      if (A.parse === 'claude') {
        if (m.session_id) (conv.sessions = conv.sessions || {}).claude = m.session_id;
        if (m.type === 'stream_event' && m.event) {
          const ev = m.event;
          if (ev.type === 'content_block_delta' && ev.delta && ev.delta.type === 'text_delta') { streamed += ev.delta.text; job.text = streamed; job.status = 'Writing…'; }
          else if (ev.type === 'content_block_start' && ev.content_block && /tool_use/.test(ev.content_block.type)) { job.status = '🛠 Working on the Pi…'; if (streamed && !/\n\n$/.test(streamed)) { streamed += '\n\n'; job.text = streamed; } }
        } else if (m.type === 'result') { if (m.is_error || m.subtype !== 'success') errText = String(m.result || m.subtype || 'Something went wrong'); else finalText = String(m.result || ''); }
      } else if (A.parse === 'codex') {
        if (m.type === 'item.started' && m.item && m.item.type === 'mcp_tool_call') job.status = '🛠 Working on the Pi…';
        if (m.type === 'item.completed' && m.item) {
          if (m.item.type === 'agent_message' && m.item.text) { job.text += (job.text ? '\n\n' : '') + String(m.item.text).trim(); job.status = 'Writing…'; }
          else if (m.item.type === 'error') lastErr = String(m.item.message || '');
        } else if (m.type === 'turn.failed' || m.type === 'error') lastErr = String((m.error && m.error.message) || m.message || 'The agent reported an error');
      }
    }
  });
  p.stderr.on('data', ch => { errText += ch; if (errText.length > 3000) errText = errText.slice(-3000); });
  p.on('error', e => { job.error = 'Could not start ' + A.label + ': ' + e.message; });
  p.on('close', code => {
    if (A.parse === 'claude') job.text = finalText != null ? (streamed.length > finalText.length * 1.15 && streamed.includes(finalText) ? streamed : finalText) : streamed;
    if (!job.text && !job.error) job.error = (lastErr || errText || ('The agent stopped (exit ' + code + ')')).trim().slice(0, 600) + (/log ?in|auth|sign/i.test(lastErr + errText) ? ' - it may need signing in: see agents/INSTALL-AGENTS.md' : '');
    finish();
  });
  return job;
}

// ------------------------------------------------------------------ http
const send = (res, code, obj, h) => { res.writeHead(code, Object.assign({ 'Content-Type': 'application/json', 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff' }, h || {})); res.end(JSON.stringify(obj)); };
const body = req => new Promise(r => { let b = ''; req.on('data', c => { b += c; if (b.length > 300000) req.destroy(); }); req.on('end', () => { try { r(JSON.parse(b || '{}')); } catch (e) { r({}); } }); });
let INDEX = ''; try { INDEX = fs.readFileSync(path.join(__dirname, 'public', 'index.html')); } catch (e) { }

const handler = async (req, res) => {
  try {
    const u = new URL(req.url, 'http://x'), p = u.pathname.replace(/\/+$/, '') || '/';
    if (req.method === 'GET' && p === '/') { res.writeHead(200, Object.assign({ 'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store', 'X-Frame-Options': 'DENY', 'Content-Security-Policy': "default-src 'self'; style-src 'unsafe-inline'; script-src 'unsafe-inline'" }, cfg.hsts && req.socket.encrypted ? { 'Strict-Transport-Security': 'max-age=31536000' } : {})); return res.end(INDEX); }
    if (!p.startsWith('/api/')) return send(res, 404, { error: 'not found' });
    if (req.method !== 'GET' && req.headers['x-requested-with'] !== 'pac') return send(res, 403, { error: 'bad request' });
    if (p === '/api/login' && req.method === 'POST') {
      const ip = ipOf(req); if (tooMany(ip)) return send(res, 429, { error: 'Too many wrong passwords - wait 10 minutes.' });
      const b = await body(req);
      if (!cfg.passwordHash) return send(res, 503, { error: 'No password set: run set-password.js (see README).' });
      if (!verifyPassword(b.password || '')) { FAILS.get(ip).push(Date.now()); return send(res, 401, { error: 'Wrong password.' }); }
      return send(res, 200, { ok: true }, { 'Set-Cookie': 'pac_sess=' + newSession() + '; Path=/; HttpOnly; SameSite=Strict; Max-Age=' + cfg.sessionHours * 3600 + (cfg.secureCookie || req.socket.encrypted || req.headers['x-forwarded-proto'] === 'https' ? '; Secure' : '') });
    }
    if (!sessionOk(req)) return send(res, 401, { error: 'login' });
    if (p === '/api/logout') return send(res, 200, { ok: true }, { 'Set-Cookie': 'pac_sess=; Path=/; Max-Age=0' });
    if (p === '/api/agents') return send(res, 200, { agents: Object.entries(AGENTS).filter(([id]) => enabled(id)).map(([id, a]) => ({ id, label: a.label, installed: !!which(a.bin), models: a.models, tested: !!a.tested })),
      pi: { full: fs.existsSync(cfg.tokenFull), read: fs.existsSync(cfg.tokenRead) } });
    if (p === '/api/convs') return send(res, 200, { convs: listConvs() });
    if (p === '/api/conv' && req.method === 'GET') { const c = loadConv(u.searchParams.get('id')); return c ? send(res, 200, c) : send(res, 404, { error: 'no such chat' }); }
    if (p === '/api/conv' && req.method === 'DELETE') { const id = u.searchParams.get('id'); if (loadConv(id)) fs.unlinkSync(convFile(id)); return send(res, 200, { ok: true }); }
    if (p === '/api/chat' && req.method === 'POST') {
      const b = await body(req), text = String(b.text || '').trim(); if (!text) return send(res, 400, { error: 'Type a message.' });
      const agent = AGENTS[b.agent] && enabled(b.agent) ? b.agent : null; if (!agent) return send(res, 400, { error: 'Unknown agent.' });
      const pi = b.pi === 'full' && fs.existsSync(cfg.tokenFull) ? 'full' : b.pi === 'read' && fs.existsSync(cfg.tokenRead) ? 'read' : null;
      if (b.pi && b.pi !== 'off' && !pi) return send(res, 400, { error: 'That Pi access level has no token installed.' });
      let conv = loadConv(b.conv);
      if (!conv) { conv = { id: crypto.randomBytes(6).toString('hex'), title: text.slice(0, 50), created: Date.now(), messages: [], sessions: {} }; }
      if (conv.busy && JOBS.has(conv.busy) && !JOBS.get(conv.busy).done) return send(res, 409, { error: 'Still working on the last message.' });
      const model = /^[A-Za-z0-9._:\/-]{0,80}$/.test(String(b.model || '')) ? String(b.model || '') : '';
      const job = startJob(conv, text, agent, model, pi); return send(res, 200, { job: job.id, conv: conv.id });
    }
    if (p === '/api/job') { const j = JOBS.get(u.searchParams.get('id')); return j ? send(res, 200, { text: j.text, status: j.status, done: j.done, error: j.error }) : send(res, 404, { error: 'gone' }); }
    if (p === '/api/stop' && req.method === 'POST') { const b = await body(req), j = JOBS.get(b.job); if (j && j.proc) { j.error = j.error || 'Stopped.'; j.proc.kill('SIGTERM'); } return send(res, 200, { ok: true }); }
    send(res, 404, { error: 'not found' });
  } catch (e) { send(res, 500, { error: String(e && e.message || e) }); }
};
let tlsOpts = null;
if (cfg.tlsCert && cfg.tlsKey) { try { tlsOpts = { cert: fs.readFileSync(cfg.tlsCert), key: fs.readFileSync(cfg.tlsKey) }; } catch (e) { console.error('HTTPS is configured but the certificate cannot be read (' + e.message + ') - refusing to start without it'); process.exit(1); } }
(tlsOpts ? https.createServer(tlsOpts, handler) : http.createServer(handler)).listen(cfg.port, cfg.host, () => console.log('pi-agent-console listening on ' + (tlsOpts ? 'https://' : 'http://') + cfg.host + ':' + cfg.port));
