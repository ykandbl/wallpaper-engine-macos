#!/usr/bin/env python3
"""Run the app's scene diagnostics in an isolated renderer, once per scene and mode."""
import argparse
import collections
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
MODES = ("energy", "exact")
FATAL = {"timeout", "crash", "invalid", "incomplete", "probeError"}
SCHEMA = 1


def identifier(folder):
    name = folder.name
    if name.isascii() and name.isdigit() and len(name) <= 20:
        return name
    return "local-" + hashlib.sha256(os.fsencode(name)).hexdigest()[:16]


def projects(library):
    selected, invalid = {}, []
    for folder in sorted(library.iterdir()):
        if folder.name.startswith(".") or folder.is_symlink() or not folder.is_dir():
            continue
        path = folder / "project.json"
        if not path.exists():
            continue
        key = identifier(folder)
        try:
            if path.is_symlink():
                raise ValueError("linked configuration")
            data = path.read_bytes()
            project = json.loads(data)
            if not isinstance(project, dict) or not isinstance(project.get("type"), str):
                raise ValueError("no project type")
            if project["type"].strip().lower() != "scene":
                continue
            digest = hashlib.sha256(data)
            for part in ("scene.pkg", "scene.json"):
                item = folder / part
                if item.is_symlink():
                    raise ValueError("linked scene")
                if item.is_file():
                    with item.open("rb") as stream:
                        for block in iter(lambda: stream.read(1024 * 1024), b""):
                            digest.update(block)
            selected[key] = (folder, digest.hexdigest())
        except (OSError, ValueError, RecursionError):
            invalid.append(key)
    return selected, invalid


def render(binary, folder, mode, options):
    # A separate process and fake home per run contain a stuck script or GPU failure.
    with tempfile.TemporaryDirectory(prefix="scene-home-") as temp:
        result = Path(temp) / "result.json"
        env = dict(os.environ, HOME=temp, CFFIXED_USER_HOME=temp, TMPDIR=temp + "/",
                   SWIFT_DETERMINISTIC_HASHING="1")
        cmd = [binary, folder, options.assets, mode, str(options.frames), result,
               "-ApplePersistenceIgnoreState", "YES", "-audioMockSpectrum"]
        try:
            run = subprocess.run(cmd, env=env, cwd=temp, stdin=subprocess.DEVNULL,
                                 stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                                 timeout=options.timeout)
            if run.returncode:
                status = "crash" if run.returncode < 0 else "probeError"
            else:
                item = json.loads(result.read_bytes())
                if (item["status"] in {"ok", "noFrame", "loadFailed", "incomplete"}
                        and isinstance(item["frames"], int)
                        and isinstance(item["truncated"], bool)
                        and isinstance(item["signals"], list)
                        and all(i["kind"] in {"error", "warning", "audio"}
                                and isinstance(i["context"], str) for i in item["signals"])):
                    return item
                status = "invalid"
        except subprocess.TimeoutExpired:
            status = "timeout"
        except (OSError, ValueError, KeyError, TypeError):
            status = "invalid"
        return dict(status=status, frames=0, signals=[], truncated=False)


def events(row):
    signals = {(i["kind"], i["context"]) for i in row["signals"]}
    if row["status"] != "ok":
        signals.add(("run", row["status"]))
    return signals


def compare(rows, old):
    def index(items):
        return {(x["id"], x["mode"]): x for x in items}
    current, previous = index(rows), index(old)
    delta = collections.defaultdict(list)
    for key in sorted(set(current) | set(previous)):
        name = "/".join(key)
        if key not in current:
            delta["missing"].append(name)
            continue
        if key not in previous:
            delta["newScene"].append(name)
            continue
        before, now = previous[key], current[key]
        if before["input"] != now["input"]:
            delta["changedScene"].append(name)
            continue
        if before["truncated"] or now["truncated"] or before["status"] in FATAL or now["status"] in FATAL:
            delta["incomplete"].append(name)
            continue
        for kind, description in sorted(events(now) - events(before)):
            delta["added"].append([name, kind, description])
        for kind, description in sorted(events(before) - events(now)):
            delta["resolved"].append([name, kind, description])
    return dict(delta)


def summarize(rows):
    counts = collections.Counter()
    groups = collections.defaultdict(set)
    for row in rows:
        groups[row["id"]].update(kind for kind, _ in events(row))
        if row["status"] in FATAL or row["truncated"]:
            groups[row["id"]].add("incomplete")
    for kinds in groups.values():
        if not kinds:
            counts["clean"] += 1
        for kind in kinds:
            counts[kind] += 1
    return dict(counts)


def check(args, binary, old):
    selected, invalid = projects(args.library)
    rows = []
    for key, (folder, digest) in selected.items():
        for mode in MODES:
            row = render(binary, folder, mode, args)
            row.update(id=key, mode=mode, input=digest)
            rows.append(row)
            print(key, mode, row["status"], row["frames"], len(row["signals"]), flush=True)
    changes = compare(rows, old["runs"]) if old is not None else {}
    counts = summarize(rows)
    report = dict(schema=SCHEMA, frames=args.frames, modes=list(MODES), scenes=len(selected),
                  issuesByScene=counts, invalidProjects=invalid, runs=rows, changes=changes)
    lines = [f"Scenes: {len(selected)} | runs: {len(rows)} | frames requested: {args.frames}",
             "Scenes per category (can overlap): " + json.dumps(counts, sort_keys=True),
             "Malformed projects: " + str(len(invalid)), "Synthetic audio; no visual reference comparison."]
    for key, values in sorted(changes.items()):
        lines.append(f"{key}: {len(values)}")
        for value in values:
            lines.append("  " + (value if isinstance(value, str) else " | ".join(value)))
    (args.out / "report.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
    (args.out / "summary.txt").write_text("\n".join(lines) + "\n")
    print("\n".join(lines))
    if (not rows or invalid or counts.get("incomplete") or changes.get("missing")
            or changes.get("incomplete") or changes.get("changedScene")):
        return 2
    if old is None:
        return int(bool(counts.get("error") or counts.get("run")))
    if any(event[1] in ("error", "run") for event in changes.get("added", [])):
        return 1
    new = set(changes.get("newScene", []))
    return int(any(row["id"] + "/" + row["mode"] in new and
                   any(k in ("error", "run") for k, _ in events(row)) for row in rows))


def main():
    p = argparse.ArgumentParser(description=__doc__)
    default = Path.home() / "Library/Application Support/org.openwallpaperengine.mac/Wallpapers"
    p.add_argument("--library", type=Path, default=default)
    p.add_argument("--assets", type=Path, required=True, help="Shared Windows assets directory")
    p.add_argument("--helpers", type=Path, default=Path("/Applications/Wallpaper Engine.app/Contents/Helpers"))
    p.add_argument("--frames", type=int, default=60)
    p.add_argument("--timeout", type=int, default=120, help="Seconds per scene per mode")
    p.add_argument("--out", type=Path, required=True, help="New output directory outside the library")
    p.add_argument("--baseline", type=Path, help="Earlier report.json from the same probe settings")
    p.add_argument("--probe", type=Path, help="Reuse a trusted, already built scene-check executable")
    args = p.parse_args()
    if args.frames < 1 or args.timeout < 1:
        p.error("frames and timeout must be positive")
    for key in ("assets", "library", "out", "helpers"):
        setattr(args, key, getattr(args, key).expanduser().resolve())
    if not args.assets.is_dir() or not args.library.is_dir():
        p.error("missing assets or library directory")
    for root in (args.assets, args.library):
        if root == args.out or root in args.out.parents:
            p.error("output directory must be outside the library and assets")
    if args.out.exists():
        p.error("output already exists; choose a new directory")
    old = None
    if args.baseline:
        old = json.loads(args.baseline.read_bytes())
        if (old.get("schema") != SCHEMA or old.get("frames") != args.frames
                or old.get("modes") != list(MODES) or not old.get("runs")):
            p.error("incompatible baseline")
    if not args.probe and not all((args.helpers / t).is_file() for t in ("glslangValidator", "spirv-cross")):
        p.error("missing shader helpers")
    args.out.mkdir(parents=True, mode=0o700)
    with tempfile.TemporaryDirectory(prefix="scene-build-") as tmp:
        if args.probe:
            binary = args.probe.expanduser().resolve()
        else:
            cmd = ["bash", HERE / "scene-check/build.sh", HERE.parent, tmp, args.helpers]
            with (args.out / "build.log").open("wb") as log:
                if subprocess.run(cmd, stdout=log, stderr=subprocess.STDOUT).returncode:
                    p.error("probe build failed; see build.log")
            binary = Path(tmp) / "build/Build/Products/Release/Wallpaper Engine.app/Contents/MacOS/Wallpaper Engine"
        if not binary.is_file() or not os.access(binary, os.X_OK):
            p.error("missing executable probe")
        return check(args, binary, old)


if __name__ == "__main__":
    sys.exit(main())
