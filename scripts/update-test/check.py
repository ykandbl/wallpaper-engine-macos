#!/usr/bin/env python3
"""Test a real Sparkle update between two disposable apps. No release key needed."""
import argparse
import functools
import http.server
import os
from pathlib import Path
import plistlib
import runpy
import subprocess
import tempfile
import threading
import time

HERE = Path(__file__).resolve().parent
make_feed = runpy.run_path(str(HERE.parent / "sign-appcast.py"))["make_feed"]


def require(condition, why):
    if not condition:
        raise RuntimeError(why)


def run_lab(root, sdk, package, server, scenario):
    files = root / "server"
    files.mkdir()
    home = root / "home"
    home.mkdir()
    env = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home))

    def call(*args, cwd=root):
        cmd = [str(a) for a in args]
        output = subprocess.check_output(cmd, cwd=cwd, env=env, text=True)
        print("PASS", *cmd, flush=True)
        return output.strip()

    call("xcrun", "clang", "-fobjc-arc", "-fmodules", "-mmacosx-version-min=13.0",
         "-F", sdk, "-framework", "Sparkle", "-framework", "Cocoa",
         "-Wl,-rpath,@executable_path/../Frameworks", HERE / "Probe.m", "-o", "Probe")
    pub = call("xcrun", "swift", HERE / "TestKey.swift")
    sign = [sdk / "bin/sign_update", "--ed-key-file", root / "signing-private/sparkle-ed25519.key"]
    src = package / "dist/Wallpaper Engine.app/Contents"
    info = plistlib.loads((src / "Info.plist").read_bytes())
    require(pub != info["SUPublicEDKey"], "Expected an ephemeral key")
    info = {k: v for k, v in info.items() if k.startswith("SU")}
    url = f"http://127.0.0.1:{server.server_port}"
    info.update(CFBundleIdentifier="org.openwallpaperengine.lab." + root.name.replace("_", "-"),
                CFBundleExecutable="Probe", CFBundleName="Probe", CFBundlePackageType="APPL",
                LSMinimumSystemVersion="13.0", LSUIElement=True, SUEnableAutomaticChecks=False,
                SUFeedURL=url + "/appcast.xml", SUPublicEDKey=pub,
                NSAppTransportSecurity={"NSAllowsLocalNetworking": True})
    live = root / "installed/Probe.app"

    def make_app(bundle, version):
        info.update(CFBundleVersion=str(version), CFBundleShortVersionString=f"1.0.{version}")
        contents = bundle / "Contents"
        (contents / "MacOS").mkdir(parents=True)
        (contents / "Info.plist").write_bytes(plistlib.dumps(info))
        call("/usr/bin/ditto", src / "Frameworks", contents / "Frameworks")
        call("install", "-m755", "Probe", contents / "MacOS/Probe")
        call("codesign", "--force", "-s", "-", "--options", "runtime",
             "--entitlements", package / "signing.plist", bundle)
        call("codesign", "--verify", "--deep", "--strict", bundle)

    def probe(test):
        log = live.parent / "events.log"
        log.write_text("")
        process = subprocess.run([live / "Contents/MacOS/Probe"], env=env, cwd=root, timeout=60)
        print("probe", test, "exit", process.returncode)
        if test == "good" and process.returncode == 0:
            for _ in range(240):
                if "PASS relaunch" in log.read_text():
                    break
                time.sleep(.1)
        events = log.read_text()
        print(events, flush=True)
        build = plistlib.loads((live / "Contents/Info.plist").read_bytes())["CFBundleVersion"]
        if test == "good":
            expected = ["found 2", "download", "extract", "install", "launched 2", "PASS relaunch"]
            require(process.returncode == 0 and build == "2" and all(k in events.splitlines() for k in expected),
                    "Update or relaunch failed")
        else:
            require(process.returncode == 14 and "rejected" in events and build == "1"
                    and "install" not in events.splitlines(), "Modified payload was not rejected")
            if test == "tamper-feed":
                require("rejected 1000 " in events and "download" not in events.splitlines(), "Invalid feed triggered a download")
            else:
                require("rejected 4005 " in events and "download" in events.splitlines(), "Did not reach archive verification")

    make_app(live, 1)
    make_app(root / "next/Probe.app", 2)
    archive = files / "next.zip"
    call("/usr/bin/zip", "-qry", "-X", archive, "Probe.app", cwd=root / "next")
    signature = call(*sign, "-p", archive)
    feed = files / "appcast.xml"
    feed.write_bytes(make_feed(info, archive, url + "/next.zip", "Local <update> & test", signature))
    call(*sign, feed)
    call(*sign, "--verify", feed)
    if scenario == "tamper-feed":
        feed.write_bytes(feed.read_bytes().replace(b"Wallpaper Engine", b"Wallpaper Enginx", 1))
    elif scenario == "tamper-zip":
        payload = archive.read_bytes()
        archive.write_bytes(payload[:180] + bytes([payload[180] ^ 1]) + payload[181:])
    probe(scenario)
    call("codesign", "--verify", "--deep", "--strict", live)



if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sdk", required=True, type=Path, help="Sparkle 2.11.1 SDK with bin and Sparkle.framework")
    parser.add_argument("--package", required=True, type=Path, help="Output directory of package-release.sh")
    args = parser.parse_args()
    os.umask(0o077)
    # Sparkle's installer service can outlive a rejected payload briefly. A unique
    # host bundle ID per scenario prevents a subsequent test resuming that session.
    for scenario in ("tamper-feed", "tamper-zip", "good"):
        with tempfile.TemporaryDirectory(prefix="sparkle-lab-") as folder:
            root = Path(folder)
            handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=str(root / "server"))
            with http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler) as httpd:
                threading.Thread(target=httpd.serve_forever, daemon=True).start()
                try:
                    run_lab(root, args.sdk.resolve(), args.package.resolve(), httpd, scenario)
                finally:
                    httpd.shutdown()
    print("PASS Sparkle: rejected modified feed and archive; checked, downloaded, extracted, installed and relaunched build 2")
