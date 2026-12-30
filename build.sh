#!/bin/zsh
# Builds build/Notebook.app and signs it for this Mac only.
set -e
cd "$(dirname "$0")"
app=build/Notebook.app
mkdir -p $app/Contents/MacOS
"${BLOOD:-$HOME/.blood/bin/blood}" build notebook.main -o build/notebook
rm -f $app/Contents/MacOS/Notebook
cp build/notebook $app/Contents/MacOS/Notebook
cat > $app/Contents/Info.plist <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.voice-notebook</string>
<key>CFBundleName</key><string>Notebook</string>
<key>CFBundleExecutable</key><string>Notebook</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1</string>
<key>LSMinimumSystemVersion</key><string>14.4</string>
<key>NSDocumentsFolderUsageDescription</key><string>Your notes are kept in Documents, in a folder called Notebook.</string>
</dict></plist>
P
codesign -s - -f $app 2>/dev/null
echo "built $app"
