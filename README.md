<p align="center"><img src="docs/horizon.svg" width="100%" alt="Wallpaper Engine for macOS"></p>

<p align="center">
  <strong>English</strong> &nbsp;·&nbsp; <a href="README.zh-CN.md">简体中文</a> &nbsp;·&nbsp; <a href="README.ja.md">日本語</a>
</p>

<h1 align="center">Wallpaper Engine for macOS</h1>
<p align="center">Run original Wallpaper Engine scene wallpapers on your Mac with native Metal rendering.</p>
<a id="demos"></a>
<table>
  <tr>
    <td align="center" width="33%">
      <a href="docs/demos/particles.gif"><img src="docs/demos/particles.gif" width="352" alt="Rain falls in front of the hydrangeas as leaves drift past."></a><br>
      <strong>Rain particles</strong><br>
      <sub><a href="https://steamcommunity.com/sharedfiles/filedetails/?id=3330774573">Summer Rain</a> · 夜莺Night<br>art: TrNyteal</sub>
    </td>
    <td align="center" width="33%">
      <a href="docs/demos/cursor-trail.gif"><img src="docs/demos/cursor-trail.gif" width="352" alt="Blue particles follow the pointer in a figure eight and fade between the bookshelves."></a><br>
      <strong>Cursor trail</strong><br>
      <sub>Library<br><a href="https://www.pixiv.net/artworks/93261557">art: Rable</a></sub>
    </td>
    <td align="center" width="33%">
      <a href="docs/demos/audio-reactive.gif"><img src="docs/demos/audio-reactive.gif" width="352" alt="White spectrum bars pulse over green water to the music in Lonely Cat."></a><br>
      <strong>Audio spectrum</strong><br>
      <sub><a href="https://steamcommunity.com/sharedfiles/filedetails/?id=3299228616">Lonely Cat</a><br>sorrow · luskos</sub>
    </td>
  </tr>
</table>
<p align="center"><sub>Three scene wallpapers captured directly from the Metal renderer on an Apple M4. The cursor path is replayed. The bars follow the scene’s own soundtrack; the GIFs are silent.</sub></p>

<p align="center"><kbd>macOS 13+</kbd> &nbsp; <kbd>Swift</kbd> &nbsp; <kbd>Metal</kbd> &nbsp; <kbd>Core Audio</kbd> &nbsp; <kbd>JavaScriptCore</kbd> &nbsp; <a href="LICENSE"><kbd>GPL v3</kbd></a></p>
<p align="center">
  <a href="#demos">Scene demos</a> &nbsp;·&nbsp; <a href="#features">Renderer</a> &nbsp;·&nbsp; <a href="#start">Run a scene</a> &nbsp;·&nbsp; <a href="#assets">Windows assets</a> &nbsp;·&nbsp; <a href="#dev">Build &amp; test</a> &nbsp;·&nbsp; <a href="#credits">Credits</a>
</p>

## What we built

Wallpaper Engine for macOS is an **unofficial, open-source Mac port of Wallpaper Engine’s scene rendering pipeline**. Bring your existing Windows wallpaper projects, including scenes you’ve downloaded from Steam Workshop. Our Swift and Metal renderer reads `scene.pkg` or an unpacked `scene.json` directly, so the scene stays interactive without a video recording. Most Windows scene wallpapers we've tested now render in real time on macOS.

Move the pointer across a scene that supports it and particles trail behind the cursor while the foreground shifts against the background. Play music and a spectrum display can follow the sound coming from your Mac. The wallpaper defines these interactions. The renderer supplies pointer coordinates, audio data and timing on each frame.

The same library also supports [video, still image and web wallpapers](#other-wallpapers).

<a id="features"></a>
## Inside the renderer

| Feature | What happens on your Mac |
| :--- | :--- |
| **Particle simulation** | Emit, move, spin and fade particles, including child systems, vortices and trails. Adjust count, size, lifetime and speed in the wallpaper preview panel. |
| **Cursor trails & parallax** | Map the pointer to scene coordinates. New particles spawn near the cursor while older ones drift and fade. Layers at different depths shift by different amounts. |
| **System audio capture & visualization** | Capture system output through Core Audio. An FFT produces 16-, 32- and 64-band spectra that shaders and scripts can use to animate bars, lights and other effects. |
| **Materials & multi-pass effects** | Load textures, materials and layers, translate GLSL through SPIR-V to Metal, and composite the passes in scene order. |
| **Scene scripts & controls** | Run scripts in JavaScriptCore to update text and layer properties. Adjust the colors, toggles and sliders the author exposes. |

Explore the code: [scene loading](Wallpaper%20Engine%20for%20macOS/Services/Scene/SceneLoader.swift) → [render loop](Wallpaper%20Engine%20for%20macOS/Services/Scene/SceneRenderer.swift) · [particle simulation](Wallpaper%20Engine%20for%20macOS/Services/Scene/Particles/WEParticleSimulator.swift) · [audio analysis](Wallpaper%20Engine%20for%20macOS/Services/Scene/Audio/WEAudioSpectrumComputation.swift).

<a id="start"></a>
## Run your first scene

1. **Prepare the renderer.** Install the [shader tools](#tools) below. Open `Wallpaper Engine for macOS.xcodeproj` in the full Xcode app, select **Wallpaper Engine for macOS → My Mac**, and press <kbd>⌘</kbd> <kbd>R</kbd>.
2. **Bring a scene to your Mac.** Copy the complete wallpaper project folder. If the scene uses shared materials or shaders, [set up Windows `assets`](#assets) first.
3. **Import the project.** Choose **File → Import → Wallpaper from Folder** (<kbd>⌘</kbd> <kbd>I</kbd>), select the folder directly containing `project.json`, then pick the scene in your library. Scenes can run scripts, so choose projects you trust.
4. **Try the interactions.** Enable cursor effects if the author provides a switch, then move your pointer. For audio-reactive scenes, allow system audio capture when prompted on macOS 14.2+. **Settings → General → Audio visualization input volume** changes the strength of the response without changing speaker volume.

<details>
<summary><strong>Which folder should I select?</strong></summary>

Select `Aurora/`, not `scene.pkg`. In a packaged scene, `scene.json` typically lives inside the package. No extraction or manual edits are needed.

```text
Aurora/
├── project.json
├── scene.pkg
└── preview.jpg
```

```json
{
  "title": "Aurora",
  "type": "scene",
  "file": "scene.json",
  "preview": "preview.jpg"
}
```

</details>

<a id="assets"></a>
## Set up Windows assets for scenes

**Only scenes that reference shared files need this step.** The renderer looks in the wallpaper first, then falls back to the `assets` directory you select.

1. **Locate the original folder on Windows.** In your Steam library, right-click Wallpaper Engine → **Manage → Browse local files**. A typical location is:
   ```text
   C:\Program Files (x86)\Steam\steamapps\common\wallpaper_engine\assets
   ```
   If you use another library drive, follow the folder Steam opens.
2. **Copy the entire `assets` folder** from your own Windows installation to a permanent location on your Mac, such as `~/Pictures/Wallpaper Engine/assets/`. Keep `shaders/`, `materials/`, `effects/` and the rest of the tree intact. This is neither a Workshop item nor Xcode's `Assets.xcassets`. Keep these personal runtime files outside the repository.
3. **Point the Mac app to the copy.** Go to **Settings → General → Scene Renderer → Wallpaper Engine assets → Browse…**. Select `assets` or its immediate parent and click **OK**. The app checks for a readable `shaders/` folder and reloads the current scene.

<a id="tools"></a>
### Install the shader tools

Scenes that use GLSL translation also need [glslang](https://github.com/KhronosGroup/glslang) and [SPIRV-Cross](https://github.com/KhronosGroup/SPIRV-Cross). With Homebrew, install them and check that both commands print a path:

```sh
brew install glslang spirv-cross
command -v glslangValidator
command -v spirv-cross
```

<details>
<summary><strong>Missing textures, a blank scene or a rejected folder?</strong></summary>

- **Folder rejected:** choose the directory containing `shaders/`, not `shaders` itself. Select the folder again if you move it.
- **Only one scene looks incomplete:** check its `scene.pkg` or loose files. Shared assets and individual wallpaper projects are separate.
- **Shader tool not found:** verify the paths above, then restart the app. Keep any external drive containing project files mounted.

</details>

<a id="other-wallpapers"></a>
## Import other wallpaper types

- **Still images:** Choose **File → Import → Import Image File** and open a PNG, JPEG, HEIC, HEIF or WebP file directly. No project file is needed.
- **Video and web wallpapers:** Choose **File → Import → Wallpaper from Folder** and select the project folder containing `project.json`. For video, select the whole folder rather than a standalone `.mp4` file.

None of these three formats require the scene renderer's shader tools or shared Windows `assets`.

<a id="dev"></a>
## Build & test

The deployment target is **macOS 13**. Use full Xcode with the macOS 14.2 SDK or newer. The project uses local signing by default; no development team is required. To build and run the tests from the repository root:

```sh
xcodebuild -project "Wallpaper Engine for macOS.xcodeproj" \
  -scheme "Wallpaper Engine for macOS" -configuration Release \
  -destination 'platform=macOS' -derivedDataPath .build/Xcode build

swift test --package-path WallpaperEngineMacTests
```

The Swift package links to the app sources. Preserve relative symlinks when copying the repository. Default tests use synthetic data; integrations skip when their fixtures are absent. See the [test guide](WallpaperEngineMacTests/README.md) to bring your own scenes.

<a id="credits"></a>
## Development & credits

**Our team** implemented the macOS scene renderer in Swift and Metal, including `scene.pkg` parsing, shader translation, particles and cursor trails, system audio capture and scene scripting. We also added still image wallpapers and playlists, and extended power management policies.

**Application foundations.** We adapted parts of the interface, wallpaper library, project import logic, and video and web playback code from [Haren Chen's macOS wallpaper player](https://github.com/haren724/wallpaper-player-mac), using the version in `MrWindDog/wallpaper-engine-mac`. Thanks to 1ris_W for Chinese localization and Klaus Zhu for the earlier icon design.

These open-source projects informed our scene compatibility work:

- [linux-wallpaperengine](https://github.com/Almamu/linux-wallpaperengine) — textures, particles and the [shared asset workflow](https://github.com/Almamu/linux-wallpaperengine#get-wallpaper-engine-assets).
- [wallpaper-engine-kde-plugin](https://github.com/catsout/wallpaper-engine-kde-plugin) — desktop integration and scene backend organization.
- [wallpaper-scene-renderer](https://github.com/catsout/wallpaper-scene-renderer) — camera, material, shader and rendering behavior.

[Contributors](AUTHORS.md) · [Third-party notices](THIRD_PARTY_NOTICES.md) · [GNU GPL v3](LICENSE)
