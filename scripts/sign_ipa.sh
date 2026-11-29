#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
: "${CERT_P12_BASE64:?缺少 SIGNING_CERT_P12 secret}"
: "${CERT_PASSWORD?缺少 SIGNING_CERT_PASSWORD secret，无密码也要设置为空}"
: "${PROVISIONING_PROFILE_BASE64:?缺少主 App 的 PROVISIONING_PROFILE secret}"
: "${WIDGET_PROVISIONING_PROFILE_BASE64:?缺少小组件的 WIDGET_PROVISIONING_PROFILE secret}"

shopt -s nullglob
IPAS=(build/*-unsigned.ipa)
[ "${#IPAS[@]}" -eq 1 ] || { echo "必须且只能有一个未签名 IPA" >&2; exit 1; }
IPA="${IPAS[0]}"
METADATA="${SOURCE_METADATA:-build/artifact-metadata.json}"
CHECKSUMS="${SOURCE_CHECKSUMS:-build/SHA256SUMS.txt}"

python3 - "$IPA" "$METADATA" "$CHECKSUMS" <<'PY'
import hashlib
import json
import plistlib
import re
import sys
import zipfile
from pathlib import Path

ipa, metadata_path, checksums_path = map(Path, sys.argv[1:])
metadata = json.loads(metadata_path.read_text())
data = ipa.read_bytes()
digest = hashlib.sha256(data).hexdigest()
if metadata.get("schemaVersion") != 1 or metadata.get("workflow") != ".github/workflows/build.yml":
    raise SystemExit("签名源 metadata 无效")
if metadata.get("artifactKind") != "unsigned":
    raise SystemExit("签名源必须是正式无符号产物，不能使用 Spike 包")
if digest != metadata.get("sha256") or len(data) != metadata.get("size"):
    raise SystemExit("签名源 IPA 与 metadata 不匹配")
if checksums_path.read_text().strip() != f"{digest}  {ipa.name}":
    raise SystemExit("签名源 checksum 不匹配")
if not re.fullmatch(r"1\.0\.\d{6}", metadata.get("version", "")):
    raise SystemExit("签名源系统版本无效")
if not re.fullmatch(r"\d{12}", metadata.get("build", "")):
    raise SystemExit("签名源构建号无效")
if ipa.name != f"TreeNB-{metadata['build']}-unsigned.ipa":
    raise SystemExit("签名源 IPA 文件名不匹配")
with zipfile.ZipFile(ipa) as package:
    infos = [name for name in package.namelist()
             if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", name)]
    if len(infos) != 1:
        raise SystemExit("签名源 IPA 必须且只能包含一个 App")
    info = plistlib.loads(package.read(infos[0]))
    widget_paths = [name for name in package.namelist()
                    if re.fullmatch(r"Payload/[^/]+\.app/PlugIns/[^/]+\.appex/Info\.plist", name)]
    if len(widget_paths) != 1:
        raise SystemExit("签名源 IPA 必须且只能包含一个 App Extension")
    widget_info = plistlib.loads(package.read(widget_paths[0]))
if metadata.get("bundleIdentifier") != "com.openssai.app":
    raise SystemExit("签名源主 App Bundle ID 无效")
if widget_info.get("CFBundleIdentifier") != "com.openssai.app.AltWidgetExtension":
    raise SystemExit("签名源小组件 Bundle ID 无效")
expected = {
    "CFBundleIdentifier": metadata.get("bundleIdentifier"),
    "CFBundleShortVersionString": metadata.get("version"),
    "CFBundleVersion": metadata.get("build"),
    "MinimumOSVersion": metadata.get("minimumOSVersion"),
}
for key, value in expected.items():
    if info.get(key) != value:
        raise SystemExit(f"签名源 IPA 字段不匹配: {key}")
PY

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
KEYCHAIN="$WORK/signing.keychain-db"

echo "==> 导入签名证书"
printf '%s' "$CERT_P12_BASE64" | base64 --decode > "$WORK/cert.p12"
security create-keychain -p "" "$KEYCHAIN"
security set-keychain-settings -lut 21600 "$KEYCHAIN"
security unlock-keychain -p "" "$KEYCHAIN"
security import "$WORK/cert.p12" -k "$KEYCHAIN" -P "$CERT_PASSWORD" \
  -T /usr/bin/codesign -T /usr/bin/security
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "" "$KEYCHAIN" >/dev/null

prepare_profile() {
  local encoded="$1" destination="$2" entitlements="$3" bundle_id="$4"
  printf '%s' "$encoded" | base64 --decode > "$destination"
  python3 - "$destination" "$entitlements" "$bundle_id" <<'PY'
import datetime
import plistlib
import re
import subprocess
import sys

profile_path, entitlements_path, bundle_id = sys.argv[1:]
decoded = subprocess.run(
    ["security", "cms", "-D", "-i", profile_path],
    check=True, capture_output=True,
).stdout
profile = plistlib.loads(decoded)
uuid = profile.get("UUID")
if not isinstance(uuid, str) or not uuid:
    raise SystemExit("描述文件缺少有效 UUID")
expiration = profile.get("ExpirationDate")
if not isinstance(expiration, datetime.datetime):
    raise SystemExit("描述文件缺少有效到期时间")
if expiration.tzinfo is None:
    expiration = expiration.replace(tzinfo=datetime.timezone.utc)
if expiration <= datetime.datetime.now(datetime.timezone.utc):
    raise SystemExit("描述文件已过期")
team_id = profile.get("TeamIdentifier")
if not isinstance(team_id, str) or not re.fullmatch(r"[A-Z0-9]{10}", team_id):
    raise SystemExit("描述文件 TeamIdentifier 无效")
certificates = profile.get("DeveloperCertificates", [])
if not isinstance(certificates, list) or not certificates:
    raise SystemExit("描述文件缺少 DeveloperCertificates")
entitlements = profile.get("Entitlements", {})
if not isinstance(entitlements, dict):
    raise SystemExit("描述文件 Entitlements 格式无效")
if entitlements.get("application-identifier") != f"{team_id}.{bundle_id}":
    raise SystemExit("描述文件 AppID 与目标 Bundle ID 不匹配")
with open(entitlements_path, "wb") as handle:
    plistlib.dump(entitlements, handle)
print(uuid)
PY
}

APP_PP_UUID=$(prepare_profile "$PROVISIONING_PROFILE_BASE64" "$WORK/app.mobileprovision" "$WORK/app-entitlements.plist" "com.openssai.app")
WIDGET_PP_UUID=$(prepare_profile "$WIDGET_PROVISIONING_PROFILE_BASE64" "$WORK/widget.mobileprovision" "$WORK/widget-entitlements.plist" "com.openssai.app.AltWidgetExtension")
[ "$APP_PP_UUID" != "$WIDGET_PP_UUID" ] || { echo "主 App 与小组件不能共用描述文件" >&2; exit 1; }

CERT_INFO=$(python3 - "$WORK/app.mobileprovision" "$WORK/widget.mobileprovision" "$KEYCHAIN" <<'PY'
import hashlib
import plistlib
import re
import subprocess
import sys
import tempfile
from pathlib import Path

def certificate_info(path):
    decoded = subprocess.run(
        ["security", "cms", "-D", "-i", path],
        check=True, capture_output=True,
    ).stdout
    profile = plistlib.loads(decoded)
    names, teams, fingerprints = set(), set(), set()
    with tempfile.TemporaryDirectory() as directory:
        certificate = Path(directory) / "certificate.cer"
        for data in profile["DeveloperCertificates"]:
            certificate.write_bytes(data)
            fingerprints.add(hashlib.sha256(data).hexdigest().upper())
            subject = subprocess.run(
                ["openssl", "x509", "-inform", "DER", "-in", str(certificate),
                 "-noout", "-subject", "-nameopt", "sep_multiline"],
                check=True, capture_output=True, text=True,
            ).stdout
            common_names, organizational_units = [], []
            for line in subject.splitlines():
                if "=" not in line:
                    continue
                key, value = [part.strip() for part in line.split("=", 1)]
                if key == "CN":
                    common_names.append(value)
                elif key == "OU":
                    organizational_units.append(value)
            if len(common_names) != 1 or len(organizational_units) != 1:
                raise SystemExit("描述文件证书缺少唯一 CN 或 OU")
            names.update(common_names)
            teams.update(organizational_units)
    if len(names) != 1 or len(teams) != 1:
        raise SystemExit("描述文件包含多个签名身份或团队")
    if teams != {profile["TeamIdentifier"]}:
        raise SystemExit("描述文件 TeamIdentifier 与证书 OU 不匹配")
    return names.pop(), teams.pop(), fingerprints

app_name, app_team, app_fingerprints = certificate_info(sys.argv[1])
widget_name, widget_team, widget_fingerprints = certificate_info(sys.argv[2])
if app_name != widget_name or app_team != widget_team:
    raise SystemExit("主 App 与小组件描述文件必须包含同一签名身份和团队")
identities = subprocess.check_output(
    ["security", "find-identity", "-v", "-p", "codesigning", "-Z", sys.argv[3]], text=True
)
matching = set(re.findall(r'^\s*\d+\)\s+([A-F0-9]{64})\s+"' + re.escape(app_name) + r'"\s*$',
                          identities, re.MULTILINE))
valid = matching & app_fingerprints & widget_fingerprints
if len(valid) != 1:
    raise SystemExit("导入的 p12 与描述文件证书不匹配")
print(app_name, app_team, valid.pop(), sep="\t")
PY
)
IFS=$'\t' read -r CERT_NAME CERT_TEAM CERT_SHA256 <<< "$CERT_INFO"
[ -n "$CERT_NAME" ] && [ -n "$CERT_TEAM" ] && [ -n "$CERT_SHA256" ] || { echo "签名证书信息不完整" >&2; exit 1; }

echo "==> 重签 IPA (identity: $CERT_NAME)"
unzip -q "$IPA" -d "$WORK/unpacked"
APP=$(find "$WORK/unpacked/Payload" -maxdepth 1 -name "*.app" -type d)
[ -n "$APP" ] && [ "$(find "$WORK/unpacked/Payload" -maxdepth 1 -name "*.app" -type d | wc -l | tr -d ' ')" = "1" ] || {
  echo "IPA 必须且只能包含一个主 App" >&2
  exit 1
}
cp "$WORK/app.mobileprovision" "$APP/embedded.mobileprovision"

WIDGETS=("$APP"/PlugIns/*.appex)
[ "${#WIDGETS[@]}" -eq 1 ] && [ "${WIDGETS[0]}" = "$APP/PlugIns/AltWidgetExtension.appex" ] || {
  echo "IPA 必须且只能包含 AltWidgetExtension.appex" >&2
  exit 1
}
cp "$WORK/widget.mobileprovision" "${WIDGETS[0]}/embedded.mobileprovision"

codesign --force --keychain "$KEYCHAIN" --sign "$CERT_NAME" \
  --entitlements "$WORK/widget-entitlements.plist" --timestamp=none "${WIDGETS[0]}"
codesign --force --keychain "$KEYCHAIN" --sign "$CERT_NAME" \
  --entitlements "$WORK/app-entitlements.plist" --timestamp=none "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"

SIGNED="build/$(basename "$IPA" -unsigned.ipa)-signed.ipa"
SIGNED_METADATA="${SIGNED%.ipa}-metadata.json"
SIGNED_CHECKSUMS="${SIGNED%.ipa}-SHA256SUMS.txt"
[ ! -e "$SIGNED" ] && [ ! -e "$SIGNED_METADATA" ] && [ ! -e "$SIGNED_CHECKSUMS" ] || {
  echo "签名产物已存在，拒绝覆盖：$SIGNED" >&2
  exit 1
}
(cd "$WORK/unpacked" && zip -qr "$OLDPWD/$SIGNED" Payload -x "._*" -x ".DS_Store")
python3 - "$METADATA" "$SIGNED" "$SIGNED_METADATA" "$SIGNED_CHECKSUMS" \
  "$APP" "$WIDGETS" "$CERT_NAME" "$CERT_TEAM" "$CERT_SHA256" "$APP_PP_UUID" "$WIDGET_PP_UUID" <<'PY'
import datetime
import hashlib
import json
import plistlib
import re
import subprocess
import sys
from pathlib import Path

(source, signed, output, checksums, app, widget, identity, team, certificate,
 app_profile, widget_profile) = sys.argv[1:]
source_path, signed_path = Path(source), Path(signed)
app_path, widget_path = Path(app), Path(widget)
source_metadata = json.loads(source_path.read_text())
app_info = plistlib.loads((app_path / "Info.plist").read_bytes())
widget_info = plistlib.loads((widget_path / "Info.plist").read_bytes())

def binary_uuid(binary):
    output = subprocess.check_output(["dwarfdump", "--uuid", str(binary)], text=True)
    uuids = set(re.findall(r"\b[0-9A-F]{8}(?:-[0-9A-F]{4}){3}-[0-9A-F]{12}\b", output))
    if len(uuids) != 1:
        raise SystemExit(f"无法确定 UUID: {binary.name}")
    return uuids.pop()

data = signed_path.read_bytes()
digest = hashlib.sha256(data).hexdigest()
metadata = {
    "schemaVersion": 1,
    "generatedAt": datetime.datetime.now(datetime.timezone.utc).isoformat(),
    "sourceWorkflow": source_metadata["workflow"],
    "sourceRunId": source_metadata["runId"],
    "sourceCommit": source_metadata["sourceCommit"],
    "marketingVersion": source_metadata["marketingVersion"],
    "systemVersion": app_info["CFBundleShortVersionString"],
    "build": app_info["CFBundleVersion"],
    "bundleIdentifier": app_info["CFBundleIdentifier"],
    "minimumOSVersion": app_info["MinimumOSVersion"],
    "sourceIPA": {
        "fileName": source_path.name,
        "sha256": source_metadata["sha256"],
        "size": source_metadata["size"],
    },
    "fileName": signed_path.name,
    "sha256": digest,
    "size": len(data),
    "signingIdentity": identity,
    "teamID": team,
    "certificateSHA256": certificate,
    "provisioningProfiles": {"app": app_profile, "widget": widget_profile},
    "mainUUID": binary_uuid(app_path / app_info["CFBundleExecutable"]),
    "extensionUUIDs": {
        widget_path.name: binary_uuid(widget_path / widget_info["CFBundleExecutable"])
    },
}
Path(output).write_text(json.dumps(metadata, indent=2) + "\n")
Path(checksums).write_text(f"{digest}  {signed_path.name}\n")
PY
echo "完成: $SIGNED"
