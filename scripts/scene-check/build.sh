#!/bin/bash
# Compile the real renderer without modifying the checkout or signing a desktop app.
set -euo pipefail
src="$1"; work="$2"; helpers="$3"
name="Wallpaper Engine for macOS"
here="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$work"/{source,home}
export HOME="$work/home" CFFIXED_USER_HOME="$work/home"
for part in "$name" "$name.xcodeproj" Wallpaper-Engine-for-macOS-Info.plist; do
  ditto "$src/$part" "$work/source/$part"
done
cp "$here/main.swift" "$work/source/$name/main.swift"
cd "$work/source"
cat >> "$name/Services/Scene/SceneRenderer.swift" <<'SWIFT'

// Test only: wait for the preceding buffers on the renderer's own queue.
extension SceneRenderer {
    func drainForCheck() async -> Bool {
        guard let fence = commandQueue.makeCommandBuffer() else { return false }
        return await withCheckedContinuation { completion in
            fence.addCompletedHandler { buffer in completion.resume(returning: buffer.status == .completed) }
            fence.commit()
        }
    }
}
SWIFT
xcodebuild -project "$name.xcodeproj" -scheme "$name" -configuration Release -destination 'platform=macOS' \
  -derivedDataPath "$work/build" -disableAutomaticPackageResolution COMPILER_INDEX_STORE_ENABLE=NO \
  SWIFT_COMPILATION_MODE=singlefile PRODUCT_BUNDLE_IDENTIFIER=org.openwallpaperengine.mac.scenecheck \
  ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO build
app="$work/build/Build/Products/Release/Wallpaper Engine.app"
mkdir -p "$app/Contents/Helpers"
for tool in glslangValidator spirv-cross; do
  install -m755 "$helpers/$tool" "$app/Contents/Helpers/$tool"
done
