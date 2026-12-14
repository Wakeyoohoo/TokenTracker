#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."
if [[ $# -lt 2 || $# -gt 3 ]]; then
  print -u2 'Usage: scripts/render_menu_preview.sh <built TokenTracker.app> <output PNG> [--always-scrollbars]'
  exit 1
fi
task_preview_dir=$(mktemp -d "${TMPDIR:-/private/tmp}/tokentracker-preview.XXXXXX")
trap 'rm -rf "$task_preview_dir"' EXIT
mkdir -p "$task_preview_dir/Preview.app/Contents/MacOS" "$task_preview_dir/Preview.app/Contents/Resources"
cp "$1/Contents/Resources/Assets.car" "$task_preview_dir/Preview.app/Contents/Resources/Assets.car"
cat > "$task_preview_dir/Preview.app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>Preview</string><key>CFBundleIdentifier</key><string>local.tokentracker.fixture-preview</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
PLIST
xcrun swiftc -parse-as-library -module-cache-path "$task_preview_dir/modules" \
  TokenTracker/Models/ProviderConfig.swift TokenTracker/Models/UsageData.swift \
  TokenTracker/Utilities/Extensions.swift TokenTracker/Utilities/ProviderBrandIcon.swift \
  TokenTracker/Utilities/StatusBarRenderer.swift TokenTracker/Views/ProviderCardView.swift TokenTracker/Views/MenuBarView.swift \
  Tests/MenuBarPreview.swift -o "$task_preview_dir/Preview.app/Contents/MacOS/Preview"
"$task_preview_dir/Preview.app/Contents/MacOS/Preview" "$2" "${3:-}"
