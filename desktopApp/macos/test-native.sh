#!/bin/bash
set -euo pipefail
script_dir="$(cd "$(dirname "$0")" && pwd)"
test_dir="$(mktemp -d /tmp/pano-macos-tests.XXXXXX)"
trap 'rm -rf "$test_dir"' EXIT
export JAVA_HOME="${JAVA_HOME:-$(/usr/libexec/java_home)}"
export TMPDIR="$test_dir/tmp/"
mkdir -p "$TMPDIR" "$test_dir/data 测试"
bash "$script_dir/build-native.sh" "$test_dir/native" "$test_dir/Pano.icns"
"$JAVA_HOME/bin/javac" -d "$test_dir/classes" "$script_dir/tests/"*.java
"$JAVA_HOME/bin/java" --enable-native-access=ALL-UNNAMED -Xcheck:jni \
    -cp "$test_dir/classes" com.arn.scrobble.PanoNativeComponents \
    "$test_dir/native/libpano_native_components.dylib" "$test_dir/data 测试"
osascript -l JavaScript "$script_dir/tests/player.test.js" "$script_dir/player.js"
