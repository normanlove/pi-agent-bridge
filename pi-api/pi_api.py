#!/usr/bin/env python3
"""
pi-api - remote control API for a Raspberry Pi.  By nrmluvdev.

Runs as root on 127.0.0.1 (default port 8791). To use it from elsewhere put HTTPS or a VPN in front (see docs/REVERSE-PROXY.md).
Every request needs "Authorization: Bearer <token>". Tokens are stored only as SHA-256 hashes.
Scopes: "read" (look only) and "admin" (change anything).

Server:   python3 pi_api.py serve
Tokens:   python3 pi_api.py token create NAME [--read] [--raw] | token list | token revoke NAME
"""
import base64, datetime, grp, hashlib, hmac, json, os, pwd, secrets, shutil, socket
import subprocess, sys, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, parse_qs

VERSION = "1.0.0"
ETC = os.environ.get("PI_API_ETC", "/etc/pi-api")
DATA = os.environ.get("PI_API_DATA", "/var/lib/pi-api")
TOKENS = os.path.join(ETC, "tokens.json")
CONFIG = os.path.join(ETC, "config.json")
AUDIT = os.path.join(DATA, "audit.log")
HISTORY = os.path.join(DATA, "history")
TRASH = os.path.join(DATA, "trash")
MAX_BODY = 25 * 1024 * 1024          # biggest request accepted
MAX_READ = 10 * 1024 * 1024          # biggest file returned by GET /v1/files
MAX_OUTPUT = 2 * 1024 * 1024         # biggest stdout/stderr returned by exec
MAX_TIMEOUT = 900                    # longest a command may run (seconds)
FAIL_LIMIT, FAIL_WINDOW = 10, 900    # 10 bad tokens in 15 min locks that IP for 15 min

DEFAULT_CONFIG = {"host": "127.0.0.1", "port": 8791, "allow_ips": []}
_lock = threading.Lock()
_fails = {}   # ip -> [timestamps]


# --------------------------------------------------------------------------- helpers
def now():
    return datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S")

def stamp():
    return datetime.datetime.now().strftime("%Y%m%d-%H%M%S-%f")

def load_json(path, default):
    try:
        with open(path) as f:
            return json.load(f)
    except (OSError, ValueError):
        return default

def save_json(path, obj, mode=0o600):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = path + ".tmp"
    with open(tmp, "w") as f:
        json.dump(obj, f, indent=2)
    os.chmod(tmp, mode)
    os.replace(tmp, path)

def hash_token(t):
    return hashlib.sha256(t.encode()).hexdigest()

def audit(ip, who, method, path, detail=""):
    line = json.dumps({"time": now(), "ip": ip, "token": who, "method": method,
                       "path": path, "detail": detail[:500]})
    with _lock:
        os.makedirs(DATA, exist_ok=True)
        with open(AUDIT, "a") as f:
            f.write(line + "\n")

def clip(b):
    s = b.decode("utf-8", "replace")
    return (s[:MAX_OUTPUT] + "\n...[output cut at 2 MB]") if len(s) > MAX_OUTPUT else s

def owner_of(st):
    try: u = pwd.getpwuid(st.st_uid).pw_name
    except KeyError: u = str(st.st_uid)
    try: g = grp.getgrgid(st.st_gid).gr_name
    except KeyError: g = str(st.st_gid)
    return u, g

def save_copy(path, root):
    """Copy an existing file into history/trash before it's changed. Returns the copy's path."""
    dest = os.path.join(root, stamp(), path.lstrip("/"))
    os.makedirs(os.path.dirname(dest), exist_ok=True)
    if os.path.isdir(path) and not os.path.islink(path):
        shutil.copytree(path, dest, symlinks=True)
    else:
        shutil.copy2(path, dest, follow_symlinks=False)
    return dest

def abspath(p):
    if not p or not isinstance(p, str):
        raise ApiError(400, "path is required")
    if not p.startswith("/"):
        raise ApiError(400, "path must be absolute, e.g. /var/www/html/index.html")
    return os.path.normpath(p)


class ApiError(Exception):
    def __init__(self, status, msg):
        super().__init__(msg); self.status = status; self.msg = msg


# --------------------------------------------------------------------------- actions
def act_info(_):
    def sh(c):
        try: return subprocess.run(c, shell=True, capture_output=True, text=True, timeout=10).stdout.strip()
        except Exception: return ""
    units = sh("systemctl list-units --type=service --state=running --no-legend --plain | awk '{print $1}'").split()
    custom = [os.path.basename(p) for p in sorted(os.listdir("/etc/systemd/system"))
              if p.endswith(".service") and os.path.isfile(os.path.join("/etc/systemd/system", p))
              and not os.path.islink(os.path.join("/etc/systemd/system", p))] if os.path.isdir("/etc/systemd/system") else []
    du = shutil.disk_usage("/")
    mem = {}
    for l in open("/proc/meminfo"):
        k, v = l.split(":"); mem[k] = int(v.split()[0]) * 1024
    return {
        "hostname": socket.gethostname(), "api_version": VERSION,
        "os": sh(". /etc/os-release; echo $PRETTY_NAME"), "kernel": os.uname().release,
        "uptime_seconds": int(float(open("/proc/uptime").read().split()[0])),
        "load": os.getloadavg(), "cpu_temp_c": (int(open("/sys/class/thermal/thermal_zone0/temp").read()) / 1000
                                               if os.path.exists("/sys/class/thermal/thermal_zone0/temp") else None),
        "disk": {"total": du.total, "used": du.used, "free": du.free},
        "memory": {"total": mem.get("MemTotal"), "available": mem.get("MemAvailable")},
        "custom_services": {u: ("running" if u in units else sh(f"systemctl is-active {u}")) for u in custom},
        "web_root": "/var/www/html" if os.path.isdir("/var/www/html") else None,
    }

def act_exec(body):
    cmd = body.get("command")
    if not cmd or not isinstance(cmd, str):
        raise ApiError(400, "command is required")
    timeout = min(int(body.get("timeout", 120)), MAX_TIMEOUT)
    cwd = body.get("cwd") or "/root"
    user = body.get("user") or "root"
    argv = ["bash", "-lc", cmd] if user == "root" else ["runuser", "-u", user, "--", "bash", "-lc", cmd]
    t0 = time.time()
    try:
        r = subprocess.run(argv, cwd=cwd, input=(body.get("stdin") or "").encode(),
                           capture_output=True, timeout=timeout)
        return {"exit_code": r.returncode, "stdout": clip(r.stdout), "stderr": clip(r.stderr),
                "seconds": round(time.time() - t0, 2)}
    except subprocess.TimeoutExpired as e:
        return {"exit_code": None, "timed_out": True, "stdout": clip(e.stdout or b""),
                "stderr": clip(e.stderr or b""), "seconds": timeout}
    except FileNotFoundError:
        raise ApiError(400, f"cwd does not exist: {cwd}")

def act_read(q):
    p = abspath(q.get("path"))
    if not os.path.lexists(p):
        raise ApiError(404, f"not found: {p}")
    st = os.lstat(p)
    u, g = owner_of(st)
    meta = {"path": p, "owner": u, "group": g, "mode": oct(st.st_mode & 0o7777),
            "modified": datetime.datetime.fromtimestamp(st.st_mtime).isoformat(timespec="seconds")}
    if os.path.islink(p):
        meta.update(type="symlink", target=os.readlink(p)); return meta
    if os.path.isdir(p):
        entries = []
        for name in sorted(os.listdir(p)):
            fp = os.path.join(p, name)
            try: s = os.lstat(fp)
            except OSError: continue
            entries.append({"name": name, "type": "symlink" if os.path.islink(fp) else "dir" if os.path.isdir(fp) else "file",
                            "size": s.st_size, "mode": oct(s.st_mode & 0o7777)})
        meta.update(type="dir", entries=entries); return meta
    size = st.st_size
    limit = min(int(q.get("max_bytes", MAX_READ)), MAX_READ)
    with open(p, "rb") as f:
        data = f.read(limit)
    meta.update(type="file", size=size, truncated=size > limit)
    try:
        if b"\x00" in data:
            raise UnicodeDecodeError("utf-8", data, 0, 1, "binary")
        meta.update(encoding="utf-8", content=data.decode("utf-8"))
    except UnicodeDecodeError:
        meta.update(encoding="base64", content=base64.b64encode(data).decode())
    return meta

def act_write(body):
    p = abspath(body.get("path"))
    if "content" not in body:
        raise ApiError(400, "content is required")
    enc = body.get("encoding", "utf-8")
    data = base64.b64decode(body["content"]) if enc == "base64" else str(body["content"]).encode()
    existed = os.path.isfile(p)
    if os.path.isdir(p):
        raise ApiError(400, f"{p} is a folder")
    if not os.path.isdir(os.path.dirname(p)):
        if body.get("mkdirs"): os.makedirs(os.path.dirname(p), exist_ok=True)
        else: raise ApiError(400, f"folder {os.path.dirname(p)} doesn't exist (send mkdirs: true to create it)")
    backup = save_copy(p, HISTORY) if existed else None
    old = os.stat(p) if existed else None
    tmp = p + f".pi-api-{secrets.token_hex(4)}.tmp"
    with open(tmp, "wb") as f:
        f.write(data)
    # keep the old owner/mode unless new ones are given
    mode = int(str(body["mode"]), 8) if body.get("mode") else (old.st_mode & 0o7777 if old else 0o644)
    os.chmod(tmp, mode)
    uid = pwd.getpwnam(body["owner"]).pw_uid if body.get("owner") else (old.st_uid if old else 0)
    gid = grp.getgrnam(body["group"]).gr_gid if body.get("group") else (old.st_gid if old else 0)
    os.chown(tmp, uid, gid)
    os.replace(tmp, p)
    return {"path": p, "bytes": len(data), "created": not existed, "previous_version": backup}

def act_delete(q):
    p = abspath(q.get("path"))
    if p in ("/", "/etc", "/usr", "/bin", "/boot", "/var", "/home", "/root", "/opt", "/lib", "/sbin"):
        raise ApiError(400, f"refusing to delete {p}")
    if not os.path.lexists(p):
        raise ApiError(404, f"not found: {p}")
    dest = os.path.join(TRASH, stamp(), p.lstrip("/"))
    os.makedirs(os.path.dirname(dest), exist_ok=True)
    shutil.move(p, dest)
    return {"path": p, "moved_to_trash": dest, "undo": f"mv '{dest}' '{p}'"}

SERVICE_ACTIONS = {"status", "start", "stop", "restart", "reload", "enable", "disable", "logs"}
def act_service(body, scope):
    name, action = body.get("name"), body.get("action", "status")
    if not name or not all(c.isalnum() or c in "-_.@" for c in name):
        raise ApiError(400, "name must be a service name like derby.service")
    if action not in SERVICE_ACTIONS:
        raise ApiError(400, f"action must be one of {sorted(SERVICE_ACTIONS)}")
    if scope != "admin" and action not in ("status", "logs"):
        raise ApiError(403, "this token is read-only")
    if action == "logs":
        n = min(int(body.get("lines", 100)), 2000)
        cmd = ["journalctl", "-u", name, "-n", str(n), "--no-pager"]
    elif action == "status":
        cmd = ["systemctl", "status", name, "--no-pager", "-l"]
    else:
        cmd = ["systemctl", action, name]
    r = subprocess.run(cmd, capture_output=True, text=True, timeout=120)
    active = subprocess.run(["systemctl", "is-active", name], capture_output=True, text=True).stdout.strip()
    return {"name": name, "action": action, "exit_code": r.returncode, "output": (r.stdout + r.stderr)[-200000:],
            "active": active}

def act_audit(q):
    n = min(int(q.get("lines", 100)), 5000)
    try:
        lines = open(AUDIT).read().splitlines()[-n:]
    except OSError:
        lines = []
    return {"entries": [json.loads(l) for l in lines if l.strip()]}

def tokens_list():
    return [{"name": n, "scope": t["scope"], "created": t.get("created"), "last_used": t.get("last_used")}
            for n, t in load_json(TOKENS, {}).items()]

def tokens_create(name, scope):
    if not name or not all(c.isalnum() or c in "-_." for c in name) or len(name) > 40:
        raise ApiError(400, "name: letters, numbers, - _ . (max 40)")
    if scope not in ("read", "admin"):
        raise ApiError(400, "scope must be read or admin")
    with _lock:
        toks = load_json(TOKENS, {})
        if name in toks:
            raise ApiError(409, f"a token called {name} already exists - revoke it first")
        raw = "piapi_" + secrets.token_urlsafe(32)
        toks[name] = {"hash": hash_token(raw), "scope": scope, "created": now(), "last_used": None}
        save_json(TOKENS, toks)
    return {"name": name, "scope": scope, "token": raw,
            "note": "Shown once only. Store it somewhere safe."}

def tokens_revoke(name):
    with _lock:
        toks = load_json(TOKENS, {})
        if name not in toks:
            raise ApiError(404, f"no token called {name}")
        del toks[name]; save_json(TOKENS, toks)
    return {"revoked": name}

HELP = {
    "api": "pi-api " + VERSION, "auth": "Authorization: Bearer <token>",
    "endpoints": {
        "GET /v1/health": "no auth - is the API up",
        "GET /v1/help": "this list",
        "GET /v1/info": "system summary: OS, disk, memory, temperature, custom services",
        "POST /v1/exec": "{command, timeout?=120 (max 900), cwd?=/root, user?=root, stdin?} -> {exit_code, stdout, stderr}  [admin]",
        "GET /v1/files?path=": "read a file (utf-8 or base64) or list a folder",
        "PUT /v1/files": "{path, content, encoding?=utf-8|base64, mode?, owner?, group?, mkdirs?} - old version kept  [admin]",
        "DELETE /v1/files?path=": "moves to trash (undo command returned)  [admin]",
        "POST /v1/services": "{name, action: status|logs|start|stop|restart|reload|enable|disable, lines?}  [admin except status/logs]",
        "GET /v1/audit?lines=": "recent API activity",
        "GET /v1/tokens": "list tokens  [admin]",
        "POST /v1/tokens": "{name, scope: read|admin} -> new token, shown once  [admin]",
        "DELETE /v1/tokens?name=": "revoke a token  [admin]",
    },
}


# --------------------------------------------------------------------------- HTTP
class Handler(BaseHTTPRequestHandler):
    server_version = "pi-api/" + VERSION
    sys_version = ""

    def log_message(self, *a):  # quiet; we keep our own audit log
        pass

    def client_ip(self):
        xff = self.headers.get("X-Forwarded-For")
        # Apache appends the real client as the LAST entry; earlier ones can be faked
        return xff.split(",")[-1].strip() if xff else self.client_address[0]

    def send(self, status, obj):
        body = json.dumps(obj, indent=1).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def auth(self, ip):
        cfg = self.server.cfg
        if cfg.get("allow_ips") and ip not in cfg["allow_ips"]:
            raise ApiError(403, "this IP address isn't allowed")
        with _lock:
            recent = [t for t in _fails.get(ip, []) if time.time() - t < FAIL_WINDOW]
            _fails[ip] = recent
        if len(recent) >= FAIL_LIMIT:
            raise ApiError(429, "too many bad tokens from this address - wait 15 minutes")
        h = self.headers.get("Authorization", "")
        raw = h[7:].strip() if h.lower().startswith("bearer ") else ""
        hv = hash_token(raw) if raw else ""
        toks = load_json(TOKENS, {})
        for name, t in toks.items():
            if raw and hmac.compare_digest(t["hash"], hv):
                with _lock:
                    toks2 = load_json(TOKENS, {})
                    if name in toks2:
                        toks2[name]["last_used"] = now(); save_json(TOKENS, toks2)
                return name, t["scope"]
        with _lock:
            _fails.setdefault(ip, []).append(time.time())
        raise ApiError(401, "missing or wrong token (send Authorization: Bearer <token>)")

    def body(self):
        n = int(self.headers.get("Content-Length") or 0)
        if n > MAX_BODY:
            raise ApiError(413, "request too big (25 MB max)")
        if not n:
            return {}
        try:
            obj = json.loads(self.rfile.read(n))
        except ValueError:
            raise ApiError(400, "body must be JSON")
        if not isinstance(obj, dict):
            raise ApiError(400, "body must be a JSON object")
        return obj

    def handle_any(self, method):
        ip = self.client_ip()
        u = urlparse(self.path)
        path = u.path.rstrip("/") or "/"
        if path.startswith("/pi-api"):
            path = path[len("/pi-api"):] or "/"
        q = {k: v[-1] for k, v in parse_qs(u.query).items()}
        who = "-"
        try:
            if path in ("/v1/health", "/"):
                return self.send(200, {"ok": True, "api": "pi-api", "version": VERSION})
            who, scope = self.auth(ip)
            body = self.body() if method in ("POST", "PUT") else {}
            need_admin = (method, path) in {("POST", "/v1/exec"), ("PUT", "/v1/files"), ("DELETE", "/v1/files"),
                                           ("GET", "/v1/tokens"), ("POST", "/v1/tokens"), ("DELETE", "/v1/tokens")}
            if need_admin and scope != "admin":
                raise ApiError(403, "this token is read-only")
            detail = ""
            if path == "/v1/exec": detail = body.get("command", "")
            elif path == "/v1/files": detail = (body.get("path") if method == "PUT" else q.get("path")) or ""
            elif path == "/v1/services": detail = f'{body.get("action")} {body.get("name")}'
            elif path == "/v1/tokens": detail = body.get("name") or q.get("name") or ""
            audit(ip, who, method, path, detail)
            routes = {
                ("GET", "/v1/help"): lambda: HELP,
                ("GET", "/v1/info"): lambda: act_info(q),
                ("POST", "/v1/exec"): lambda: act_exec(body),
                ("GET", "/v1/files"): lambda: act_read(q),
                ("PUT", "/v1/files"): lambda: act_write(body),
                ("DELETE", "/v1/files"): lambda: act_delete(q),
                ("POST", "/v1/services"): lambda: act_service(body, scope),
                ("GET", "/v1/audit"): lambda: act_audit(q),
                ("GET", "/v1/tokens"): lambda: {"tokens": tokens_list()},
                ("POST", "/v1/tokens"): lambda: tokens_create(body.get("name"), body.get("scope", "read")),
                ("DELETE", "/v1/tokens"): lambda: tokens_revoke(q.get("name")),
            }
            fn = routes.get((method, path))
            if not fn:
                raise ApiError(404, f"no such endpoint: {method} {path} - see GET /v1/help")
            self.send(200, fn())
        except ApiError as e:
            if e.status in (401, 429):
                audit(ip, who, method, path, f"refused: {e.msg}")
            self.send(e.status, {"error": e.msg})
        except PermissionError as e:
            self.send(403, {"error": f"permission denied: {e}"})
        except (ValueError, KeyError, TypeError) as e:
            self.send(400, {"error": f"bad request: {e}"})
        except Exception as e:  # never crash the server
            self.send(500, {"error": f"{type(e).__name__}: {e}"})

    def do_GET(self): self.handle_any("GET")
    def do_POST(self): self.handle_any("POST")
    def do_PUT(self): self.handle_any("PUT")
    def do_DELETE(self): self.handle_any("DELETE")


def serve():
    cfg = {**DEFAULT_CONFIG, **load_json(CONFIG, {})}
    os.makedirs(DATA, mode=0o700, exist_ok=True)
    srv = ThreadingHTTPServer((cfg["host"], int(cfg["port"])), Handler)
    srv.cfg = cfg
    srv.daemon_threads = True
    print(f"pi-api {VERSION} listening on {cfg['host']}:{cfg['port']}", flush=True)
    srv.serve_forever()


def cli(argv):
    try:
        if argv[:1] == ["serve"]:
            return serve()
        if argv[:2] == ["token", "create"] and len(argv) >= 3:
            r = tokens_create(argv[2], "read" if "--read" in argv else "admin")
            if "--raw" in argv:
                print(r["token"]); return
            print(f"Token '{r['name']}' ({r['scope']}):\n\n  {r['token']}\n\nShown once only - store it somewhere safe.")
            return
        if argv[:2] == ["token", "list"]:
            for t in tokens_list():
                print(f"{t['name']:<20} {t['scope']:<6} created {t['created']}  last used {t['last_used'] or 'never'}")
            return
        if argv[:2] == ["token", "revoke"] and len(argv) == 3:
            tokens_revoke(argv[2]); print(f"Revoked {argv[2]}"); return
    except ApiError as e:
        sys.exit(f"Error: {e.msg}")
    print(__doc__)
    sys.exit(1)


if __name__ == "__main__":
    cli(sys.argv[1:])
