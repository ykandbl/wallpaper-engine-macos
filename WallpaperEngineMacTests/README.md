# Testing Wallpaper Engine for macOS

Run commands from the [repository root](../README.md) on macOS with full Xcode and Swift tools 5.9 or newer. The package links directly to app files; keep the relative links in `Sources/WallpaperEngineMacSourcesUnderTest` intact.

## Default suite

```sh
swift test --package-path WallpaperEngineMacTests
swift test --package-path WallpaperEngineMacTests --filter SharedAssetTests
```

The tests cover import routing, library models, display policies, script helpers, parsers, math and shader preprocessing. The resource tests create temporary directories, verify local-first lookup, fallback, invalid selections and directory boundaries, then remove them. Tests that require unavailable tools, a GPU or specific external fixtures can report skips.

## Optional local integrations

Install the [shader tools](../README.md#assets) and keep your own materials outside the repository. Set either or both variables for this invocation only:

```sh
OWE_ASSETS="$HOME/Pictures/Wallpaper Engine/assets" \
OWE_SCENES="$HOME/Pictures/Wallpaper Engine/Scenes" \
swift test --package-path WallpaperEngineMacTests
```

- `OWE_ASSETS` points to the directory **containing** `shaders/`, not to the shader directory itself.
- `OWE_SCENES` points to the **parent** of the local project folders. Tests for specific projects expect `<numeric-id>/scene.pkg`. Missing projects are optional; do not rename an unrelated project to satisfy an ID check.

These variables select test inputs, not application preferences. To exercise the app, build the Xcode scheme, import an image, then open a scene using the [setup guide](../README.md#assets). A passing package suite alone does not test the full window and rendering lifecycle.

For regression tests, prefer a minimal generated fixture and an assertion on behavior. Do not commit personal wallpaper folders, shared libraries, or compiler dumps.
