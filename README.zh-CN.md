<p align="center"><img src="docs/horizon.svg" width="100%" alt="Wallpaper Engine for macOS"></p>

<p align="center">
  <a href="README.md">English</a> &nbsp;·&nbsp; <strong>简体中文</strong> &nbsp;·&nbsp; <a href="README.ja.md">日本語</a>
</p>

<h1 align="center">Wallpaper Engine for macOS</h1>
<p align="center">在 Mac 上直接运行 Windows 版 Wallpaper Engine 的原版场景壁纸，用 Metal 实时渲染。</p>
<a id="demos"></a>
<table>
  <tr>
    <td align="center" width="33%">
      <a href="docs/demos/particles.gif"><img src="docs/demos/particles.gif" width="352" alt="雨丝掠过绣球花，树叶随风飘落。"></a><br>
      <strong>雨滴粒子</strong><br>
      <sub><a href="https://steamcommunity.com/sharedfiles/filedetails/?id=3330774573">夏之雨</a> · 夜莺Night<br>原画：TrNyteal</sub>
    </td>
    <td align="center" width="33%">
      <a href="docs/demos/cursor-trail.gif"><img src="docs/demos/cursor-trail.gif" width="352" alt="鼠标在书架前划出 8 字，蓝色光点沿轨迹逐渐消散。"></a><br>
      <strong>鼠标拖尾</strong><br>
      <sub>Library<br><a href="https://www.pixiv.net/artworks/93261557">原画：Rable</a></sub>
    </td>
    <td align="center" width="33%">
      <a href="docs/demos/audio-reactive.gif"><img src="docs/demos/audio-reactive.gif" width="352" alt="水面上的白色频谱条随《Lonely Cat》的配乐起伏。"></a><br>
      <strong>音乐律动</strong><br>
      <sub><a href="https://steamcommunity.com/sharedfiles/filedetails/?id=3299228616">Lonely Cat</a><br>sorrow · luskos</sub>
    </td>
  </tr>
</table>
<p align="center"><sub>三张场景壁纸均逐帧录自 Apple M4 上的 Metal 渲染器。鼠标轨迹为回放，频谱随场景自带的音乐变化。GIF 无声。</sub></p>

<p align="center"><kbd>macOS 13+</kbd> &nbsp; <kbd>Swift</kbd> &nbsp; <kbd>Metal</kbd> &nbsp; <kbd>Core Audio</kbd> &nbsp; <kbd>JavaScriptCore</kbd> &nbsp; <a href="LICENSE"><kbd>GPL v3</kbd></a></p>
<p align="center">
  <a href="#demos">场景实录</a> &nbsp;·&nbsp; <a href="#features">渲染能力</a> &nbsp;·&nbsp; <a href="#start">运行场景</a> &nbsp;·&nbsp; <a href="#assets">Windows 资源</a> &nbsp;·&nbsp; <a href="#dev">构建与测试</a> &nbsp;·&nbsp; <a href="#credits">致谢</a>
</p>

## 我们做到了什么

**Wallpaper Engine for macOS 是一个非官方开源移植项目**。我们用 Swift 和 Metal 在 macOS 上重新实现了 Windows 版 Wallpaper Engine 的场景渲染器。把已从 Steam 创意工坊下载的壁纸项目复制到 Mac，就能直接读取 `scene.pkg` 或展开的 `scene.json`，保留原有的实时交互，无需先录成视频。在我们测试过的 Windows 场景壁纸中，大多数已经能在 macOS 上实时渲染。

试着在支持交互的壁纸上移动鼠标：光点沿着指针轨迹散开，远处的山和近处的树以不同的幅度移动。播放音乐时，频谱条跟着节奏跳动。每一帧，渲染器都会把指针位置、音频频谱和时间传给场景，具体效果由壁纸作者设计。

同一个壁纸库还支持[视频壁纸、静态图片壁纸和 Web 壁纸](#other-wallpapers)。

<a id="features"></a>
## 场景如何动起来

| 能力 | 在 Mac 上的表现 |
| :--- | :--- |
| **粒子系统** | 模拟粒子的发射、运动、旋转、涡流和淡出，支持子粒子与拖尾。可在壁纸预览面板调整粒子数量、大小、寿命和速度。 |
| **鼠标粒子拖尾与视差** | 把指针位置映射到场景坐标，让新粒子在指针附近生成。旧粒子继续运动、消散，形成拖尾。不同深度的图层各自响应视差。 |
| **系统音频捕获与频谱** | 用 Core Audio 捕获 Mac 正在播放的声音，通过 FFT 得到 16、32、64 段频谱，供着色器和脚本驱动音频条、光效等动画。 |
| **材质与多遍特效** | 加载纹理、材质和图层，将 GLSL 经 SPIR-V 转为 Metal 着色器，按场景定义的顺序完成多遍渲染与混合。 |
| **场景脚本与自定义属性** | 通过 JavaScriptCore 更新动态文字和图层属性。作者开放的颜色、开关和滑块可以直接在 Mac 上调整。 |

想看具体实现？从[场景加载](Wallpaper%20Engine%20for%20macOS/Services/Scene/SceneLoader.swift)进入[渲染循环](Wallpaper%20Engine%20for%20macOS/Services/Scene/SceneRenderer.swift)，再看[粒子模拟](Wallpaper%20Engine%20for%20macOS/Services/Scene/Particles/WEParticleSimulator.swift)和[音频频谱](Wallpaper%20Engine%20for%20macOS/Services/Scene/Audio/WEAudioSpectrumComputation.swift)。

<a id="start"></a>
## 在 Mac 上运行第一张场景壁纸

1. **准备渲染工具。** 安装下方的[着色器工具](#tools)。用完整的 Xcode 打开 `Wallpaper Engine for macOS.xcodeproj`，选择 **Wallpaper Engine for macOS → My Mac**，按 <kbd>⌘</kbd> <kbd>R</kbd>。
2. **准备场景。** 把自己的场景壁纸文件夹完整复制到 Mac。若它引用了共享材质或着色器，先[配置 Windows 版 `assets`](#assets)。
3. **导入项目。** 选择 **文件 → 导入 → 单个壁纸**（<kbd>⌘</kbd> <kbd>I</kbd>），打开直接包含 `project.json` 的文件夹，再在壁纸库里选中它。场景可以运行脚本，请使用可信来源的项目。
4. **试试交互。** 如果作者提供了鼠标特效开关，打开后移动指针。对于支持音频响应的场景，首次使用时允许系统音频捕获（macOS 14.2+）。在 **设置 → 通用 → 音频可视化输入音量** 中可以调整反应强度，不会改变扬声器音量。

<details>
<summary><strong>应该选哪个文件夹？</strong></summary>

选择下面的 `Aurora/`，不要单独选择 `scene.pkg`。打包场景的 `scene.json` 通常在包内，不必解包或改写项目描述。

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
## 为场景配置 Windows 版资源

**只有引用共享资源的场景才需要这一步。** 渲染器先查找壁纸自带的文件，找不到时才从你指定的 `assets` 目录读取。

1. **在 Windows 上找到原目录。** 在 Steam 库中右键 Wallpaper Engine → **管理 → 浏览本地文件**。默认安装位置通常是：
   ```text
   C:\Program Files (x86)\Steam\steamapps\common\wallpaper_engine\assets
   ```
   如果游戏库在其他盘，以 Steam 打开的目录为准。
2. **复制整个 `assets` 文件夹。** 从你自己的 Windows 版安装目录复制到 Mac 上的固定位置，例如 `~/Pictures/Wallpaper Engine/assets/`。保留 `shaders/`、`materials/`、`effects/` 等子目录的原有层级。它不是创意工坊的单个壁纸目录，也不是 Xcode 的 `Assets.xcassets`。共享资源由你在本地提供，请放在仓库之外。
3. **在 Mac 上指定路径。** 打开 **设置 → 通用 → 场景渲染器 → Wallpaper Engine 资源路径 → 浏览…**，选中 `assets` 或直接包含它的上一层目录，点 **好** 保存。应用会检查 `shaders/` 是否可读，并重新加载当前场景。

<a id="tools"></a>
### 准备着色器工具

渲染需要转换 GLSL 的场景时，还要安装 [glslang](https://github.com/KhronosGroup/glslang) 和 [SPIRV-Cross](https://github.com/KhronosGroup/SPIRV-Cross)。通过 Homebrew 安装并确认两个命令均能输出路径：

```sh
brew install glslang spirv-cross
command -v glslangValidator
command -v spirv-cross
```

<details>
<summary><strong>场景缺图、黑屏，或资源目录选不上？</strong></summary>

- **无法选中目录**：确认所选目录下有可读的 `shaders/`，不要直接选择 `shaders` 本身。移动资源后重新浏览并保存。
- **只有某个场景缺图**：确认该项目的 `scene.pkg` 或展开的场景文件齐全；不要用共享资源目录代替壁纸项目。
- **找不到着色器工具**：检查上面两个命令的输出，安装后重新打开应用。外接盘上的资源还需要保持挂载。

</details>

<a id="other-wallpapers"></a>
## 其他壁纸的导入方式

- **静态图片壁纸**：选择 **文件 → 导入 → 导入图片文件**，直接打开 PNG、JPEG、HEIC、HEIF 或 WebP，无需创建项目。
- **视频壁纸和 Web 壁纸**：选择 **文件 → 导入 → 单个壁纸**，打开包含 `project.json` 的项目文件夹。导入视频时选整个文件夹，而不是单独的 `.mp4` 文件。

这三种壁纸都不需要场景渲染器的着色器工具或 Windows 版共享 `assets`。

<a id="dev"></a>
## 构建与测试

最低部署目标为 **macOS 13**。请使用带 macOS 14.2 或更高版本 SDK 的完整 Xcode。工程默认采用本地签名，不需要指定开发团队。也可以在仓库根目录运行：

```sh
xcodebuild -project "Wallpaper Engine for macOS.xcodeproj" \
  -scheme "Wallpaper Engine for macOS" -configuration Release \
  -destination 'platform=macOS' -derivedDataPath .build/Xcode build

swift test --package-path WallpaperEngineMacTests
```

SwiftPM 测试直接引用应用源码，请保留相对符号链接。默认测试使用合成数据，缺少本地素材时会跳过对应的集成用例。想用自己的场景验证渲染器，请看[测试指南](WallpaperEngineMacTests/README.md)。

<a id="credits"></a>
## 开发与致谢

**场景渲染器**由本项目团队用 Swift 和 Metal 实现，涵盖 `scene.pkg` 解析、着色器转换、粒子与鼠标拖尾、系统音频捕获和场景脚本。我们还新增了静态图片壁纸和播放列表，扩展了电源管理策略。

**应用基础**：我们沿用了 [Haren Chen 的 macOS 壁纸播放器](https://github.com/haren724/wallpaper-player-mac)中的部分界面、壁纸库与项目导入逻辑，以及视频和 Web 壁纸的播放代码。我们使用的版本来自 `MrWindDog/wallpaper-engine-mac`。感谢 1ris_W 的中文本地化和 Klaus Zhu 的早期图标设计。

以下开源项目为场景兼容性工作提供了参考：

- [linux-wallpaperengine](https://github.com/Almamu/linux-wallpaperengine)：纹理、粒子与[共享资源的使用方式](https://github.com/Almamu/linux-wallpaperengine#get-wallpaper-engine-assets)。
- [wallpaper-engine-kde-plugin](https://github.com/catsout/wallpaper-engine-kde-plugin)：桌面集成与场景后端的组织方式。
- [wallpaper-scene-renderer](https://github.com/catsout/wallpaper-scene-renderer)：相机、材质、着色器与渲染行为的参考。

[贡献者](AUTHORS.md) · [第三方说明](THIRD_PARTY_NOTICES.md) · [GNU GPL v3](LICENSE)
