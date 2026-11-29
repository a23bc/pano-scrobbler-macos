#!/bin/bash
set -euo pipefail

script_dir="$(cd "$(dirname "$0")" && pwd)"
repo_dir="$(cd "$script_dir/../.." && pwd)"
target_arch="${3:-$(uname -m)}"
case "$target_arch" in
    arm64) arch=arm64 ;;
    x86_64) arch=x64 ;;
    *) printf 'Unsupported macOS architecture\n' >&2; exit 1 ;;
esac
output_dir="${1:-$repo_dir/desktopApp/build/native-libs/macos-$arch}"
icon_file="${2:-$repo_dir/desktopApp/build/macos/Pano.icns}"
jdk_home="${JAVA_HOME:-$(/usr/libexec/java_home)}"
mkdir -p "$output_dir" "$(dirname "$icon_file")"

xcrun clang++ -std=c++17 -fobjc-arc -fblocks -dynamiclib \
    -arch "$target_arch" \
    -mmacosx-version-min=14.0 -Wall -Wextra -Werror \
    -Wno-unused-parameter \
    -I"$jdk_home/include" -I"$jdk_home/include/darwin" \
    -framework AppKit -framework WebKit -framework UserNotifications \
    -framework IOKit -framework Network \
    "$script_dir/PanoMacOS.mm" -o "$output_dir/libpano_native_components.dylib"
cp "$script_dir/player.js" "$output_dir/player.js"

iconset="$(mktemp -d)/Pano.iconset"
mkdir -p "$iconset"
trap 'rm -rf "$(dirname "$iconset")"' EXIT
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$repo_dir/fastlane/metadata/android/en-US/images/icon.png" \
        --out "$iconset/icon_${size}x${size}.png" >/dev/null
    double_size=$((size * 2))
    sips -z "$double_size" "$double_size" "$repo_dir/fastlane/metadata/android/en-US/images/icon.png" \
        --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$icon_file"
printf 'Built macOS %s integration: %s\n' "$arch" "$output_dir"
