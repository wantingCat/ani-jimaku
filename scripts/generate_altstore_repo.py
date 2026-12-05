#!/usr/bin/env python3
"""
Generates or updates an AltStore Classic & SideStore compatible `source.json`
file pointing to the published GitHub Release `Kyomi.ipa`.
"""

import datetime
import hashlib
import json
import os
import sys


def sha256_file(path: str) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while True:
            chunk = f.read(1024 * 1024)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


def main() -> None:
    if len(sys.argv) != 6:
        print(
            "Usage: generate_altstore_repo.py <ipa_path> <version> <build_num> <download_url> <output_json>",
            file=sys.stderr,
        )
        sys.exit(1)

    ipa_path, version, build_num, download_url, output_json = sys.argv[1:6]
    size_bytes = os.path.getsize(ipa_path)
    digest = sha256_file(ipa_path)
    today = datetime.date.today().isoformat()

    repo_slug = os.environ.get("GITHUB_REPOSITORY", "wantingCat/kyomi-mobile")
    icon_url = f"https://raw.githubusercontent.com/{repo_slug}/main/ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-1024x1024%401x.png"

    existing_versions = []
    if os.path.isfile(output_json):
        try:
            with open(output_json, "r", encoding="utf-8") as f:
                prev = json.load(f)
            apps = prev.get("apps", [])
            if apps and isinstance(apps[0].get("versions"), list):
                for v in apps[0]["versions"]:
                    if v.get("version") == version:
                        continue
                    if isinstance(v.get("downloadURL"), str):
                        v["downloadURL"] = v["downloadURL"].replace(
                            "wantingCat/ani-jimaku", repo_slug
                        )
                    existing_versions.append(v)
        except Exception:
            existing_versions = []

    new_version_entry = {
        "version": version,
        "buildVersion": str(build_num),
        "date": today,
        "localizedDescription": f"Kyomi v{version} — Cinema-grade Japanese subtitles, 1-tap Auto-Retime, Wi-Fi transfer, and Yomitan dictionary popups.",
        "downloadURL": download_url,
        "size": size_bytes,
        "sha256": digest,
        "minOSVersion": "15.0",
        "appPermissions": {
            "entitlements": [],
            "privacy": {
                "NSLocalNetworkUsageDescription": "Hosts a local Wi-Fi transfer page so you can drag and drop anime MKVs, subtitles, and Yomitan dictionaries from your PC browser."
            },
        },
    }

    versions = [new_version_entry] + existing_versions[:14]

    source_doc = {
        "name": "Kyomi (興味) Official Repo",
        "identifier": "com.kyomi.repo",
        "subtitle": "Anime immersion player with Yomitan popups for iPad & iPhone",
        "description": "Official AltStore & SideStore repository for Kyomi (興味) — watch MKV anime with Crunchyroll-scale Japanese subtitles, 1-tap subtitle auto-retiming, Wi-Fi browser drag-and-drop, and Yomitan dictionary popups.",
        "iconURL": icon_url,
        "website": f"https://github.com/{repo_slug}",
        "tintColor": "7B93FF",
        "featuredApps": ["com.kyomi.kyomi"],
        "apps": [
            {
                "name": "Kyomi",
                "bundleIdentifier": "com.kyomi.kyomi",
                "developerName": repo_slug.split("/")[0],
                "version": version,
                "versionDate": today,
                "versionDescription": new_version_entry["localizedDescription"],
                "downloadURL": download_url,
                "localizedDescription": (
                    "Kyomi (興味) is a dark-first anime immersion video player for iPad and iPhone.\n\n"
                    "• Hardware-accelerated MKV / 10-bit HEVC / FLAC playback (libmpv)\n"
                    "• Crunchyroll/Netflix-grade large Japanese subtitles with broadcast furigana\n"
                    "• Tap any word to auto-pause and open a Yomitan popup (Jitendex, pitch accent, frequency, kanji)\n"
                    "• 1-Tap Auto-Retime out-of-sync Japanese subtitles against embedded English tracks\n"
                    "• Built-in Wi-Fi browser drag-and-drop transfer"
                ),
                "iconURL": icon_url,
                "tintColor": "7B93FF",
                "category": "utilities",
                "size": size_bytes,
                "sha256": digest,
                "minOSVersion": "15.0",
                "appPermissions": new_version_entry["appPermissions"],
                "versions": versions,
            }
        ],
        "news": [],
    }

    os.makedirs(os.path.dirname(os.path.abspath(output_json)), exist_ok=True)
    with open(output_json, "w", encoding="utf-8") as f:
        json.dump(source_doc, f, indent=2, ensure_ascii=False)
    print(f"Generated {output_json} for Kyomi v{version} ({size_bytes} bytes)")


if __name__ == "__main__":
    main()
