# Third-party notices and changes

## Application code and renderer

The application incorporates modified code from `MrWindDog/wallpaper-engine-mac` at revision `9ec9c0c3693b518371a1224f6f222dff958ccd9c`. That revision carried forward [Haren Chen's macOS wallpaper player](https://github.com/haren724/wallpaper-player-mac), including its interface, library, project import, AVFoundation video playback and WebKit support. See [AUTHORS.md](AUTHORS.md) and the source headers for credits. The program retains the [GNU General Public License, version 3](LICENSE).

**Modified May–December 2026; source snapshot prepared 2026-12-24.** The earlier revision contained a placeholder scene view, not a working scene renderer. The Wallpaper Engine for macOS team implemented scene loading, Metal rendering, shader translation, particles, pointer interaction, audio analysis, scripting and scene transitions. It also added still image wallpaper support and playlists, and extended library search and power management.

This source release revises local signing and storage, shared resource selection, JavaScript helpers, shader compatibility, camera math, particle sampling, regression fixtures and documentation. A new Horizon icon and native empty state replace the earlier artwork and fallback media.

## Optional Steam Workshop download tool

The app can download and launch [SteamRE/DepotDownloader 3.4.0](https://github.com/SteamRE/DepotDownloader/releases/tag/DepotDownloader_3.4.0) after confirmation. This separate command-line tool is not included in the app or the repository. Its [source and license](https://github.com/SteamRE/DepotDownloader/tree/DepotDownloader_3.4.0) are available from SteamRE. Workshop content belongs to its respective creators.

## Compatibility references

The following projects informed format interpretation and renderer behavior. Revisions identify the references consulted, not build dependencies. Their repositories and binaries are not vendored here.

| Project | Revision consulted | Area | License information at the reference |
| --- | --- | --- | --- |
| [Almamu/linux-wallpaperengine](https://github.com/Almamu/linux-wallpaperengine) | `a8ce9b6aa14cc10f0396bbb74a16ca12ed3990dc` | Texture formats, particles and scene properties | GPL v3 text |
| [catsout/wallpaper-engine-kde-plugin](https://github.com/catsout/wallpaper-engine-kde-plugin) | `ca50d24388718964ae7e6ab25a438f79a5a74aaa` | Desktop integration and backend organization | GPL v2+ in plugin metadata |
| [catsout/wallpaper-scene-renderer](https://github.com/catsout/wallpaper-scene-renderer) | `476347b292289adfb8e983c5f263a2b77fd69696` | Camera and depth conventions, materials, shader behavior and compositing | Separate backend; GPL v2 text |

The particle noise code uses the simplex and gradient noise work of Stefan Gustavson and Ken Perlin. It preserves the standard Perlin permutation for deterministic sampling.

## External components

- Shader translation invokes [Khronos glslang](https://github.com/KhronosGroup/glslang) and [SPIRV-Cross](https://github.com/KhronosGroup/SPIRV-Cross) as separate command-line programs. Starting with 0.5.4, arm64 distribution builds include static builds of glslang 16.3.0 (GLSL, without optional SPIRV-Tools) and SPIRV-Cross vulkan-sdk-1.4.350.0. Their upstream license texts are under `Contents/Resources/ShaderLicenses` in the app. See [the build script](scripts/build-tools.sh) for exact sources, checksums and options.
- AppKit, SwiftUI, Metal, AVFoundation, WebKit, JavaScriptCore and Core Audio are supplied by Apple platforms.
- Wallpaper Engine is a separate product. This community project does not include its shared resources or Workshop project files. The application license does not cover projects and resources you import.
