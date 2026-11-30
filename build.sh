#!/bin/bash
set -euo pipefail

cd -- "$(dirname -- "$0")"
swift build --configuration release --product ProControllerCapture
bin_dir=$(swift build --configuration release --show-bin-path)
app_path="$PWD/dist/手柄截图.app"
contents_path="$app_path/Contents"
icon_info="$bin_dir/AppIcon-Info.plist"
minimum_macos=$(plutil -extract LSMinimumSystemVersion raw -o - Info.plist)

mkdir -p "$contents_path/MacOS" "$contents_path/Resources"
xcrun actool --compile "$contents_path/Resources" \
    --platform macosx --target-device mac --minimum-deployment-target "$minimum_macos" \
    --app-icon AppIcon --output-partial-info-plist "$icon_info" \
    --output-format human-readable-text --warnings --errors AppIcon.icon
install -m 755 "$bin_dir/ProControllerCapture" "$contents_path/MacOS/ProControllerCapture"
install -m 644 Info.plist "$contents_path/Info.plist"
/usr/libexec/PlistBuddy -c "Merge \"$icon_info\"" "$contents_path/Info.plist"
codesign --force --sign "${CODE_SIGN_IDENTITY:-Apple Development}" "$app_path"
printf '%s\n' "$app_path"
