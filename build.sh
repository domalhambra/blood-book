#!/bin/zsh
# Builds build/BloodBook.app (or the path you give) and signs it for this Mac.
set -e
cd "$(dirname "$0")"
app=${1:-build/BloodBook.app}
# Opening an app that is already running only brings the old version forward.
if pgrep -qf "$PWD/build/[^/]*.app/Contents/MacOS/"; then
  echo "BloodBook is open. Choose Quit in its menu bar menu, then run this again."
  exit 1
fi
engine=${WHISPER_BLOOD:-$HOME/Developer/whisper.blood}   # needs the `listen` command
models="$HOME/Library/Application Support/Notebook/models"
mkdir -p $app/Contents/MacOS $app/Contents/Resources "$models"
[ -f "$models/ggml-base.en.bin" ] || cp -c "$engine/models/ggml-base.en.bin" "$models/"
rm -f $app/Contents/Resources/whisper_blood
cp "$engine/whisper_blood" $app/Contents/Resources/
cp src/corrector.py assets/BloodBook.icns $app/Contents/Resources/
# Speaker labels. The model comes from FluidAudio: huggingface.co/FluidInference/diar-streaming-sortformer-coreml
(cd speakers && swift build -c release 2>&1 | grep -E 'error|warning: unre' || true)
rm -f $app/Contents/Resources/speakers
cp speakers/.build/release/speakers $app/Contents/Resources/
sortformer="$HOME/Library/Application Support/FluidAudio/Models/sortformer/v3/fp16/Sortformer_v2.1.mlmodelc"
[ -d "$models/Sortformer_v2.1.mlmodelc" ] || cp -Rc "$sortformer" "$models/" || echo "no speaker model: labels are off"
# The corrector runs on Python with mlx-whisper. Without it the app keeps the quick reading.
python=$BLOODBOOK_PYTHON
for p in python3 /Library/Frameworks/Python.framework/Versions/*/bin/python3(N); do
  [ -z "$python" ] && $p -c "import mlx_whisper" 2>/dev/null && python=$(command -v $p)
done
[ -z "$python" ] && echo "no Python with mlx-whisper: corrections are off"
"${BLOOD:-$HOME/.blood/bin/blood}" build bloodbook.main -o build/bloodbook
rm -f $app/Contents/MacOS/BloodBook
cp build/bloodbook $app/Contents/MacOS/BloodBook
cat > $app/Contents/Info.plist <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.voice-notebook</string>
<key>CFBundleName</key><string>BloodBook</string>
<key>CFBundleIconFile</key><string>BloodBook</string>
<key>CFBundleExecutable</key><string>BloodBook</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1</string>
<key>LSMinimumSystemVersion</key><string>14.4</string>
<key>BloodBookPython</key><string>$python</string>
<key>NSMicrophoneUsageDescription</key><string>BloodBook turns what you say into text on this Mac.</string>
<key>NSAudioCaptureUsageDescription</key><string>BloodBook turns what your Mac is playing into text on this Mac.</string>
<key>NSDocumentsFolderUsageDescription</key><string>Your notes are kept in Documents, in a folder called Notebook.</string>
</dict></plist>
P
# The same certificate each time, so macOS remembers the permissions you gave.
for id in $(security find-identity -v -p codesigning | awk '/Apple Development/ { print $2 }') -; do
  codesign -f -s $id $app/Contents/Resources/whisper_blood $app/Contents/Resources/speakers $app 2>/dev/null || continue
  codesign --verify --deep $app 2>/dev/null && break
done
[ "$id" = - ] && echo "no working certificate: macOS will ask for permissions again after each build"
echo "built $app"
