#!/bin/zsh
set -eu
cd "${0:A:h}"
app="../Stillpoint.app"
# Compile the shared glass renderer and shader.
glass="../Shared/SharedGlass"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
swiftc -parse-as-library -O -target "$(uname -m)-apple-macos14.0" \
  -module-cache-path "${TMPDIR:-/tmp}/deep-work-module-cache" \
  Sources/DeepWorkApp.swift Sources/StillpointWindowController.swift Sources/StillpointWindowContentView.swift "$glass"/*.swift "../Shared/SharedFocus/"*.swift "../Shared/SharedPlacement/"*.swift \
  -o "$app/Contents/MacOS/DeepWork"
cp Info.plist "$app/Contents/Info.plist"
printf 'APPL????' > "$app/Contents/PkgInfo"
cp Resources/index.html "$app/Contents/Resources/index.html"
cp Resources/Stillpoint.icns "$app/Contents/Resources/Stillpoint.icns"
cp "$glass/WallpaperLens.metal" "$app/Contents/Resources/WallpaperLens.metal"
codesign --force --sign - "$app"
