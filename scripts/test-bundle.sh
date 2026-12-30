#!/bin/bash
# Run from repository root on a Metal-capable Mac with Xcode.
set -euo pipefail
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
root="$tmp/Shader Test.app/Contents"
mkdir -p "$root/MacOS" "$root/Helpers"
for tool in glslangValidator spirv-cross; do
  cp "$1/Contents/Helpers/$tool" "$root/Helpers/"
done
cat > "$tmp/main.swift" <<'SWIFT'
import Foundation
import Metal
let cache = URL(fileURLWithPath: CommandLine.arguments[1])
let renderer = ShaderTranspiler(device: MTLCreateSystemDefaultDevice()!, cacheURL: cache)
if CommandLine.arguments.contains("--missing") {
    precondition(!renderer.toolsAvailable)
    print("PASS: incomplete bundle rejected instead of falling back to Homebrew")
    exit(0)
}
precondition(renderer.toolsAvailable)
let pair = try renderer.transpilePair(
    vertex: .init(glsl330Source: "#version 330\nvoid main(){gl_Position=vec4(0,0,0,1);}", stage: .vertex, cacheKey: "vert"),
    fragment: .init(glsl330Source: "#version 330\nout vec4 color; void main(){color=vec4(1);}", stage: .fragment, cacheKey: "frag"))
precondition(!pair.vertex.functionNames.isEmpty && !pair.fragment.functionNames.isEmpty)
// Exercise the bundled compiler's actual diagnostics, not just synthetic strings.
for (key, expression) in [("swizzle", "a.xxx"), ("broadcast", "mix(a, vec3(1), a)")] {
    let shader = "#version 330\nout vec4 color; void main(){float a=0.5; color=vec4(\(expression),1);}"
    let library = try renderer.transpile(.init(glsl330Source: shader, stage: .fragment, cacheKey: key))
    precondition(!library.functionNames.isEmpty)
}
print("PASS: cold GLSL → SPIR-V → MSL → Metal", pair.vertex.functionNames, pair.fragment.functionNames)
SWIFT
src="Wallpaper Engine for macOS/Services/Scene/Shader"
xcrun swiftc "$tmp/main.swift" "$src"/{ShaderTranspiler,ShaderTranspileError,WEShaderVaryingLinker,WPEShaderPreprocessor}.swift -o "$root/MacOS/Probe"
PATH=/usr/bin:/bin "$root/MacOS/Probe" "$tmp/cache"
rm "$root/Helpers/spirv-cross"
"$root/MacOS/Probe" "$tmp/cache" --missing
