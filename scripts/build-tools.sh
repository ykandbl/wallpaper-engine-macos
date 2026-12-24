#!/bin/bash
# Build relocatable helper executables. Pass a scratch directory outside the checkout.
set -euo pipefail
mkdir -p "${1:?Usage: build-tools.sh OUTPUT_DIRECTORY}"
cd "$1"
fetch() {
  if [[ ! -f "$1" ]]; then
    curl -fsSL --retry 3 "https://codeload.github.com/KhronosGroup/$2/tar.gz/refs/tags/$3" -o "$1.part"
    mv "$1.part" "$1"
  fi
  echo "$4  $1" | shasum -a 256 -c -
  tar -xzf "$1"
}
fetch g.tar.gz glslang 16.3.0 efff5a15258dce1ca2d323bf64c974f5fca03778174615dbc30c8d36db645bf5
fetch c.tar.gz SPIRV-Cross vulkan-sdk-1.4.350.0 fbf9bee521545557357679173d39787a954bd8187e4b2fcaa09044c70201b434
args=(-G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_DEPLOYMENT_TARGET=13.0 -DCMAKE_OSX_ARCHITECTURES=arm64 -DBUILD_SHARED_LIBS=OFF "-DCMAKE_CXX_FLAGS=-ffile-prefix-map=$PWD=/build")
cmake -S glslang-16.3.0 -B build-g "${args[@]}" -DENABLE_OPT=OFF -DENABLE_HLSL=OFF -DGLSLANG_TESTS=OFF
cmake --build build-g --target glslang-standalone -j 7
cmake -S SPIRV-Cross-vulkan-sdk-1.4.350.0 -B build-c "${args[@]}" -DSPIRV_CROSS_ENABLE_TESTS=OFF -DSPIRV_CROSS_SHARED=OFF
cmake --build build-c --target spirv-cross -j 7
mkdir -p Helpers Licenses
install -m755 build-g/StandAlone/glslang Helpers/glslangValidator
install -m755 build-c/spirv-cross Helpers/spirv-cross
cp glslang-16.3.0/LICENSE.txt Licenses/glslang.txt
cp SPIRV-Cross-vulkan-sdk-1.4.350.0/LICENSE Licenses/SPIRV-Cross.txt
cp -R SPIRV-Cross-vulkan-sdk-1.4.350.0/LICENSES Licenses/SPIRV-Cross
for tool in Helpers/*; do
  strip -S "$tool"
  codesign -f -s - --options runtime "$tool"
  otool -L "$tool"
done
