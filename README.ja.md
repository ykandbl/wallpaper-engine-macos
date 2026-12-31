<p align="center"><img src="docs/horizon.svg" width="100%" alt="Wallpaper Engine for macOS"></p>

<p align="center">
  <a href="README.md">English</a> &nbsp;·&nbsp; <a href="README.zh-CN.md">简体中文</a> &nbsp;·&nbsp; <strong>日本語</strong>
</p>

<h1 align="center">Wallpaper Engine for macOS</h1>
<p align="center">Wallpaper Engine のシーン壁紙を、そのまま Mac で。</p>
<a id="download"></a>
<p align="center"><a href="https://github.com/ykandbl/wallpaper-engine-macos/releases/latest"><strong>↓ Apple シリコン版をダウンロード</strong></a> &nbsp;·&nbsp; macOS 13+ &nbsp;·&nbsp; arm64 ZIP</p>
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
<p align="center"><sub>Apple M4 で収録。中央はマウス操作の再生、右は壁紙の BGM に合わせて動くスペクトラムです。</sub></p>

<p align="center"><kbd>macOS 13+</kbd> &nbsp; <kbd>Swift</kbd> &nbsp; <kbd>Metal</kbd> &nbsp; <kbd>Core Audio</kbd> &nbsp; <kbd>JavaScriptCore</kbd> &nbsp; <a href="LICENSE"><kbd>GPL v3</kbd></a></p>
<p align="center">
  <a href="#demos">シーンの実演</a> &nbsp;·&nbsp; <a href="#start">シーンを開く</a> &nbsp;·&nbsp; <a href="#assets">Windows の素材</a> &nbsp;·&nbsp; <a href="#features">描画機能</a> &nbsp;·&nbsp; <a href="#dev">ビルドとテスト</a> &nbsp;·&nbsp; <a href="#credits">謝辞</a>
</p>

Wallpaper Engine for macOS は、Windows 版のシーンレンダラーを Swift と Metal で Mac に移植した非公式のオープンソースプロジェクトです。これまでに試した Steam ワークショップのシーン壁紙の多くが、マウスの軌跡や視差、音楽に連動する演出も含めてリアルタイムに動きます。

同じライブラリで[動画・静止画・Web 壁紙](#other-wallpapers)も使えます。

<a id="start"></a>
## インストールして壁紙を使う

1. [最新リリース](https://github.com/ykandbl/wallpaper-engine-macos/releases/latest)からファイル名が `arm64.zip` で終わるものをダウンロードします。解凍して **Wallpaper Engine** を「アプリケーション」に移動します。シェーダーツールは同梱済みです。
2. **ワークショップ**で検索するか、作品リンクまたは ID を貼り付けます。解像度、ジャンル、機能を組み合わせて絞り込み、⊖ でタグを除外できます。シーンまたは動画を選び、**ダウンロードして適用**をクリックします。
3. 初回のみ GitHub から [DepotDownloader](https://github.com/SteamRE/DepotDownloader/releases/tag/DepotDownloader_3.4.0)（約 32 MB）を取得します。Wallpaper Engine を購入した Steam アカウントで QR コードをスキャンするか、アカウント名とパスワードを入力します。認証はローカルのツールが処理します。ログイン状態を保存した場合はアカウントメニューから消去できます。

**すでにファイルがある場合**は <kbd>⌘</kbd> <kbd>I</kbd> を押して `project.json` を含むフォルダを選びます。[Windows 版の素材](#assets)は後から設定できます。

<details>
<summary>どのフォルダを選ぶ？ 下の例では Aurora を選びます</summary>

```text
Aurora/
├── project.json
├── scene.pkg
└── preview.jpg
```

</details>

### ターミナルからワークショップを使う

新しい壁紙をダウンロードするには、アプリの**ワークショップ**でログインし、アカウントを記憶させてください。`WORKSHOP_ID` には作品 ID または Steam の作品 URL を指定します。

```sh
we="/Applications/Wallpaper Engine.app/Contents/MacOS/Wallpaper Engine"
"$we" workshop open --days 1
"$we" workshop list --days 7 --include "Audio responsive"
"$we" workshop list --sort recent --page 2
"$we" workshop apply "$WORKSHOP_ID"
"$we" workshop status "$WORKSHOP_ID"
```

既定では今週人気の**シーン**を表示します。人気順の期間は `--days` で指定します。並べ替えには `recent`、`updated`、`subscribed`、`rated` も使えます。動画には `--type video` を追加します。結果は JSON です。シーンの `apply` は最初のフレームを待ち、`status` は適用中の作品の診断を返します。詳しくは `workshop --help` を参照してください。

<a id="assets"></a>
## Windows 版の assets が必要なとき

Windows 版 Wallpaper Engine に付属する素材やエフェクトを使う壁紙があります。正しく表示されていれば設定は不要です。画像や効果が一部表示されない場合は、次の手順で素材をコピーしてください。複数の壁紙で共有できます。

1. Windows の Steam ライブラリで **Wallpaper Engine** を右クリックし、**管理 → ローカルファイルを閲覧** を選びます。
2. 開いた場所にある `assets` フォルダを丸ごと Mac にコピーします。保存先の例：`~/Pictures/Wallpaper Engine/assets/`。
3. 初回起動時に **Browse…** をクリックして `assets` を選びます。後から **Settings → General → Scene Renderer → Wallpaper Engine assets** でも変更できます。

<details>
<summary>アプリが開かない、壁紙がうまく表示されないとき</summary>

- **開発元を確認できないと表示される**：配布版はアドホック署名で、Apple の公証は受けていません。
- **フォルダを指定できない**：`assets` の中に `shaders/` があるか確認してください。保存場所を変えた場合は選び直します。
- **特定の壁紙だけ画像が欠ける**：フォルダ全体をコピーできたか確認してください。`project.json` と `scene.pkg` があれば、展開せずにそのフォルダを選べます。

</details>

<a id="other-wallpapers"></a>
## 静止画・動画・Web 壁紙

- **静止画の壁紙**：**File → Import → Import Image File** で PNG、JPEG、HEIC、HEIF、WebP を直接開きます。プロジェクトファイルは不要です。
- **動画・Web 壁紙**：シーンと同じように <kbd>⌘</kbd> <kbd>I</kbd> を押し、`project.json` のあるフォルダを選びます。

<a id="features"></a>
## マウスや音楽に反応する壁紙

**スクリプトによるボーンアニメーション**　SceneScript で髪や衣装の動きをリアルタイムに描画します。ドラッグに対応したシーンでは、マウスでオブジェクトを動かすと、その動きに合わせてアニメーションも変化します。

**パーティクルと視差**　マウスを動かすと、光の粒が尾を引いたり、手前と奥の景色が違う速さで動いたりします。演出は壁紙ごとに異なります。プレビュー画面で粒子の数、大きさ、速度、寿命を調整できます。

**音楽との連動**　音楽を流してスペクトラム表示のある壁紙を選び、初回にシステム音声の取得を許可します（macOS 14.2 以降）。スピーカーの音量を変えずにバーの振れ幅を調整するには、**Settings → General → Audio visualization input volume** を使います。

<a id="tools"></a>
<a id="dev"></a>
<details>
<summary><strong>開発者向け：ビルド、テスト、パッケージ作成</strong></summary>

macOS 14.2 以降の SDK を含む Xcode で `Wallpaper Engine for macOS.xcodeproj` を開きます。開発用に次のツールをインストールします。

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

**パフォーマンスの改善**：省エネモードでは、一部のシーン壁紙で GPU 負荷を自動的に軽減します。Pixel Exact モードに変更はありません。

上記のコマンドはリポジトリのルートで実行します。手元の壁紙を使う場合は[テストガイド](WallpaperEngineMacTests/README.md)をご覧ください。レンダラーは `scene.pkg` または展開済みの `scene.json` を読み込み、GLSL を Metal に変換し、JavaScriptCore でスクリプトを実行します。

[シーンの読み込み](Wallpaper%20Engine%20for%20macOS/Services/Scene/SceneLoader.swift) · [描画ループ](Wallpaper%20Engine%20for%20macOS/Services/Scene/SceneRenderer.swift) · [粒子のシミュレーション](Wallpaper%20Engine%20for%20macOS/Services/Scene/Particles/WEParticleSimulator.swift) · [音声解析](Wallpaper%20Engine%20for%20macOS/Services/Scene/Audio/WEAudioSpectrumComputation.swift)

Apple シリコン向け ZIP の作成には CMake と Ninja が必要です。次のスクリプトでツールをビルドし、ライセンスとともにアプリに組み込んで動作を確認します。

```sh
work=$(mktemp -d)
scripts/build-tools.sh "$work"
scripts/package-release.sh ".build/Xcode/Build/Products/Release/Wallpaper Engine.app" "$work" "$work/output"
scripts/test-bundle.sh "$work/output/dist/Wallpaper Engine.app"
```

アプリは毎日アップデートを確認します。「設定 → このアプリと更新」で手動確認や自動確認の停止ができます。リリースの手順は[更新の署名とテスト](docs/updates.md)をご覧ください。

</details>

<a id="credits"></a>
## 開発と謝辞

**アプリの基盤**には、[Haren Chen の macOS 用壁紙プレイヤー](https://github.com/haren724/wallpaper-player-mac)の UI、ライブラリ、プロジェクト読み込み処理の一部と、動画・Web 壁紙の再生コードを引き継いでいます。使用したのは `MrWindDog/wallpaper-engine-mac` に収録された版です。中国語翻訳を担当した 1ris_W と、初期のアイコンをデザインした Klaus Zhu に感謝します。

シーンの互換性を高めるため、以下のオープンソースプロジェクトを参考にしました。

- [linux-wallpaperengine](https://github.com/Almamu/linux-wallpaperengine)：テクスチャ、パーティクル、[共有素材の扱い](https://github.com/Almamu/linux-wallpaperengine#get-wallpaper-engine-assets)。
- [wallpaper-engine-kde-plugin](https://github.com/catsout/wallpaper-engine-kde-plugin)：デスクトップ統合とシーンバックエンドの構成。
- [wallpaper-scene-renderer](https://github.com/catsout/wallpaper-scene-renderer)：カメラ、マテリアル、シェーダー、描画動作。

[貢献者](AUTHORS.md) · [サードパーティに関する注記](THIRD_PARTY_NOTICES.md) · [GNU GPL v3](LICENSE)
