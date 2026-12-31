<p align="center"><img src="docs/horizon.svg" width="100%" alt="Wallpaper Engine for macOS"></p>

<p align="center">
  <strong>English</strong> &nbsp;·&nbsp; <a href="README.zh-CN.md">简体中文</a> &nbsp;·&nbsp; <a href="README.ja.md">日本語</a>
</p>

<h1 align="center">Wallpaper Engine for macOS</h1>
<p align="center">Run Wallpaper Engine scene wallpapers on your Mac.</p>
<a id="download"></a>
<p align="center"><a href="https://github.com/ykandbl/wallpaper-engine-macos/releases/latest"><strong>↓ Download for Apple silicon</strong></a> &nbsp;·&nbsp; macOS 13+ &nbsp;·&nbsp; arm64 ZIP</p>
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
<p align="center"><sub>Captured on an Apple M4. The middle demo replays a cursor path. The spectrum on the right follows the wallpaper’s soundtrack.</sub></p>

<p align="center"><kbd>macOS 13+</kbd> &nbsp; <kbd>Swift</kbd> &nbsp; <kbd>Metal</kbd> &nbsp; <kbd>Core Audio</kbd> &nbsp; <kbd>JavaScriptCore</kbd> &nbsp; <a href="LICENSE"><kbd>GPL v3</kbd></a></p>
<p align="center">
  <a href="#demos">Scene demos</a> &nbsp;·&nbsp; <a href="#start">Run a scene</a> &nbsp;·&nbsp; <a href="#assets">Windows assets</a> &nbsp;·&nbsp; <a href="#features">Renderer</a> &nbsp;·&nbsp; <a href="#dev">Build &amp; test</a> &nbsp;·&nbsp; <a href="#credits">Credits</a>
</p>

Wallpaper Engine for macOS is an **unofficial, open-source port of the Windows scene renderer**, built with Swift and Metal. Most Steam Workshop scenes we’ve tried run in real time on the Mac, including scenes with cursor trails, parallax and music visualizers.

The same library also supports [video, still image and web wallpapers](#other-wallpapers).

<a id="start"></a>
## Install and import a wallpaper

1. Download the file ending in `arm64.zip` from the [latest release](https://github.com/ykandbl/wallpaper-engine-macos/releases/latest). Unzip it and drag **Wallpaper Engine** into Applications. The shader tools are included.
2. In **Workshop**, search or paste an item link or ID. Combine resolution, genre and feature filters, or click ⊖ to exclude a tag. Pick a scene or video and click **Download & Apply**.
3. On first use, approve [DepotDownloader](https://github.com/SteamRE/DepotDownloader/releases/tag/DepotDownloader_3.4.0) (about 32 MB from GitHub). Scan the QR code or enter your Steam account name and password. Use an account that owns Wallpaper Engine. The local downloader handles authentication. Select **Remember this account** to reuse the session, or clear it from the account menu.

**Already have the files?** Press <kbd>⌘</kbd> <kbd>I</kbd> and choose the folder containing `project.json`. You can set up [Windows assets](#assets) later.

<details>
<summary>Which folder do I pick? In this example, choose Aurora.</summary>

```text
Aurora/
├── project.json
├── scene.pkg
└── preview.jpg
```

</details>

### Workshop in Terminal

Set `WORKSHOP_ID` to a Workshop ID or Steam item link. Sign in once in **Workshop** and remember the account to download new items.

```sh
we="/Applications/Wallpaper Engine.app/Contents/MacOS/Wallpaper Engine"
"$we" workshop open --days 1
"$we" workshop list --days 7 --include "Audio responsive"
"$we" workshop list --sort recent --page 2
"$we" workshop apply "$WORKSHOP_ID"
"$we" workshop status "$WORKSHOP_ID"
```

The default is **Scene · trending this week**. Use `--days` with trend, or sort by `recent`, `updated`, `subscribed` or `rated`. To play a video, add `--type video`. Commands return JSON. For scenes, `apply` waits for the first frame; `status` reads live diagnostics for the selected item. See `workshop --help` for filters.

<a id="assets"></a>
## When do I need Windows assets?

Some wallpapers use materials and effects from the Windows installation of Wallpaper Engine. If your scene looks right, you can skip this step. If textures or effects are missing, copy the shared files once for all your wallpapers.

1. In your Steam library on Windows, right-click **Wallpaper Engine** and choose **Manage → Browse local files**.
2. Copy the entire `assets` folder to your Mac. A convenient location is `~/Pictures/Wallpaper Engine/assets/`.
3. Click **Browse…** on the welcome screen and choose `assets`. You can change the folder later in **Settings → General → Scene Renderer → Wallpaper Engine assets**.

<details>
<summary>Trouble opening the app or loading a scene?</summary>

- **macOS can’t verify the developer:** This build is ad-hoc signed and hasn’t been notarized by Apple.
- **The app won’t accept the folder:** Check that `assets` contains a `shaders/` folder. If you moved it, select it again.
- **Only one scene has missing textures:** Check that the entire project copied over. If the folder contains `project.json` and `scene.pkg`, import it as is.

</details>

<a id="other-wallpapers"></a>
## Images, videos and web wallpapers

- **Still images:** Choose **File → Import → Import Image File** and open a PNG, JPEG, HEIC, HEIF or WebP file directly. No project file is needed.
- **Video and web wallpapers:** Press <kbd>⌘</kbd> <kbd>I</kbd> and select the project folder containing `project.json`, just as you would for a scene.

<a id="features"></a>
## Interactive scenes

**Script-driven skeletal animation.** SceneScript can animate a character’s hair and clothing in real time. In scenes that support dragging, grab an object with the mouse and watch the animation respond.

**Particles and parallax.** Move the pointer to leave a trail of light or see foreground and background layers shift at different speeds. Each wallpaper defines its own effects. Adjust particle count, size, speed and lifetime in the preview panel.

**Music visualizers.** Play a song and choose a wallpaper with a visualizer. Allow system audio capture when prompted (macOS 14.2+). To change how strongly the bars respond without changing speaker volume, adjust **Settings → General → Audio visualization input volume**.

<a id="tools"></a>
<a id="dev"></a>
<details>
<summary><strong>For developers: build, test and package the app</strong></summary>

Open `Wallpaper Engine for macOS.xcodeproj` in Xcode with the macOS 14.2 SDK or newer. Install the two shader tools for local development:

```sh
brew install glslang spirv-cross
command -v glslangValidator
command -v spirv-cross
```

```sh
xcodebuild -project "Wallpaper Engine for macOS.xcodeproj" \
  -scheme "Wallpaper Engine for macOS" -configuration Release \
  -destination 'platform=macOS' -derivedDataPath .build/Xcode build

swift test --package-path WallpaperEngineMacTests
```

**Performance:** Energy Saving now reduces GPU work automatically on supported scene wallpapers. Pixel Exact is unchanged.

Run the commands above from the repository root. See the [test guide](WallpaperEngineMacTests/README.md) to use your own scenes. The renderer reads `scene.pkg` or loose `scene.json` files, translates GLSL into Metal shaders and runs scene scripts with JavaScriptCore.

[scene loading](Wallpaper%20Engine%20for%20macOS/Services/Scene/SceneLoader.swift) · [render loop](Wallpaper%20Engine%20for%20macOS/Services/Scene/SceneRenderer.swift) · [particle simulation](Wallpaper%20Engine%20for%20macOS/Services/Scene/Particles/WEParticleSimulator.swift) · [audio analysis](Wallpaper%20Engine%20for%20macOS/Services/Scene/Audio/WEAudioSpectrumComputation.swift)

To build the Apple silicon ZIP, install CMake and Ninja. These scripts compile both tools, bundle them with their licenses and test the packaged shader pipeline.

```sh
work=$(mktemp -d)
scripts/build-tools.sh "$work"
scripts/package-release.sh ".build/Xcode/Build/Products/Release/Wallpaper Engine.app" "$work" "$work/output"
scripts/test-bundle.sh "$work/output/dist/Wallpaper Engine.app"
```

The app checks for updates daily. Open **Settings → About & Updates** to check now or turn off automatic checks. Maintainers: see [signing and testing updates](docs/updates.md).

</details>

<a id="credits"></a>
## Development & credits

We adapted parts of the interface, wallpaper library, project import logic, and video and web playback code from [Haren Chen's macOS wallpaper player](https://github.com/haren724/wallpaper-player-mac), using the version in `MrWindDog/wallpaper-engine-mac`. Thanks to 1ris_W for Chinese localization and Klaus Zhu for the earlier icon design.

These open-source projects informed our scene compatibility work:

- [linux-wallpaperengine](https://github.com/Almamu/linux-wallpaperengine) — textures, particles and the [shared asset workflow](https://github.com/Almamu/linux-wallpaperengine#get-wallpaper-engine-assets).
- [wallpaper-engine-kde-plugin](https://github.com/catsout/wallpaper-engine-kde-plugin) — desktop integration and scene backend organization.
- [wallpaper-scene-renderer](https://github.com/catsout/wallpaper-scene-renderer) — camera, material, shader and rendering behavior.

[Contributors](AUTHORS.md) · [Third-party notices](THIRD_PARTY_NOTICES.md) · [GNU GPL v3](LICENSE)
