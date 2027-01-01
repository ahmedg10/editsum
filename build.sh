#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
app="${1:-$PWD/Editsum.app}"
if [[ -e "$app" || -L "$app" ]]; then
    echo "Choose an unused output path; $app already exists." >&2
    exit 1
fi
python="$(python3 -B -c 'import sys; print(sys.executable)')"
"$python" -B -c 'import media; print("FFmpeg", media.imageio_ffmpeg.get_ffmpeg_version())'
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
bundle="$tmp/Editsum.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
swiftc -swift-version 6 -target arm64-apple-macosx14.0 -parse-as-library -O Project.swift Shortcuts.swift VideoEdit.swift -o "$bundle/Contents/MacOS/VideoEdit"
"$python" -B icon.py "$tmp/VideoEdit.iconset"
iconutil -c icns "$tmp/VideoEdit.iconset" -o "$bundle/Contents/Resources/VideoEdit.icns"
cp Info.plist "$bundle/Contents/"
plutil -insert EditsumPython -string "$python" "$bundle/Contents/Info.plist"
cp video-edit projects.py media.py Guide.html "$bundle/Contents/Resources/"
codesign --force --sign - --timestamp=none "$bundle"
codesign --verify --strict --deep "$bundle"
mkdir "$app"
mv "$bundle/Contents" "$app/"
echo "$app"
