<p align="center"><img src="docs/horizon.svg" width="100%" alt="Wallpaper Engine for macOS"></p>

<p align="center">
  <a href="README.md">English</a> &nbsp;·&nbsp; <a href="README.zh-CN.md">简体中文</a> &nbsp;·&nbsp; <strong>日本語</strong>
</p>

<h1 align="center">Wallpaper Engine for macOS</h1>
<p align="center">Windows 版 Wallpaper Engine のシーン壁紙を Mac で直接読み込み、Metal でリアルタイムに描画します。</p>
<a id="demos"></a>
<table>
  <tr>
    <td align="center" width="33%">
      <a href="docs/demos/particles.gif"><img src="docs/demos/particles.gif" width="352" alt="アジサイの前に雨が降り、木の葉が舞い落ちます。"></a><br>
      <strong>雨の粒子</strong><br>
      <sub><a href="https://steamcommunity.com/sharedfiles/filedetails/?id=3330774573">夏之雨</a> · 夜莺Night<br>原画：TrNyteal</sub>
    </td>
    <td align="center" width="33%">
      <a href="docs/demos/cursor-trail.gif"><img src="docs/demos/cursor-trail.gif" width="352" alt="本棚の前でポインタが8の字を描き、青い光の粒が尾を引いて消えます。"></a><br>
      <strong>マウスの軌跡</strong><br>
      <sub>Library<br><a href="https://www.pixiv.net/artworks/93261557">原画：Rable</a></sub>
    </td>
    <td align="center" width="33%">
      <a href="docs/demos/audio-reactive.gif"><img src="docs/demos/audio-reactive.gif" width="352" alt="緑の水面に浮かぶ白いバーが「Lonely Cat」の音楽に合わせて動きます。"></a><br>
      <strong>音楽に反応するバー</strong><br>
      <sub><a href="https://steamcommunity.com/sharedfiles/filedetails/?id=3299228616">Lonely Cat</a><br>sorrow · luskos</sub>
    </td>
  </tr>
</table>
<p align="center"><sub>Apple M4 上で Metal が描画した 3 つのシーンを収録しました。マウスの動きは軌跡データの再生で、バーはシーンの BGM に反応します。GIF は無音です。</sub></p>

<p align="center"><kbd>macOS 13+</kbd> &nbsp; <kbd>Swift</kbd> &nbsp; <kbd>Metal</kbd> &nbsp; <kbd>Core Audio</kbd> &nbsp; <kbd>JavaScriptCore</kbd> &nbsp; <a href="LICENSE"><kbd>GPL v3</kbd></a></p>
<p align="center">
  <a href="#demos">シーンの実演</a> &nbsp;·&nbsp; <a href="#features">描画機能</a> &nbsp;·&nbsp; <a href="#start">シーンを開く</a> &nbsp;·&nbsp; <a href="#assets">Windows の素材</a> &nbsp;·&nbsp; <a href="#dev">ビルドとテスト</a> &nbsp;·&nbsp; <a href="#credits">謝辞</a>
</p>

## このプロジェクトで実現したこと

**Wallpaper Engine for macOS は、Windows 版 Wallpaper Engine のシーン描画機能を Mac に移植した非公式のオープンソースプロジェクトです。** Swift と Metal でレンダラーを再実装しました。Steam ワークショップからダウンロードした壁紙のフォルダを Mac にコピーすれば、元の `scene.pkg` または展開済みの `scene.json` を直接読み込めます。動画に変換せずに、マウスや音への反応を楽しめます。これまでに試した Windows 版のシーン壁紙の大半が、macOS 上でリアルタイムに描画できました。

対応するシーンでポインタを動かすと、光の粒がカーソルの軌跡を描き、手前と奥のレイヤーが異なる幅で動きます。音楽を流すと、Mac で再生中の音に合わせてスペクトラムバーが上下します。こうした動きは壁紙側で定義され、レンダラーがポインタの位置、音声データ、時間を毎フレーム渡します。

同じライブラリで[動画・静止画・Web 壁紙](#other-wallpapers)も使えます。

<a id="features"></a>
## シーンを動かす機能

| 機能 | Mac での動作 |
| :--- | :--- |
| **パーティクル** | 粒子の生成、移動、回転、渦、フェードに加え、子パーティクルや軌跡にも対応。プレビューで粒子の数、大きさ、寿命、速度を調整できます。 |
| **マウスの軌跡と視差** | ポインタの位置をシーン座標に変換し、カーソルの近くに新しい粒子を生成します。先に出た粒子は動きながら消え、軌跡を残します。レイヤーの奥行きに応じて視差も変化します。 |
| **システム音声の取得と可視化** | Core Audio で Mac の再生音を取得。FFT で 16・32・64 バンドのスペクトルを計算し、シェーダーやスクリプトがバーや光の演出を動かします。 |
| **マテリアルとマルチパス描画** | テクスチャとマテリアルを読み込み、GLSL を SPIR-V 経由で Metal 向けに変換。シーンの指定順に描画結果を合成します。 |
| **スクリプトとプロパティ** | JavaScriptCore でテキストやレイヤーの状態を更新。作者が用意した色、スイッチ、スライダーも変更できます。 |

実装を読む：[シーンの読み込み](Wallpaper%20Engine%20for%20macOS/Services/Scene/SceneLoader.swift) → [描画ループ](Wallpaper%20Engine%20for%20macOS/Services/Scene/SceneRenderer.swift) · [粒子のシミュレーション](Wallpaper%20Engine%20for%20macOS/Services/Scene/Particles/WEParticleSimulator.swift) · [音声解析](Wallpaper%20Engine%20for%20macOS/Services/Scene/Audio/WEAudioSpectrumComputation.swift)

<a id="start"></a>
## Mac で最初のシーンを開く

1. **レンダラーを準備します。** 下記の[シェーダーツール](#tools)をインストールします。Xcode で `Wallpaper Engine for macOS.xcodeproj` を開き、**Wallpaper Engine for macOS → My Mac** を選んで <kbd>⌘</kbd> <kbd>R</kbd> を押します。
2. **壁紙を用意します。** シーンのプロジェクトフォルダ全体を Mac にコピーします。共有マテリアルやシェーダーを使う場合は[Windows 版の `assets` を設定](#assets)してください。
3. **プロジェクトを読み込みます。** **File → Import → Wallpaper from Folder**（<kbd>⌘</kbd> <kbd>I</kbd>）で直下に `project.json` があるフォルダを選び、ライブラリでシーンを選択します。スクリプトが動作するため、信頼できるプロジェクトを使ってください。
4. **動きを試します。** 作者がマウス効果のスイッチを用意している場合は有効にし、ポインタを動かします。音に反応するシーンでは macOS 14.2 以降でシステム音声の取得を許可してください。**Settings → General → Audio visualization input volume** で、スピーカーの音量を変えずに反応の強さを調整できます。

<details>
<summary><strong>どのフォルダを選ぶ？</strong></summary>

`scene.pkg` 自体ではなく、次の `Aurora/` フォルダを選びます。通常、`scene.json` はパッケージ内にあります。展開やプロジェクト設定の書き換えは不要です。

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
## Windows 版の共有素材を設定する

**共有素材を参照するシーンだけに必要な手順です。** レンダラーはまず壁紙内を探し、見つからなかったファイルだけを指定した `assets` から読み込みます。

1. **Windows で元のフォルダを探します。** Steam ライブラリの Wallpaper Engine を右クリックし、**管理 → ローカルファイルを閲覧** を選びます。標準的な場所は次のとおりです。
   ```text
   C:\Program Files (x86)\Steam\steamapps\common\wallpaper_engine\assets
   ```
   別のドライブを使用している場合は、Steam が開いた場所を確認してください。
2. **自分の Windows 版から `assets` を丸ごとコピーします。** Mac 側では `~/Pictures/Wallpaper Engine/assets/` など、リポジトリの外に保存します。`shaders/`、`materials/`、`effects/` などの階層を変えないでください。ワークショップの個別の壁紙や Xcode の `Assets.xcassets` とは別のものです。
3. **Mac 側でコピー先を選びます。** **Settings → General → Scene Renderer → Wallpaper Engine assets → Browse…** から `assets` またはその 1 つ上のフォルダを選び、**OK** で保存します。アプリは `shaders/` が読めることを確認し、表示中のシーンを再読み込みします。

<a id="tools"></a>
### シェーダーツールの準備

GLSL を変換するシーンには [glslang](https://github.com/KhronosGroup/glslang) と [SPIRV-Cross](https://github.com/KhronosGroup/SPIRV-Cross) も必要です。Homebrew でインストールし、最後の 2 つのコマンドでそれぞれパスが表示されることを確認します。

```sh
brew install glslang spirv-cross
command -v glslangValidator
command -v spirv-cross
```

<details>
<summary><strong>素材が欠ける、画面が暗い、フォルダを選べないとき</strong></summary>

- **フォルダが認識されない**：`shaders` 自体ではなく、その親フォルダを指定します。移動した後は選び直してください。
- **一部のシーンだけ表示がおかしい**：個別の `scene.pkg` または展開されたプロジェクトに不足がないか確認します。共有素材だけでは壁紙になりません。
- **ツールが見つからない**：上記のパスを確認してアプリを再起動します。外付けドライブ上の素材を使う場合は接続したままにします。

</details>

<a id="other-wallpapers"></a>
## ほかの種類の壁紙を読み込む

- **静止画の壁紙**：**File → Import → Import Image File** で PNG、JPEG、HEIC、HEIF、WebP を直接開きます。プロジェクトファイルは不要です。
- **動画・Web 壁紙**：**File → Import → Wallpaper from Folder** で `project.json` を含むプロジェクトフォルダを選びます。動画の場合も `.mp4` 単体ではなく、フォルダ全体を指定します。

この 3 種類の壁紙には、シーン描画用のシェーダーツールや Windows 版の共有 `assets` は不要です。

<a id="dev"></a>
## ビルドとテスト

対象は **macOS 13 以降** です。macOS 14.2 以降の SDK を含む Xcode を使ってください。既定ではローカル署名を使用し、開発チームの指定は不要です。リポジトリのルートから実行します。

```sh
xcodebuild -project "Wallpaper Engine for macOS.xcodeproj" \
  -scheme "Wallpaper Engine for macOS" -configuration Release \
  -destination 'platform=macOS' -derivedDataPath .build/Xcode build

swift test --package-path WallpaperEngineMacTests
```

テスト用 Swift パッケージはアプリのソースを相対シンボリックリンクで参照します。コピーする際はリンクを保持してください。通常のテストは合成データを使い、必要なファイルがない統合テストはスキップされます。手元のシーンで試す方法は[テストガイド](WallpaperEngineMacTests/README.md)を参照してください。

<a id="credits"></a>
## 開発と謝辞

**本プロジェクトのチーム**は、Swift と Metal で macOS 用シーンレンダラーを実装しました。`scene.pkg` の解析、シェーダー変換、パーティクルとマウスの軌跡、システム音声の取得、シーンスクリプトを扱います。静止画の壁紙とプレイリストを追加し、電源管理の設定も拡張しました。

**アプリの基盤**には、[Haren Chen の macOS 用壁紙プレイヤー](https://github.com/haren724/wallpaper-player-mac)の UI、ライブラリ、プロジェクト読み込み処理の一部と、動画・Web 壁紙の再生コードを引き継いでいます。使用したのは `MrWindDog/wallpaper-engine-mac` に収録された版です。中国語翻訳を担当した 1ris_W と、初期のアイコンをデザインした Klaus Zhu に感謝します。

シーンの互換性を高めるため、以下のオープンソースプロジェクトを参考にしました。

- [linux-wallpaperengine](https://github.com/Almamu/linux-wallpaperengine)：テクスチャ、パーティクル、[共有素材の扱い](https://github.com/Almamu/linux-wallpaperengine#get-wallpaper-engine-assets)。
- [wallpaper-engine-kde-plugin](https://github.com/catsout/wallpaper-engine-kde-plugin)：デスクトップ統合とシーンバックエンドの構成。
- [wallpaper-scene-renderer](https://github.com/catsout/wallpaper-scene-renderer)：カメラ、マテリアル、シェーダー、描画動作。

[貢献者](AUTHORS.md) · [サードパーティに関する注記](THIRD_PARTY_NOTICES.md) · [GNU GPL v3](LICENSE)
