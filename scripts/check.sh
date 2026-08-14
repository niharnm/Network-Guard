#!/bin/zsh

set -euo pipefail

project_dir="${0:A:h:h}"

/bin/zsh -n "$project_dir/Resources/Network Guard.command"
/usr/bin/plutil -lint "$project_dir/Info.plist"
xcrun swiftc \
  -parse-as-library \
  -typecheck \
  -framework AppKit \
  -framework ServiceManagement \
  "$project_dir/Sources/NetworkGuard.swift"

if /usr/bin/grep -RInE '/Users/[[:alnum:]_.-]+/' \
  "$project_dir/Sources" "$project_dir/Resources" "$project_dir/Info.plist"; then
  /bin/echo "Private machine-specific text was found." >&2
  exit 1
fi

/bin/echo "Checks passed."
