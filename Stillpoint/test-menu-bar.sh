#!/bin/zsh
set -eu
cd "${0:A:h}"
glass="../Shared/SharedGlass"
test_dir=$(mktemp -d "${TMPDIR:-/tmp}/stillpoint-menu-bar-tests.XXXXXX")
trap 'rm -rf "$test_dir"' EXIT
app="$test_dir/StillpointMenuBarTests.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Info.plist "$app/Contents/Info.plist"
plutil -replace CFBundleExecutable -string MenuBarTests "$app/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string "local.stillpoint.menu-bar-tests" "$app/Contents/Info.plist"
cp Resources/index.html "$app/Contents/Resources/index.html"
cp "$glass/WallpaperLens.metal" "$app/Contents/Resources/WallpaperLens.metal"
# Append tests in the same file to exercise private app routing without adding
# test hooks to the shipping app. Only the entry-point annotation is replaced.
sed '/^@main$/d' Sources/DeepWorkApp.swift > "$test_dir/MenuBarTests.swift"
cat Tests/MenuBarTests.swift >> "$test_dir/MenuBarTests.swift"
swiftc -parse-as-library -O -target "$(uname -m)-apple-macos14.0" \
  -module-cache-path "${TMPDIR:-/tmp}/deep-work-module-cache" \
  "$test_dir/MenuBarTests.swift" Sources/StillpointWindowController.swift \
  Sources/StillpointWindowContentView.swift "$glass"/*.swift "../Shared/SharedFocus/"*.swift "../Shared/SharedPlacement/"*.swift \
  -o "$app/Contents/MacOS/MenuBarTests"
codesign --force --sign - "$app"
"$app/Contents/MacOS/MenuBarTests"
