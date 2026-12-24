#!/bin/bash
# Package a Release build with the output of build-tools.sh. Run from the repository root.
set -euo pipefail
name="Wallpaper Engine for macOS"
src="${1:?Pass the .app, tools directory and empty output directory}"
tools="${2:?Missing tools directory}"
out="${3:?Missing output directory}"
mkdir "$out"
mkdir "$out/dist"
app="$out/dist/$name.app"
ditto --norsrc --noextattr "$src" "$app"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
test "$(lipo -archs "$app/Contents/MacOS/$name")" = arm64
mkdir "$app/Contents/Helpers"
for tool in glslangValidator spirv-cross; do
  dst="$app/Contents/Helpers/$tool"
  install -m755 "$tools/Helpers/$tool" "$dst"
  test "$(lipo -archs "$dst")" = arm64
  otool -L "$dst" | awk 'NR>1 && $1 !~ /^\/usr\/lib\// { exit 1 }'
  codesign --verify --strict "$dst"
done
cp -R "$tools/Licenses" "$app/Contents/Resources/ShaderLicenses"
cp LICENSE AUTHORS.md THIRD_PARTY_NOTICES.md "$out/dist/"
strip -S "$app/Contents/MacOS/$name"
plutil -create xml1 "$out/signing.plist"
plutil -insert 'com\.apple\.security\.device\.audio-input' -bool YES "$out/signing.plist"
codesign -f -s - --options runtime --entitlements "$out/signing.plist" "$app"
codesign --verify --strict --deep "$app"
pkg="Wallpaper-Engine-for-macOS-$version-arm64.zip"
(cd "$out/dist" && /usr/bin/zip -q -ry -X "../$pkg" .)
(cd "$out" && shasum -a 256 "$pkg" > SHA256SUMS.txt && cat SHA256SUMS.txt)
