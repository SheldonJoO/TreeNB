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
CANDIDATE_IPAS = (
    {
        "name": "TreeNB-202612011411-unsigned.ipa",
        "sha256": "ea2ac7a6414f3b2b46f861fc36721e9e3bc63a19f8bd5fd6df71c7ed7cbb1d46",
        "size": 21139354,
        "version": "1.0.261201",
        "build": "202612011411",
    },
    {
        "name": "TreeNB-202612011302-unsigned.ipa",
        "sha256": "3a8086c69976ae9581ed7164ed0639dd1f8ad5c397f340189e9c81a218bbf561",
        "size": 21139580,
        "version": "1.0.261201",
        "build": "202612011302",
    },
    {
        "name": "TreeNB-202612011149-unsigned.ipa",
        "sha256": "b35d0fade34e01c6b259337e5a5990884360e35984fbeba742aa22a3a2d8fa8e",
        "size": 21139286,
        "version": "1.0.261201",
        "build": "202612011149",
    },
    {
        "name": "TreeNB-202612011055-unsigned.ipa",
        "sha256": "8acd57cdf92d314bdfa432c6b4f33103a593276222d56dbcf28a2b0f426efd6b",
        "size": 21133477,
        "version": "1.0.261201",
        "build": "202612011055",
    },
    {
        "name": "TreeNB-202612010959-unsigned.ipa",
        "sha256": "09e23c15316cfc9731e7e17a97ef153a11e2bb40a4faf90be201b8c4bebcae1c",
        "size": 21133600,
        "version": "1.0.261201",
        "build": "202612010959",
    },
    {
        "name": "TreeNB-202611302216-unsigned.ipa",
        "sha256": "86a6d8939bf31d2bda0b225a68cbe2503b806002ce41d3e1523a910dbb9fe292",
        "size": 21119368,
        "version": "1.0.261130",
        "build": "202611302216",
    },
    {
        "name": "TreeNB-202611292115-unsigned.ipa",
        "sha256": "244ff8c4713a9696824e1c68df56d507a4bdfe2dba976ad455ac39b41b73c3bf",
        "size": 21030483,
        "version": "1.0.261129",
        "build": "202611292115",
    },
    {
        "name": "TreeNB-202611281307-unsigned.ipa",
        "sha256": "e44908407e6ef9219484d99519331421a76d9e71ce7c65d44ed3125bddcd8649",
        "size": 20940372,
        "version": "1.0.261128",
        "build": "202611281307",
    },
    {
        "name": "TreeNB-202611291023-unsigned.ipa",
        "sha256": "e4a07020723532c4cb79c60bc48612386587d8118796f10c36ba3a457402f4f6",
        "size": 20955134,
        "version": "1.0.261129",
        "build": "202611291023",
    },
    {
        "name": "TreeNB-202611291747-unsigned.ipa",
        "sha256": "326e891ef3d61f476d844925a34ae48de79c1e3fa1a57e123274a67a20463e21",
        "size": 21026725,
        "version": "1.0.261129",
        "build": "202611291747",
    },
    {
        "name": "TreeNB-202611291158-unsigned.ipa",
        "sha256": "dd541f802aeac3c2e6c8681065353cab938371b63fc5b99de603f7d3b51ef518",
        "size": 21012124,
        "version": "1.0.261129",
        "build": "202611291158",
    },
)
VPN_PROFILE_NAME = "TreeNB-LocalDevVPN.mobileconfig"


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
        default=ROOT / "build/TreeNB-202612011532-unsigned.ipa",
    )
    parser.add_argument("--engine", type=Path, default=ROOT / "bootstrap" / ENGINE_NAME)
    parser.add_argument("--candidate-ipa", type=Path, action="append", required=True)
    parser.add_argument("--qoder-fallback", action="store_true")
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

    candidates_by_name = {candidate["name"]: candidate for candidate in CANDIDATE_IPAS}
    supplied_names = [path.name for path in args.candidate_ipa]
    if len(supplied_names) != len(set(supplied_names)) or set(supplied_names) != set(candidates_by_name):
        raise SystemExit("Candidate IPA arguments must supply each known build exactly once")
    candidates = []
    for argument in args.candidate_ipa:
        candidate_path = argument.resolve()
        expected = candidates_by_name[candidate_path.name]
        if not candidate_path.is_file():
            raise SystemExit(f"Candidate IPA not found: {candidate_path}")
        if sha256(candidate_path) != expected["sha256"]:
            raise SystemExit(f"Candidate IPA SHA256 mismatch: {candidate_path.name}")
        if candidate_path.stat().st_size != expected["size"]:
            raise SystemExit(f"Candidate IPA size mismatch: {candidate_path.name}")
        with zipfile.ZipFile(candidate_path) as package:
            info_paths = [name for name in package.namelist()
                          if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", name)]
            if len(info_paths) != 1:
                raise SystemExit("Candidate IPA must contain exactly one app")
            candidate_info = plistlib.loads(package.read(info_paths[0]))
        expected_candidate_info = {
            "CFBundleIdentifier": "com.openssai.app",
            "CFBundleShortVersionString": expected["version"],
            "CFBundleVersion": expected["build"],
            "MinimumOSVersion": "15.0",
        }
        for key, value in expected_candidate_info.items():
            if candidate_info.get(key) != value:
                raise SystemExit(f"Candidate IPA Info.plist mismatch: {key}")
        candidates.append(candidate_path)

    profile = (ROOT / "config" / VPN_PROFILE_NAME).resolve()
    if not profile.is_file():
        raise SystemExit(f"VPN profile not found: {profile}")
    profile_data = plistlib.loads(profile.read_bytes())
    profile_payloads = profile_data.get("PayloadContent")
    if profile_data.get("PayloadType") != "Configuration" or not isinstance(profile_payloads, list) or len(profile_payloads) != 1:
        raise SystemExit("VPN profile must contain exactly one payload")
    profile_payload = profile_payloads[0]
    expected_profile = {
        "PayloadType": "com.apple.vpn.managed",
        "VPNType": "VPN",
        "VPNSubType": "com.jkcoxson.LocalDevVPN",
    }
    for key, value in expected_profile.items():
        if profile_payload.get(key) != value:
            raise SystemExit(f"VPN profile mismatch: {key}")
    expected_provider = {
        "RemoteAddress": "TreeNB Local Network Tunnel",
        "ProviderBundleIdentifier": "com.jkcoxson.LocalDevVPN.TunnelProv",
        "ProviderType": "packet-tunnel",
    }
    provider = profile_payload.get("VPN")
    if not isinstance(provider, dict):
        raise SystemExit("VPN profile is missing the VPN dictionary")
    for key, value in expected_provider.items():
        if provider.get(key) != value:
            raise SystemExit(f"VPN provider mismatch: {key}")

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

    dist = ROOT / ("qoder-dist" if args.qoder_fallback else "dist")
    if dist.exists():
        shutil.rmtree(dist)
    (dist / "downloads").mkdir(parents=True)
    (dist / "updates").mkdir()

    index = (ROOT / "index.html").read_text(encoding="utf-8")
    if args.qoder_fallback:
        canonical = "https://treenb.idoer.help"
        for candidate in candidates:
            index = index.replace(
                f"downloads/{candidate.name}",
                f"{canonical}/downloads/{candidate.name}",
            )
        index = index.replace(
            f"base + 'downloads/{ipa.name}'",
            f"'{canonical}/downloads/{ipa.name}'",
        )
        index = index.replace(
            f'href="downloads/{ipa.name}"',
            f'href="{canonical}/downloads/{ipa.name}"',
        )
        index = index.replace(
            "base + 'install-v148.txt'", f"'{canonical}/install-v148.txt'"
        )
        index = index.replace(
            f"base + '{ENGINE_NAME}'", f"'{canonical}/{ENGINE_NAME}'"
        )
    (dist / "index.html").write_text(index, encoding="utf-8")
    shutil.copytree(ROOT / "assets", dist / "assets")
    shutil.copytree(ROOT / "help", dist / "help")
    (dist / "CNAME").write_text("TreeNB.idoer.help\n", encoding="utf-8")
    (dist / ".nojekyll").write_text("", encoding="utf-8")
    shutil.copy2(ROOT / "bootstrap/install-v146.txt", dist / "install-v146.txt")
    shutil.copy2(ROOT / "bootstrap/install-v148.txt", dist / "install-v148.txt")
    if not args.qoder_fallback:
        shutil.copy2(ipa, dist / "downloads" / ipa.name)
        for candidate_path in candidates:
            shutil.copy2(candidate_path, dist / "downloads" / candidate_path.name)
        shutil.copy2(engine, dist / ENGINE_NAME)
    shutil.copy2(profile, dist / VPN_PROFILE_NAME)
    for source in (ROOT / "updates").glob("*.json"):
        shutil.copy2(source, dist / "updates" / source.name)

    (dist / "_headers").write_text(
        "/downloads/*\n  Cache-Control: public, max-age=31536000, immutable\n"
        f"/{ENGINE_NAME}\n  Cache-Control: public, max-age=31536000, immutable\n"
        f"/{VPN_PROFILE_NAME}\n  Cache-Control: no-cache\n"
        "/assets/treenb-avatar-202611301800.mp4\n  Cache-Control: public, max-age=31536000, immutable\n"
        "/assets/treenb-avatar-poster-202611301800.png\n  Cache-Control: public, max-age=31536000, immutable\n"
        "/assets/social-card-202611301800.png\n  Cache-Control: public, max-age=86400\n"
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
