#!/bin/zsh

set -euo pipefail

project_dir="${0:A:h:h}"
build_dir="$project_dir/build"
app_path="$build_dir/Network Guard.app"

if [[ -e "$app_path" ]]; then
  [[ "$app_path" == "$project_dir/build/Network Guard.app" ]] || {
    /bin/echo "Refusing to clear an unexpected build path." >&2
    exit 1
  }
  /bin/rm -rf "$app_path"
fi

/bin/mkdir -p "$app_path/Contents/MacOS" "$app_path/Contents/Resources"

xcrun swiftc \
  -parse-as-library \
  -framework AppKit \
  -framework ServiceManagement \
  -o "$app_path/Contents/MacOS/NetworkGuard" \
  "$project_dir/Sources/NetworkGuard.swift"

/bin/cp "$project_dir/Info.plist" "$app_path/Contents/Info.plist"
/bin/cp "$project_dir/Resources/Network Guard.command" "$app_path/Contents/Resources/Network Guard.command"
/bin/chmod 755 "$app_path/Contents/MacOS/NetworkGuard" "$app_path/Contents/Resources/Network Guard.command"

/usr/bin/codesign --force --deep --sign - "$app_path"
/usr/bin/codesign --verify --deep --strict "$app_path"
/bin/echo "Built $app_path"
