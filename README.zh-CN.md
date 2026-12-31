<p align="center"><img src="docs/horizon.svg" width="100%" alt="Wallpaper Engine for macOS"></p>

<p align="center">
  <a href="README.md">English</a> &nbsp;·&nbsp; <strong>简体中文</strong> &nbsp;·&nbsp; <a href="README.ja.md">日本語</a>
</p>

<h1 align="center">Wallpaper Engine for macOS</h1>
<p align="center">在 Mac 上直接运行 Wallpaper Engine 的场景壁纸。</p>
<a id="download"></a>
<p align="center"><a href="https://github.com/ykandbl/wallpaper-engine-macos/releases/latest"><strong>↓ 下载 Apple 芯片版</strong></a> &nbsp;·&nbsp; macOS 13+ &nbsp;·&nbsp; arm64 ZIP</p>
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
<p align="center"><sub>在 Apple M4 上录制。中间的演示回放了鼠标轨迹，右侧的频谱跟随壁纸配乐变化。</sub></p>

<p align="center"><kbd>macOS 13+</kbd> &nbsp; <kbd>Swift</kbd> &nbsp; <kbd>Metal</kbd> &nbsp; <kbd>Core Audio</kbd> &nbsp; <kbd>JavaScriptCore</kbd> &nbsp; <a href="LICENSE"><kbd>GPL v3</kbd></a></p>
<p align="center">
  <a href="#demos">场景实录</a> &nbsp;·&nbsp; <a href="#start">运行场景</a> &nbsp;·&nbsp; <a href="#assets">Windows 资源</a> &nbsp;·&nbsp; <a href="#features">渲染能力</a> &nbsp;·&nbsp; <a href="#dev">构建与测试</a> &nbsp;·&nbsp; <a href="#credits">致谢</a>
</p>

这是 Wallpaper Engine 的非官方开源移植版。我们用 Swift 和 Metal 把 Windows 版 Wallpaper Engine 的场景渲染器移植到了 macOS。在我们测试过的 Steam 创意工坊壁纸中，大多数场景都能实时渲染，保留了原作的鼠标拖尾、视差和音乐律动。

同一个壁纸库还支持[视频壁纸、静态图片壁纸和 Web 壁纸](#other-wallpapers)。

<a id="start"></a>
## 安装和导入壁纸

1. 从[最新版](https://github.com/ykandbl/wallpaper-engine-macos/releases/latest)下载以 `arm64.zip` 结尾的文件。解压后，把 **Wallpaper Engine** 拖进「应用程序」。渲染工具已经内置。
2. 打开**创意工坊**，搜索或粘贴 Steam 作品链接、ID。可按分辨率、主题和特性组合筛选；点标签右侧的 ⊖ 排除不想看的内容。选好场景或视频后，点**下载并应用**。
3. 首次使用需确认从 GitHub 下载 [DepotDownloader](https://github.com/SteamRE/DepotDownloader/releases/tag/DepotDownloader_3.4.0)（约 32 MB）。用购买了 Wallpaper Engine 的 Steam 账号扫码，或在右侧输入账号名和密码。登录由本机的下载组件处理。勾选“记住登录状态”后可复用会话，在账号菜单中可随时清除。

**已经有壁纸文件？** 按 <kbd>⌘</kbd> <kbd>I</kbd>，选择包含 `project.json` 的文件夹即可。[Windows 资源](#assets)可以稍后再设置。

<details>
<summary>导入时该选哪个文件夹？</summary>

以这张壁纸为例，选中整个 `Aurora` 文件夹即可。

```text
Aurora/
├── project.json
├── scene.pkg
└── preview.jpg
```

</details>

### 在终端使用创意工坊

先在应用的**创意工坊**登录并记住账号，即可从终端下载新壁纸。把 `WORKSHOP_ID` 设为作品 ID 或 Steam 作品链接。

```sh
we="/Applications/Wallpaper Engine.app/Contents/MacOS/Wallpaper Engine"
"$we" workshop open --days 1
"$we" workshop list --days 7 --include "Audio responsive"
"$we" workshop list --sort recent --page 2
"$we" workshop apply "$WORKSHOP_ID"
"$we" workshop status "$WORKSHOP_ID"
```

默认显示本周热门**场景壁纸**。`--days` 指定热门榜的时间范围，其他排序可选最新发布（`recent`）、最近更新（`updated`）、订阅最多（`subscribed`）或评分最高（`rated`）。视频壁纸加 `--type video`。命令返回 JSON；应用场景时会等到首帧显示，`status` 可查询这张壁纸的实时渲染诊断。更多筛选项见 `workshop --help`。

<a id="assets"></a>
## 哪些壁纸需要 Windows 版的 assets？

有些作者会直接使用 Wallpaper Engine 自带的材质和特效。如果壁纸已经能正常显示，可以跳过这一步。遇到缺图或特效不显示时，再把这些资源复制到 Mac 上。多张壁纸可以共用同一份。

1. 在 Windows 上打开 Steam 库，右键点击 **Wallpaper Engine**，选择 **管理 → 浏览本地文件**。
2. 把里面的 `assets` 文件夹整个复制到 Mac，比如放到 `~/Pictures/Wallpaper Engine/assets/`。
3. 在首次启动的欢迎页点「浏览…」，选择刚复制的 `assets` 文件夹。以后也可以在 **设置 → 通用 → 场景渲染器 → Wallpaper Engine 资源路径** 里更改。

<details>
<summary>打开应用或导入壁纸时遇到问题？</summary>

- **macOS 提示无法验证开发者**：当前版本使用临时签名，尚未通过 Apple 公证。
- **选不了资源文件夹**：打开 `assets` 看看里面有没有 `shaders/`。如果移动过文件夹，重新选一次路径。
- **只有一张壁纸缺图**：检查这张壁纸的文件有没有复制完整。只要能看到 `project.json` 和 `scene.pkg`，就可以直接导入文件夹，无需解包。

</details>

<a id="other-wallpapers"></a>
## 图片、视频和网页壁纸

- **静态图片壁纸**：选择 **文件 → 导入 → 导入图片文件**，直接打开 PNG、JPEG、HEIC、HEIF 或 WebP，无需创建项目。
- **视频和网页壁纸**：和场景壁纸一样，按 <kbd>⌘</kbd> <kbd>I</kbd> 导入包含 `project.json` 的文件夹。

<a id="features"></a>
## 鼠标和音乐互动

**脚本驱动的骨骼动画**　有些场景靠脚本实时控制角色动作。现在能看到发丝随风摆动、衣摆跟着身体起伏，也可以用鼠标拖动作者设置的交互对象。

**粒子和视差**　移动鼠标时，光点会沿着指针的轨迹慢慢散开，前景和背景也会错开移动。具体效果取决于壁纸本身。你可以在预览面板里调整粒子的数量、大小、速度和寿命。

**音乐律动**　播放音乐，选一张带频谱的壁纸，首次使用时允许应用捕获系统音频（macOS 14.2 及以上）。在 **设置 → 通用** 里调节 **音频可视化输入音量**，可以改变频谱的跳动幅度，不影响播放音量。

<a id="tools"></a>
<a id="dev"></a>
<details>
<summary><strong>开发者：从源码构建、测试和打包</strong></summary>

用 Xcode（含 macOS 14.2 或更新的 SDK）打开 `Wallpaper Engine for macOS.xcodeproj`。本地开发需要安装两个着色器工具：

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

**性能优化**：节能模式会自动降低部分场景壁纸的 GPU 开销，像素精确模式保持不变。

在仓库根目录运行上面的命令。要用自己的场景做集成测试，请看[测试指南](WallpaperEngineMacTests/README.md)。渲染器直接读取 `scene.pkg` 或展开的 `scene.json`，将 GLSL 转换为 Metal 着色器，并用 JavaScriptCore 运行场景脚本。

[场景加载](Wallpaper%20Engine%20for%20macOS/Services/Scene/SceneLoader.swift) · [渲染循环](Wallpaper%20Engine%20for%20macOS/Services/Scene/SceneRenderer.swift) · [粒子模拟](Wallpaper%20Engine%20for%20macOS/Services/Scene/Particles/WEParticleSimulator.swift) · [音频频谱](Wallpaper%20Engine%20for%20macOS/Services/Scene/Audio/WEAudioSpectrumComputation.swift)

打包 Apple 芯片版需要 CMake 和 Ninja。下面的脚本会编译两款着色器工具，连同许可证一起放进应用，并测试打包后的工具。

```sh
work=$(mktemp -d)
scripts/build-tools.sh "$work"
scripts/package-release.sh ".build/Xcode/Build/Products/Release/Wallpaper Engine.app" "$work" "$work/output"
scripts/test-bundle.sh "$work/output/dist/Wallpaper Engine.app"
```

应用默认每天检查一次更新。你也可以在「设置 → 关于与更新」手动检查或关闭自动检查。发布新版时，请参阅[更新签名与验证](docs/updates.md)。

</details>

<a id="credits"></a>
## 开发与致谢

应用沿用了 [Haren Chen 的 macOS 壁纸播放器](https://github.com/haren724/wallpaper-player-mac)中的部分界面、壁纸库与项目导入逻辑，以及视频和 Web 壁纸的播放代码。我们使用的版本来自 `MrWindDog/wallpaper-engine-mac`。感谢 1ris_W 的中文本地化和 Klaus Zhu 的早期图标设计。

在编写场景渲染器时，我们参考了这些项目：

- [linux-wallpaperengine](https://github.com/Almamu/linux-wallpaperengine)：纹理、粒子与[共享资源的使用方式](https://github.com/Almamu/linux-wallpaperengine#get-wallpaper-engine-assets)。
- [wallpaper-engine-kde-plugin](https://github.com/catsout/wallpaper-engine-kde-plugin)：桌面集成与场景后端的组织方式。
- [wallpaper-scene-renderer](https://github.com/catsout/wallpaper-scene-renderer)：相机、材质、着色器与渲染行为的参考。

[贡献者](AUTHORS.md) · [第三方说明](THIRD_PARTY_NOTICES.md) · [GNU GPL v3](LICENSE)
