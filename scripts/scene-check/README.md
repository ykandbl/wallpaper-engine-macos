# Scene regression checks

Run on a logged-in Mac with a Metal device, full Xcode, Python 3.9+ and the shader helpers from the installed app. Set ASSETS to your Windows Wallpaper Engine shared assets folder. Use a new output directory every time.

    python3 scripts/check-scenes.py --assets "$ASSETS" --out /tmp/we-before
    # After changing the checkout:
    python3 scripts/check-scenes.py --assets "$ASSETS" --baseline /tmp/we-before/report.json --out /tmp/we-after

--library defaults to the local Wallpaper Engine library. --helpers defaults to the installed app's Contents/Helpers. Use --frames 120 to extend the sample (default: 60) and --timeout 180 for heavy projects (default: 120 seconds per run). Compare runs with the same flags, shared assets and helpers. The runner compiles a disposable host from this checkout, not the installed executable. Only use a trusted checkout and libraries you would open yourself.

Each scene runs in a separate process with a temporary home in energy-saving and pixel-exact modes. It uses project defaults, a synthetic audio spectrum and the app's SceneDiagnostics. No desktop switch, system audio capture, user shortcuts or sound output. The process boundary is for crash isolation, not a security sandbox. Reports use numeric workshop IDs or hashed local folder names. Diagnostic groups are not counts of repeated exceptions.

- summary.txt and report.json show counts by unique scene (categories can overlap), status, frames, issues and baseline changes. Signals are compared per wallpaper, mode, kind and context, not by total count.
- Exit **0**: no new confirmed errors. Review new warnings too. Exit **1**: a new error or load/first-frame failure (without a baseline, any such error). Exit **2**: incomplete or incomparable results, including a crash, timeout, truncation, missing baseline scene, changed project/scene data, invalid project, or build failure. Never replace a baseline automatically on failure.
- Project and scene inputs are hashed; other loose files and shared assets are not. Changed inputs need review. A short run cannot certify visual equivalence, interactions, real audio permissions or effects triggered later. Use frame comparisons and a manual check as well.
- Runner tests: python3 -B scripts/scene-check/test_check.py. Raw application logs are not included in reports.
