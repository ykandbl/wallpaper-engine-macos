#!/usr/bin/env python3
"""Generate a single, signed stable GitHub Release feed. Never uploads files."""
import argparse
import datetime as dt
import email.utils
import os
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile
import xml.etree.ElementTree as ET
import zipfile

ROOT = Path(__file__).resolve().parents[1]
BASE = "https://github.com/ykandbl/wallpaper-engine-macos/releases"
NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"
ET.register_namespace("sparkle", NS)
S = "{" + NS + "}"
BUNDLE = "org.openwallpaperengine.mac"


def check(condition, reason):
    if not condition:
        raise SystemExit(reason)


def make_feed(info, archive, url, notes, signature):
    rss = ET.Element("rss", version="2.0")
    channel = ET.SubElement(rss, "channel")
    ET.SubElement(channel, "title").text = "Wallpaper Engine"
    ET.SubElement(channel, S + "bundleIdentifier").text = info["CFBundleIdentifier"]
    item = ET.SubElement(channel, "item")
    version = info["CFBundleShortVersionString"]
    ET.SubElement(item, "title").text = f"Wallpaper Engine {version}"
    ET.SubElement(item, "pubDate").text = email.utils.format_datetime(dt.datetime.now(dt.timezone.utc))
    ET.SubElement(item, "description", {S + "format": "plain-text"}).text = notes
    ET.SubElement(item, S + "version").text = info["CFBundleVersion"]
    ET.SubElement(item, S + "shortVersionString").text = version
    ET.SubElement(item, S + "minimumSystemVersion").text = info["LSMinimumSystemVersion"]
    ET.SubElement(item, "enclosure", {
        "url": url, "length": str(archive.stat().st_size),
        "type": "application/octet-stream", S + "edSignature": signature,
    })
    return ET.tostring(rss, encoding="utf-8", xml_declaration=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--account", help="Sparkle signing account in the macOS login Keychain")
    source.add_argument("--key-file", type=Path)
    parser.add_argument("--sign-tool", type=Path, required=True)
    parser.add_argument("--notes", type=Path, required=True)
    parser.add_argument("--previous-build", type=int, required=True)
    args = parser.parse_args()
    archive = args.archive.resolve(strict=True)
    if args.key_file is not None:
        key = args.key_file.resolve(strict=True)
        check(ROOT not in key.parents and archive.parent not in key.parents, "Keep the signing key outside the repo and distribution folder.")
        check(key.is_file() and not key.stat().st_mode & 0o077, "The key must be readable by its owner only.")
        credentials = ["--ed-key-file", key]
    else:
        check(args.account.strip(), "Missing Keychain account.")
        credentials = ["--account", args.account]
    with zipfile.ZipFile(archive) as z:
        info = plistlib.loads(z.read("Wallpaper Engine.app/Contents/Info.plist"))
        check(z.testzip() is None, "Invalid ZIP.")
    version, build = info["CFBundleShortVersionString"], info["CFBundleVersion"]
    check(re.fullmatch(r"\d+\.\d+\.\d+", version) and build.isdecimal(), "Expected a stable version and integer build.")
    check(int(build) > args.previous_build >= 0, "Build number must increase.")
    check(archive.name == f"Wallpaper-Engine-{version}-arm64.zip", "Unexpected release filename.")
    check(info["CFBundleIdentifier"] == BUNDLE and info["SUFeedURL"] == BASE + "/latest/download/appcast.xml",
          "Archive does not belong to this release channel.")
    check(all(info.get(k) is True for k in ("SURequireSignedFeed", "SURequireFeedBundleIdentifier",
                                           "SUVerifyUpdateBeforeExtraction")), "Update verification is not enabled.")
    check(info["SUPublicEDKey"] == plistlib.loads((ROOT / "Wallpaper-Engine-for-macOS-Info.plist").read_bytes())["SUPublicEDKey"],
          "Archive public key differs from the project.")
    notes = args.notes.read_text(encoding="utf-8").strip()
    check(notes, "Empty release notes.")
    output = archive.with_name("appcast.xml")
    check(not output.exists() and not output.is_symlink(), "Refusing to replace an existing feed.")
    tool = [args.sign_tool.resolve(strict=True), *credentials]
    with tempfile.TemporaryDirectory(dir=archive.parent) as tmp:
        temp = Path(tmp)
        subprocess.run(["/usr/bin/ditto", "-x", "-k", archive, temp / "check"], check=True)
        app = temp / "check" / "Wallpaper Engine.app"
        subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", app], check=True)
        signature = subprocess.check_output(tool + ["-p", archive], text=True).strip()
        subprocess.run(tool + ["--verify", archive, signature], check=True)
        # Verify with the public key actually shipped to users, not only the CLI key.
        verify = temp / "Verify.swift"
        verify.write_text("""
import Foundation
import CryptoKit
let args = CommandLine.arguments
guard let key = Data(base64Encoded: args[1]), let sig = Data(base64Encoded: args[2]) else { exit(2) }
let verifier = try Curve25519.Signing.PublicKey(rawRepresentation: key)
let archive = try Data(contentsOf: URL(fileURLWithPath: args[3]), options: .mappedIfSafe)
guard verifier.isValidSignature(sig, for: archive) else { exit(3) }
""")
        subprocess.run(["/usr/bin/xcrun", "swift", verify, info["SUPublicEDKey"], signature, archive], check=True)
        url = f"{BASE}/download/v{version}/{archive.name}"
        feed = temp / "appcast.xml"
        feed.write_bytes(make_feed(info, archive, url, notes, signature))
        subprocess.run(tool + [feed], check=True)
        subprocess.run(tool + ["--verify", feed], check=True)
        ET.parse(feed)
        os.link(feed, output)
    print(f"Signed {output.name} and {archive.name} (build {build}) for {url}")


if __name__ == "__main__":
    main()
