# Sourced by get.sh and agents/install-agent.sh.  ensure_node MIN [npm]  -> makes sure `node` >= MIN (and `npm`, if asked) is on PATH.
# If the system Node is too old (or missing) the official Node.js build is downloaded from nodejs.org, checked against the published
# SHA-256 sums, and unpacked to /opt/node-vX.Y.Z with /opt/pab-node pointing at it. The system Node is never replaced.
pab_node_major() { node -e 'console.log(process.versions.node.split(".")[0])' 2>/dev/null || echo 0; }
ensure_node() {
  local min=$1 need_npm=${2:-} have
  have=$(PATH=/opt/pab-node/bin:$PATH pab_node_major)
  if [ "$have" -ge "$min" ] 2>/dev/null && { [ "$need_npm" != npm ] || (export PATH=/opt/pab-node/bin:$PATH; command -v npm >/dev/null); }; then export PATH=/opt/pab-node/bin:$PATH; return 0; fi
  local arch major ver dir
  case "$(uname -m)" in aarch64|arm64) arch=arm64;; x86_64) arch=x64;; armv7l) arch=armv7l;; *) echo "No official Node.js build for $(uname -m)" >&2; return 1;; esac
  major=$(( min > 22 ? min : 22 ))
  command -v xz >/dev/null || { command -v apt-get >/dev/null && apt-get install -y xz-utils >/dev/null 2>&1; } || { echo "xz is needed to unpack Node.js" >&2; return 1; }
  echo "==> Node.js $min+${need_npm:+ with npm} needed (found $have): installing official Node.js $major.x to /opt/pab-node"
  ver=$(curl -fsSL https://nodejs.org/dist/index.json | python3 -c 'import json,sys
m=sys.argv[1]
print(next(x["version"] for x in json.load(sys.stdin) if x["version"].startswith("v"+m+".")))' "$major") || return 1
  dir=$(mktemp -d)
  curl -fsSL -o "$dir/node.tar.xz" "https://nodejs.org/dist/$ver/node-$ver-linux-$arch.tar.xz" || return 1
  curl -fsSL "https://nodejs.org/dist/$ver/SHASUMS256.txt" | grep " node-$ver-linux-$arch.tar.xz\$" | awk '{print $1"  node.tar.xz"}' > "$dir/sum" || return 1
  (cd "$dir" && sha256sum -c sum >/dev/null) || { echo "Node.js download failed its SHA-256 check - not installing it" >&2; rm -rf "$dir"; return 1; }
  rm -rf "/opt/node-$ver"; mkdir -p "/opt/node-$ver"; tar -xJf "$dir/node.tar.xz" -C "/opt/node-$ver" --strip-components=1
  ln -sfn "/opt/node-$ver" /opt/pab-node; rm -rf "$dir"
  export PATH=/opt/pab-node/bin:$PATH
  echo "==> Node.js $(node -v) ready"
}
