#!/bin/zsh
set -eu
cd "${0:A:h}"
glass="../Shared/SharedGlass"
test_dir=$(mktemp -d "${TMPDIR:-/tmp}/stillpoint-glass-tests.XXXXXX")
trap 'rm -rf "$test_dir"' EXIT
cp "$glass/WallpaperLens.metal" "$test_dir/WallpaperLens.metal"
swiftc -O -module-cache-path "${TMPDIR:-/tmp}/deep-work-module-cache" \
  "$glass"/*.swift Sources/StillpointWindowContentView.swift Tests/GlassIntegrationTests.swift \
  -o "$test_dir/GlassIntegrationTests"
"$test_dir/GlassIntegrationTests" Resources/index.html
swiftc -O -module-cache-path "${TMPDIR:-/tmp}/deep-work-module-cache" \
  Tests/RecurringObjectivesTests.swift -o "$test_dir/RecurringObjectivesTests"
"$test_dir/RecurringObjectivesTests" Resources/index.html
