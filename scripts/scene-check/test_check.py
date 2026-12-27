"""Runner regression tests; no Metal or installed wallpapers needed."""
import importlib.util
import json
from pathlib import Path
from types import SimpleNamespace
from tempfile import TemporaryDirectory
from unittest import TestCase, main, mock
import subprocess

name = Path(__file__).resolve().parent.parent / "check-scenes.py"
spec = importlib.util.spec_from_file_location("scenecheck", name)
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)


def sample(*signals, mode="energy", status="ok", digest="v1"):
    return dict(id="12", mode=mode, input=digest, truncated=False, status=status, frames=30,
                signals=[dict(kind=k, context=msg) for k, msg in signals])


class SceneCheckTests(TestCase):
    def test_only_scene_not_video_image_or_broken(self):
        with TemporaryDirectory() as tmp:
            library = Path(tmp)
            for i, kind in enumerate(["Scene", "VIDEO", "image", "web", None]):
                folder = library / str(i)
                folder.mkdir()
                (folder / "project.json").write_text(json.dumps({"type": kind}))
            selected, invalid = check.projects(library)
            self.assertEqual(list(selected), ["0"])
            self.assertEqual(invalid, ["4"])

    def test_compare_by_layer_mode_and_kind(self):
        old = [sample(("error", "scriptTick · layer #1")), sample(mode="exact")]
        new = [sample(("warning", "textureInput · layer #2")), sample(("error", "scriptTick · layer #2"), mode="exact")]
        delta = check.compare(new, old)
        self.assertEqual(len(delta["added"]), 2)
        self.assertEqual(delta["resolved"], [["12/energy", "error", "scriptTick · layer #1"]])
        self.assertEqual(check.summarize(new), {"error": 1, "warning": 1})
        self.assertEqual(check.compare(old, old), {})

    def test_bad_runs_never_count_as_fixes(self):
        old = [sample(("error", "scriptTick"))]
        for status in ["timeout", "incomplete", "crash", "probeError", "invalid"]:
            self.assertEqual(check.compare([sample(status=status)], old), {"incomplete": ["12/energy"]})
        self.assertEqual(check.compare([sample(digest="v2")], old), {"changedScene": ["12/energy"]})
        self.assertEqual(check.compare([], old), {"missing": ["12/energy"]})
        truncated = sample()
        truncated["truncated"] = True
        self.assertEqual(check.compare([truncated], old), {"incomplete": ["12/energy"]})

    def test_empty_or_unreadable_result_is_not_success(self):
        options = SimpleNamespace(assets=Path("."), frames=30, timeout=1)
        for outcome, status in [(subprocess.CompletedProcess([], 0), "invalid"),
                                (subprocess.CompletedProcess([], -9), "crash"),
                                (subprocess.TimeoutExpired([], 1), "timeout")]:
            with mock.patch.object(check.subprocess, "run", side_effect=[outcome]):
                row = check.render(Path("fake"), Path("."), "energy", options)
                self.assertEqual(row["status"], status)

    def test_gate_ignores_only_known_failures_and_new_warnings(self):
        with TemporaryDirectory() as tmp:
            options = SimpleNamespace(library=Path(tmp), out=Path(tmp), frames=30)
            bad = sample(("error", "scriptTick"))
            old = {"runs": [bad, sample(("error", "scriptTick"), mode="exact")]}
            for current, code in [(bad, 0), (sample(("error", "new")), 1),
                                  (sample(("warning", "fallback")), 0), (sample(status="timeout"), 2)]:
                with mock.patch.object(check, "projects", return_value=({"12": (Path(tmp), "v1")}, [])), \
                     mock.patch.object(check, "render", side_effect=lambda *args: dict(current)):
                    self.assertEqual(check.check(options, Path("probe"), old), code)


if __name__ == "__main__":
    main()
