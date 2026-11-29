#!/usr/bin/env python3
import argparse
import hashlib
import json
import os
import plistlib
import re
import shutil
import tempfile
import urllib.request
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
ENGINE_NAME = "treenb-bootstrap-6c1911dd"
ENGINE_SHA256 = "6c1911dd4a1f62f799c5e2147fc34ab121817511b6444c043dc9ffdfd8d1044c"
ENGINE_URL = f"https://github.com/SheldonJoO/TreeNB/releases/download/v1.4.6/{ENGINE_NAME}"
SIDEINSTALLER_IPA_NAME = "TreeNB-202611291023-unsigned.ipa"
SIDEINSTALLER_IPA_SHA256 = "e4a07020723532c4cb79c60bc48612386587d8118796f10c36ba3a457402f4f6"
SIDEINSTALLER_IPA_SIZE = 20955134


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def main() -> None:
    parser = argparse.ArgumentParser(description="Build TreeNB install and update static site")
    parser.add_argument(
        "--ipa",
        type=Path,
        default=ROOT / "build/ci-46110290309/TreeNB-202611281307-unsigned.ipa",
    )
    parser.add_argument("--engine", type=Path, default=ROOT / "bootstrap" / ENGINE_NAME)
    parser.add_argument("--sideinstaller-ipa", type=Path, required=True)
    args = parser.parse_args()

    manifest = json.loads((ROOT / "updates/latest.json").read_text(encoding="utf-8"))
    ipa = args.ipa.resolve()
    if not ipa.is_file():
        raise SystemExit(f"IPA not found: {ipa}")
    if sha256(ipa) != manifest["sha256"]:
        raise SystemExit("IPA SHA256 does not match updates/latest.json")
    if ipa.stat().st_size != manifest["size"]:
        raise SystemExit("IPA size does not match updates/latest.json")
    if ipa.name != f"TreeNB-{manifest['build']}-unsigned.ipa":
        raise SystemExit("IPA filename does not match update manifest build")
    if manifest.get("packageType") != "unsigned_ipa":
        raise SystemExit("Static installer requires an unsigned IPA")
    if manifest.get("releaseUrl") != f"https://github.com/SheldonJoO/TreeNB/releases/tag/v{manifest['version']}":
        raise SystemExit("Release URL does not match marketing version")
    if not manifest.get("downloadUrl", "").endswith(f"/downloads/{ipa.name}"):
        raise SystemExit("Download URL does not match IPA filename")
    with zipfile.ZipFile(ipa) as package:
        info_paths = [name for name in package.namelist()
                      if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", name)]
        if len(info_paths) != 1:
            raise SystemExit("IPA must contain exactly one app")
        info = plistlib.loads(package.read(info_paths[0]))
    expected_info = {
        "CFBundleIdentifier": manifest["bundleIdentifier"],
        "CFBundleShortVersionString": manifest["systemVersion"],
        "CFBundleVersion": manifest["build"],
        "MinimumOSVersion": manifest["minimumOSVersion"],
    }
    for key, expected in expected_info.items():
        if info.get(key) != expected:
            raise SystemExit(f"IPA Info.plist does not match update manifest: {key}")

    candidate = args.sideinstaller_ipa.resolve()
    if not candidate.is_file():
        raise SystemExit(f"SideInstaller IPA not found: {candidate}")
    if candidate.name != SIDEINSTALLER_IPA_NAME:
        raise SystemExit("SideInstaller IPA filename does not match the candidate build")
    if sha256(candidate) != SIDEINSTALLER_IPA_SHA256:
        raise SystemExit("SideInstaller IPA SHA256 mismatch")
    if candidate.stat().st_size != SIDEINSTALLER_IPA_SIZE:
        raise SystemExit("SideInstaller IPA size mismatch")
    with zipfile.ZipFile(candidate) as package:
        info_paths = [name for name in package.namelist()
                      if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", name)]
        if len(info_paths) != 1:
            raise SystemExit("SideInstaller IPA must contain exactly one app")
        candidate_info = plistlib.loads(package.read(info_paths[0]))
    expected_candidate_info = {
        "CFBundleIdentifier": "com.openssai.app",
        "CFBundleShortVersionString": "1.0.261129",
        "CFBundleVersion": "202611291023",
        "MinimumOSVersion": "15.0",
    }
    for key, expected in expected_candidate_info.items():
        if candidate_info.get(key) != expected:
            raise SystemExit(f"SideInstaller IPA Info.plist mismatch: {key}")

    engine = args.engine.resolve()
    if not engine.is_file():
        engine.parent.mkdir(parents=True, exist_ok=True)
        print(f"Downloading verified engine from {ENGINE_URL}")
        descriptor, temporary_name = tempfile.mkstemp(prefix=".treenb-engine-", dir=engine.parent)
        os.close(descriptor)
        temporary = Path(temporary_name)
        try:
            urllib.request.urlretrieve(ENGINE_URL, temporary)
            if sha256(temporary) != ENGINE_SHA256:
                raise SystemExit("Bootstrap engine SHA256 mismatch")
            os.replace(temporary, engine)
        finally:
            temporary.unlink(missing_ok=True)
    if sha256(engine) != ENGINE_SHA256:
        raise SystemExit("Bootstrap engine SHA256 mismatch")

    dist = ROOT / "dist"
    if dist.exists():
        shutil.rmtree(dist)
    (dist / "downloads").mkdir(parents=True)
    (dist / "updates").mkdir()

    shutil.copy2(ROOT / "index.html", dist / "index.html")
    shutil.copytree(ROOT / "assets", dist / "assets")
    shutil.copytree(ROOT / "help", dist / "help")
    (dist / "CNAME").write_text("TreeNB.idoer.help\n", encoding="utf-8")
    (dist / ".nojekyll").write_text("", encoding="utf-8")
    shutil.copy2(ROOT / "bootstrap/install-v146.txt", dist / "install-v146.txt")
    shutil.copy2(ipa, dist / "downloads" / ipa.name)
    shutil.copy2(candidate, dist / "downloads" / candidate.name)
    shutil.copy2(engine, dist / ENGINE_NAME)
    for source in (ROOT / "updates").glob("*.json"):
        shutil.copy2(source, dist / "updates" / source.name)

    (dist / "_headers").write_text(
        "/downloads/*\n  Cache-Control: public, max-age=31536000, immutable\n"
        f"/{ENGINE_NAME}\n  Cache-Control: public, max-age=31536000, immutable\n"
        "/updates/latest.json\n  Cache-Control: no-cache\n"
        "/updates/*.json\n  Cache-Control: no-cache\n",
        encoding="utf-8",
    )

    checksums = []
    for path in sorted(dist.rglob("*")):
        if path.is_file() and path.name not in {"_headers", "SHA256SUMS.txt"}:
            checksums.append(f"{sha256(path)}  {path.relative_to(dist)}")
    (dist / "SHA256SUMS.txt").write_text("\n".join(checksums) + "\n", encoding="utf-8")
    print(f"Built {dist} ({sum(p.stat().st_size for p in dist.rglob('*') if p.is_file())} bytes)")


if __name__ == "__main__":
    main()
