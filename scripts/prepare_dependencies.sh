#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$(pwd)"
LOCK="$ROOT/config/dependency-lock.json"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

log() { printf '[prepare] %s\n' "$*"; }
fail() { printf '[prepare] 错误：%s\n' "$*" >&2; exit 1; }
[ -f "$LOCK" ] || fail "缺少依赖锁文件 $LOCK"

locked_field() {
  python3 - "$LOCK" "$1" "$2" <<'PY'
import json
import sys
with open(sys.argv[1], encoding="utf-8") as handle:
    value = json.load(handle)["dependencies"][sys.argv[2]][sys.argv[3]]
if not isinstance(value, str) or not value:
    raise SystemExit("Invalid dependency lock field")
print(value)
PY
}

tree_digest() {
  python3 - "$1" <<'PY'
import hashlib
import os
import sys
from pathlib import Path

root = Path(sys.argv[1])
digest = hashlib.sha256()
for directory, dirs, files in os.walk(root, followlinks=False):
    dirs[:] = sorted(name for name in dirs if name != ".treenb-lock")
    for name in sorted(files):
        if name == ".treenb-lock":
            continue
        path = Path(directory) / name
        digest.update(str(path.relative_to(root)).encode("utf-8") + b"\0")
        if path.is_symlink():
            digest.update(b"L" + os.readlink(path).encode("utf-8"))
        else:
            file_digest = hashlib.sha256()
            with path.open("rb") as handle:
                for chunk in iter(lambda: handle.read(1024 * 1024), b""):
                    file_digest.update(chunk)
            digest.update(b"F" + file_digest.digest())
print(digest.hexdigest())
PY
}

write_marker() {
  python3 - "$1" "$2" "$(tree_digest "$1")" <<'PY'
import json
import sys
from pathlib import Path
Path(sys.argv[1], ".treenb-lock").write_text(json.dumps({
    "archiveSha256": sys.argv[2],
    "preparedTreeSHA256": sys.argv[3],
}) + "\n")
PY
}

validate_archive() {
  python3 - "$1" "$2" <<'PY'
import posixpath
import sys
import tarfile
import zipfile

path, kind = sys.argv[1:]
if kind == "zip":
    with zipfile.ZipFile(path) as archive:
        infos = archive.infolist()
        names = [info.filename for info in infos]
        if len(infos) > 100000 or sum(info.file_size for info in infos) > 1024 ** 3:
            raise SystemExit("ZIP archive exceeds extraction limits")
        for info in infos:
            normalized = info.filename.replace("\\", "/")
            if normalized.startswith("/") or ".." in normalized.split("/"):
                raise SystemExit(f"Unsafe archive path: {info.filename}")
            if (info.external_attr >> 16) & 0o170000 == 0o120000:
                target = archive.read(info).decode("utf-8").strip().replace("\\", "/")
                if not target or target.startswith("/"):
                    raise SystemExit(f"Unsafe ZIP symlink target: {info.filename}")
                resolved = posixpath.normpath(posixpath.join(posixpath.dirname(normalized), target))
                if resolved == ".." or resolved.startswith("../"):
                    raise SystemExit(f"ZIP symlink escapes extraction root: {info.filename}")
else:
    with tarfile.open(path, "r:*") as archive:
        members = archive.getmembers()
        names = [member.name for member in members]
        for member in members:
            if member.issym() or member.islnk() or member.isdev():
                raise SystemExit(f"Unsupported archive member: {member.name}")
for name in names:
    normalized = name.replace("\\", "/")
    if normalized.startswith("/") or ".." in normalized.split("/"):
        raise SystemExit(f"Unsafe archive path: {name}")
PY
}

fetch_locked() {
  local name="$1" destination="$2" strip="$3"
  local url sha marker="$destination/.treenb-lock"
  url=$(locked_field "$name" url)
  sha=$(locked_field "$name" sha256)
  if [ -f "$marker" ]; then
    if python3 - "$marker" "$destination" "$sha" "$(tree_digest "$destination")" <<'PY'
import json
import sys
marker = json.load(open(sys.argv[1]))
raise SystemExit(0 if marker.get("archiveSha256") == sys.argv[3]
                 and marker.get("preparedTreeSHA256") == sys.argv[4] else 1)
PY
    then
      log "$name 缓存内容校验通过，跳过"
      return
    fi
    fail "$destination 缓存内容与依赖锁不一致；请先移走旧目录，避免沿用被修改的源码"
  fi
  if [ -e "$destination" ] && [ -n "$(find "$destination" -mindepth 1 -maxdepth 1 -print -quit)" ]; then
    fail "$destination 已存在但未匹配依赖锁；请先移走旧目录，避免覆盖本地修改"
  fi

  local archive="$WORK/$name.archive" extracted="$WORK/$name"
  log "下载并校验 $name"
  curl -fL --retry 4 --retry-delay 2 --connect-timeout 20 --max-time 900 "$url" -o "$archive"
  local actual
  actual=$(shasum -a 256 "$archive" | cut -d ' ' -f 1)
  [ "$actual" = "$sha" ] || fail "$name SHA256 不符：$actual"
  mkdir -p "$extracted"
  if [ "$strip" = "zip" ]; then
    validate_archive "$archive" zip
    unzip -q "$archive" -d "$extracted"
    extracted="$extracted/OpenSSL.xcframework"
  else
    validate_archive "$archive" tar
    tar xzf "$archive" -C "$extracted" --strip-components=1
  fi
  [ -d "$extracted" ] || fail "$name 解压后缺少预期目录"
  mkdir -p "$(dirname "$destination")"
  rm -rf "$destination"
  mv "$extracted" "$destination"
  write_marker "$destination" "$sha"
  log "$name 就绪"
}

mkdir -p upstream Dependencies
fetch_locked openSSS "$ROOT/upstream/openSSS" tar
fetch_locked TreeNewBee "$ROOT/upstream/TreeNewBee" tar
fetch_locked litehook "$ROOT/upstream/TreeNewBee/litehook" tar
fetch_locked OpenSSL "$ROOT/Dependencies/OpenSSL.xcframework" zip

# 第三方 framework 的旧签名不属于当前开发者证书。
find Dependencies/OpenSSL.xcframework -name "_CodeSignature" -type d -exec rm -rf {} +

log "自编译 IDevice.xcframework（location_simulation）"
bash ./scripts/build_idevice.sh

log "执行上游改造补丁"
bash ./scripts/patch_upstream.sh

if [ "${SPIKE:-false}" = "true" ]; then
  log "注入 TNB_SPIKE 编译条件（Spike 包）"
  python3 ./scripts/inject_spike.py
else
  python3 ./scripts/inject_spike.py --remove >/dev/null
fi

write_marker "$ROOT/upstream/openSSS" "$(locked_field openSSS sha256)"
write_marker "$ROOT/upstream/TreeNewBee" "$(locked_field TreeNewBee sha256)"
write_marker "$ROOT/upstream/TreeNewBee/litehook" "$(locked_field litehook sha256)"
write_marker "$ROOT/Dependencies/OpenSSL.xcframework" "$(locked_field OpenSSL sha256)"

command -v xcodegen >/dev/null 2>&1 || fail "未安装 xcodegen"
log "xcodegen generate"
xcodegen generate
[ -f Package.resolved ] || fail "缺少根目录 Package.resolved，拒绝自动浮动解析依赖"
mkdir -p TreeNB.xcodeproj/project.xcworkspace/xcshareddata/swiftpm
cp Package.resolved TreeNB.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
python3 ./scripts/fix_scheme.py
log "全部依赖与补丁就绪"
