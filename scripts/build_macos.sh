#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
usage() { echo "Usage: bash scripts/build_macos.sh --target {x86_64,aarch64}-apple-darwin [--run-tests]" >&2; exit 2; }
target=
tests=0
while (($#)); do
  case "$1" in
    --target) [[ $# -ge 2 && -z "$target" && -n "$2" ]] || usage; target=$2; shift 2 ;;
    --run-tests) [[ $tests == 0 ]] || usage; tests=1; shift ;;
    --feature)
      [[ $# -ge 2 ]] || usage
      case "$2" in
        ocr|recording) echo "Feature not implemented: $2" >&2; exit 2 ;;
        *) usage ;;
      esac ;;
    *) usage ;;
  esac
done
case "$target" in
  x86_64-apple-darwin) arch=x86_64 ;;
  aarch64-apple-darwin) arch=arm64 ;;
  *) usage ;;
esac
[[ "$(uname -s)" == Darwin ]] || usage
case "${SIGHTPARCEL_DEVICE_TESTS:-0}:$tests" in
  0:0|0:1|1:1) ;;
  *) usage ;;
esac
if [[ $tests == 1 ]]; then
  [[ "$(uname -m)" == "$arch" && "$(sysctl -in sysctl.proc_translated)" != 1 ]] ||
    { echo 'Native hardware required for --run-tests' >&2; exit 2; }
fi
export PATH="$(dirname "$(rustup which rustc)"):$PATH"
export CARGO_BUILD_JOBS=1 MACOSX_DEPLOYMENT_TARGET=14.0
sdk=$(xcrun --sdk macosx --show-sdk-path)
triple="$arch-apple-macosx14.0"
out="$PWD/target/macos/$target"
app="$out/SightParcel.app"
mkdir -p "$app/Contents/MacOS"
xcrun swiftc --version
xcrun --sdk macosx --show-sdk-version
xcrun swiftc -help >"$out/swift-help.txt"
grep -E '^[[:space:]]+-j ' "$out/swift-help.txt"
cargo metadata --locked --no-deps --format-version 1 >"$out/metadata.json"
python3 - "$out/metadata.json" "$app/Contents/Info.plist" <<'PY'
import json, os, plistlib, re, sys
packages = json.load(open(sys.argv[1]))["packages"]
version, = [p["version"] for p in packages if p["name"] == "sightparcel-ffi"]
short = re.fullmatch(r"(\d+\.\d+\.\d+)(?:[-+].*)?", version)[1]
build = os.environ.get("SIGHTPARCEL_BUILD_NUMBER", "1")
if not re.fullmatch(r"[1-9][0-9]{0,3}", build):
    sys.exit("Invalid numeric build number")
with open("hosts/macos/Info.plist", "rb") as source:
    info = plistlib.load(source)
info.update(CFBundleShortVersionString=short, CFBundleVersion=build, SightParcelVersion=version)
with open(sys.argv[2], "wb") as output:
    plistlib.dump(info, output)
with open(sys.argv[2], "rb") as output:
    product = plistlib.load(output)
expected = dict(CFBundleIdentifier="io.github.dongyaotalk.sightparcel", CFBundleExecutable="SightParcel",
                CFBundleIconFile="SightParcel.icns",
                LSMinimumSystemVersion="14.0", CFBundleShortVersionString=short,
                CFBundleVersion=build, SightParcelVersion=version)
if any(product.get(key) != value for key, value in expected.items()):
    sys.exit("Unexpected bundle metadata")
print("Verified bundle", short, version, build)
PY
plutil -lint "$app/Contents/Info.plist"
install_icons() {
  local resources="$1/Resources"
  mkdir -p "$resources"
  cp hosts/macos/Resources/{SightParcel.icns,SightParcelTemplate.svg} "$resources/"
}
install_icons "$app/Contents"
bundles=("$app")
libdir="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["target_directory"])' "$out/metadata.json")/$target/release"
cargo build --locked --release -p sightparcel-ffi --target "$target"
cargo rustc --locked --release -p sightparcel-ffi --target "$target" -- --print native-static-libs 2>&1 | tee "$out/link.txt"
flags=$(sed -n 's/^.*native-static-libs: //p' "$out/link.txt" | tail -1)
[[ -n "$flags" ]] || { echo 'No native library list' >&2; exit 1; }
read -r -a native <<< "$flags"
archive="$libdir/libsightparcel_ffi.a"
file "$archive"
[[ "$(xcrun lipo -archs "$archive")" == "$arch" ]]
[[ -s "$libdir/libsightparcel_ffi.rlib" ]]
link=(-L "$libdir" -lsightparcel_ffi "${native[@]}")
header=crates/capture-ffi/include/capture_ffi.h
src=hosts/macos/Sources/CaptureApp
testdir=hosts/macos/Tests
shared=("$src/Localization.swift" "$src/ToolbarControls.swift" "$src/StatusMenu.swift" "$src/Bridge.swift" "$src/DisplayBridge.swift" "$src/EditorBridge.swift" "$src/InlineAnnotation.swift" "$src/TextMask.swift" "$src/EditorCanvas.swift" "$src/Editor.swift" "$src/PinBridge.swift" "$src/Pin.swift" "$src/ScrollBridge.swift" "$src/ScrollCapture.swift" "$src/CaptureWorker.swift" "$src/Coordinates.swift"
        "$src/ScreenCapture.swift" "$src/Clipboard.swift")
ui=("$src/AppDelegate.swift" "$src/Permissions.swift" "$src/Hotkey.swift" "$src/Overlay.swift")
swift=(xcrun --sdk macosx swiftc -swift-version 5 -j 1 -O -whole-module-optimization -target "$triple" -sdk "$sdk"
       -import-objc-header "$header" -framework AppKit -framework ScreenCaptureKit -framework Carbon)
exe="$app/Contents/MacOS/SightParcel"
"${swift[@]}" "$src/main.swift" "${ui[@]}" "${shared[@]}" "${link[@]}" -o "$exe"
xcrun --sdk macosx clang -target "$triple" -isysroot "$sdk" -std=c11 -Wall -Wextra -Werror \
    -I crates/capture-ffi/include "$testdir/AbiHarness.c" "${link[@]}" -o "$out/AbiHarness"
"${swift[@]}" -parse-as-library "${shared[@]}" "$src/Overlay.swift" "$testdir/OverlayTests.swift" "$testdir/MenuToolbarTests.swift" "$testdir/BridgeHarness.swift" \
    "$testdir/EditorTests.swift" "$testdir/PinTests.swift" "$testdir/CoordinateTests.swift" "$testdir/DisplayTests.swift" "$testdir/ScrollCaptureTests.swift" "$testdir/LifetimeTests.swift" "${link[@]}" -o "$out/BridgeHarness"
for binary in "$exe" "$out/AbiHarness" "$out/BridgeHarness"; do
  file "$binary"
  actual=$(xcrun lipo -archs "$binary")
  echo "Verified architecture $actual"
  [[ "$actual" == "$arch" ]]
  xcrun otool -L "$binary" > "$out/$(basename "$binary").libraries"
done
cat "$out/SightParcel.libraries" | tee "$out/libraries.txt"
if grep -E '/(AVFoundation|Vision|VideoToolbox)\.framework/' "$out/libraries.txt"; then
  echo 'Unexpected optional framework' >&2
  exit 1
fi
if [[ ${SIGHTPARCEL_DEVICE_TESTS:-0} == 1 ]]; then
  [[ $tests == 1 ]] || usage
  device_app="$out/Device/SightParcel-DeviceTest.app"
  device="$device_app/Contents"
  mkdir -p "$device/MacOS"
  cp "$app/Contents/Info.plist" "$device/Info.plist"
  plutil -replace CFBundleIdentifier -string io.github.dongyaotalk.sightparcel.devicetest "$device/Info.plist"
  plutil -replace CFBundleName -string SightParcel-DeviceTest "$device/Info.plist"
  plutil -replace CFBundleDisplayName -string SightParcel-DeviceTest "$device/Info.plist"
  plutil -replace CFBundleExecutable -string SightParcel-DeviceTest "$device/Info.plist"
  plutil -lint "$device/Info.plist"
  install_icons "$device"
  bundles+=("$device_app")
  "${swift[@]}" -D DEVICE_TRIALS "$src/main.swift" "${ui[@]}" "${shared[@]}" \
      "$testdir/BridgeHarness.swift" "$testdir/EditorProbe.swift" "$testdir/PinProbe.swift" "$testdir/DisplayProbe.swift" "$testdir/ScrollProbe.swift" "${link[@]}" -o "$device/MacOS/SightParcel-DeviceTest"
  [[ "$(xcrun lipo -archs "$device/MacOS/SightParcel-DeviceTest")" == "$arch" ]]
fi
if [[ $tests == 1 ]]; then
  xcrun swift - "${bundles[@]}" <<'SWIFT'
import AppKit
for path in CommandLine.arguments.dropFirst() {
    guard let bundle = Bundle(path: path),
          let name = bundle.object(forInfoDictionaryKey: "CFBundleIconFile") as? String,
          let locs = bundle.object(forInfoDictionaryKey: "CFBundleLocalizations") as? [String],
          locs == ["en", "zh-Hans"],
          let url = bundle.url(forResource: name, withExtension: nil),
          let icon = NSImage(contentsOf: url), icon.isValid,
          let menuURL = bundle.url(forResource: "SightParcelTemplate", withExtension: "svg"),
          let menu = NSImage(contentsOf: menuURL), menu.isValid,
          menu.size == NSSize(width: 18, height: 18),
          let resDir = bundle.resourceURL,
          let items = try? FileManager.default.contentsOfDirectory(atPath: resDir.path),
          items.sorted() == ["SightParcel.icns", "SightParcelTemplate.svg"] else {
        fatalError("Invalid app icon, localizations or resource inventory in \(path)")
    }
    print("Verified app icon, localizations and resources in \(path)")
}
SWIFT
  cargo clippy --locked -p sightparcel-ffi --target "$target" --all-targets -- -D warnings
  cargo test --locked -p sightparcel-ffi --target "$target" -- --test-threads=1
  "$out/AbiHarness"
  "$out/BridgeHarness"
else
  echo "Build only for $target"
fi
