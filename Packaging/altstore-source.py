"""Generate KodaCloud's source from published releases and their actual IPAs.

Usage: python3 -I Packaging/altstore-source.py releases.json site/source.json
Input: release array, or paginated arrays from gh api --paginate --slurp.
Drafts stay private; explicitly published prereleases are included for phone testing.
"""
import hashlib
import json
import plistlib
import re
import sys
import urllib.request
import zipfile
from io import BytesIO
from pathlib import Path

TEMPLATE = Path(__file__).with_name("altstore-source.json")
INFO_PLIST = re.compile(r"^Payload/[^/]+\.app/Info\.plist$")
ASSET_PREFIX = "https://github.com/hydraedits/KodaCloud/releases/download/"


def download(url):
    with urllib.request.urlopen(url, timeout=120) as response:
        return response.read()


def version_key(value):
    if not isinstance(value, str) or not re.fullmatch(r"\d+(?:\.\d+)*", value):
        raise ValueError(f"Unsupported version/build number: {value!r}")
    parts = tuple(int(p) for p in value.split("."))
    return parts + (0,) * max(0, 4 - len(parts))


def generate(releases, read_asset=download):
    source = json.loads(TEMPLATE.read_text(encoding="utf-8"))
    app = source["apps"][0]
    if releases and isinstance(releases[0], list):
        releases = [release for page in releases for release in page]
    candidates, seen = [], set()
    for release in releases:
        if release["draft"]:
            continue
        assets = [a for a in release["assets"] if a["name"] == "Koda.ipa"]
        if not assets:
            continue
        if len(assets) != 1:
            raise ValueError("Release has multiple Koda.ipa assets")
        asset = assets[0]
        url = asset["browser_download_url"]
        if not url.startswith(ASSET_PREFIX):
            raise ValueError("IPA must be a KodaCloud GitHub release asset")
        data = read_asset(url)
        if len(data) != asset["size"]:
            raise ValueError(f"{release['tag_name']}: IPA size mismatch")
        digest = asset.get("digest")
        if digest and digest != "sha256:" + hashlib.sha256(data).hexdigest():
            raise ValueError(f"{release['tag_name']}: IPA checksum mismatch")
        with zipfile.ZipFile(BytesIO(data)) as ipa:
            names = [n for n in ipa.namelist() if INFO_PLIST.fullmatch(n)]
            if len(names) != 1:
                raise ValueError("IPA must contain exactly one main app Info.plist")
            info = plistlib.loads(ipa.read(names[0]))
        if info.get("CFBundleIdentifier") != app["bundleIdentifier"]:
            raise ValueError(f"{release['tag_name']}: incompatible bundle identifier")
        if info.get("CFBundleSupportedPlatforms") != ["iPhoneOS"]:
            raise ValueError(f"{release['tag_name']}: not a device iPhone IPA")
        version, build = info["CFBundleShortVersionString"], info["CFBundleVersion"]
        key = (version_key(version), version_key(build))
        if key in seen:
            raise ValueError(f"Duplicate version/build: {version} ({build})")
        seen.add(key)
        entry = {
            "version": version,
            "buildVersion": build,
            "date": release["published_at"],
            "localizedDescription": (release.get("body") or release.get("name") or "").strip(),
            "downloadURL": url,
            "size": len(data),
            "minOSVersion": info["MinimumOSVersion"],
        }
        privacy = {k: v for k, v in sorted(info.items()) if k.endswith("UsageDescription")}
        candidates.append((key, entry, privacy))
    if not candidates:
        source["apps"] = []
        return source
    # Editing an older release must not offer it as a downgrade.
    candidates.sort(key=lambda c: c[0], reverse=True)
    app["versions"] = [c[1] for c in candidates]
    app["appPermissions"]["privacy"] = candidates[0][2]
    return source


def main(releases_path, out_path):
    source = generate(json.loads(Path(releases_path).read_text(encoding="utf-8")))
    out = Path(out_path)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(source, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    versions = source["apps"][0]["versions"] if source["apps"] else []
    print(f"Wrote {len(versions)} KodaCloud versions to {out}")


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
