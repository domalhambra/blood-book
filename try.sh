#!/bin/zsh
# Runs a self-test on made-up notes in build/try, and photographs it. Real notes are never touched.
#   ./try.sh look             pictures of each state: build/try/<state>.png
#   ./try.sh drag             the capsule dragged out and put back
#   ./try.sh desk             the menus, the bar of a recording, hovering
#   ./try.sh dictate          hold-to-dictate states, undo, kept, esc, short press, Ask
#   ./try.sh quit             closing the window, bringing it back, and quitting
#   ./try.sh names|marks      the naming and highlight self-tests
# It borrows the speech helpers from an app built before (BLOODBOOK_APP).
set -e
cd "$(dirname "$0")"
from=${BLOODBOOK_APP:-build/BloodBook.app}
[ -d "$from" ] || { echo "Run build.sh first, or point BLOODBOOK_APP at a built app."; exit 1; }
app=build/try/Try.app; notes=$PWD/build/try/notes; log=build/try/log
rm -rf build/try; mkdir -p $notes/audio
"${BLOOD:-$HOME/.blood/bin/blood}" build bloodbook.main -o build/bloodbook
cp -Rc $from $app; rm $app/Contents/MacOS/BloodBook; cp build/bloodbook $app/Contents/MacOS/BloodBook
codesign -f -s - $app 2>/dev/null
python3 - $notes <<'P'
import os, sys, time
d = sys.argv[1]
talk = "[Audio from Listen, Dec 30 at 5.13 PM](audio/2026-12-30-171300-listen.aac)\n\n" + "\n\n".join([
    "[0:00] **Ann Lee:** Bring the window light in from the left, and keep the neg close, because the shadow side is where the shape comes from.",
    "[1:05] **Speaker 2:** So the window ==does everything?==",
    "[1:09] **Chris:** ==Not everything.== It is the primary source, and the lamp only helps. A café with “north light” is easier.",
    *["[%d:%02d] **%s:** Three locations near the river. The barn has the best light, and it holds until about four in the afternoon." % (2 + i, 7 * i, ["Ann Lee", "Speaker 2"][i % 2]) for i in range(8)]])
L = [("Talk", talk, 5), ("Attention as a budget", "Saying yes costs attention before it costs time.\n\n## Later\n\n- Try a week of **no** first.", 600),
     ("Window light, overcast", "# Window light\n\n> The window is the primary source.", 7200), ("Wine country scout", "Three locations near the river.", 86400 * 3),
     ("Café notes ☕️", "Accents and “curly quotes” should survive.", 86400 * 9), ("Words for Cinematography", "neg\nND\ntext scout -> tech scout", 86400 * 40)]
L += [("Sample note %02d" % i, "Filler text number %d." % i, 86400 * (100 + i)) for i in range(14)]
for t, b, a in L:
    p = os.path.join(d, t + ".md"); open(p, "w").write(b); os.utime(p, (time.time() - a,) * 2)
P
/usr/bin/afconvert -f adts -d aac /System/Library/Sounds/Submarine.aiff $notes/audio/2026-12-30-171300-listen.aac 2>/dev/null || true
wav=""
if [ "$1" = "dictate" ]; then
  if [ -n "$DICTATE_WAV" ]; then
    wav="$DICTATE_WAV"
  else
    wav="$PWD/build/try/dictate.wav"
    say -o "$wav" --data-format=LEI16@16000 "Can we see the barn before four? The north light goes flat after that, and I want to look at the big doors with the neg up."
  fi
fi
env BLOODBOOK_DIR=$notes ${wav:+BLOODBOOK_TEST_WAV=$wav} $app/Contents/MacOS/BloodBook selftest $1 2> $log &
p=$!; seen=0
while kill -0 $p 2>/dev/null; do
  n=$(grep -c SHOT $log || true)
  if [ $n -gt $seen ]; then
    seen=$n; line=$(grep SHOT $log | tail -1); sleep 0.6
    for i in 1 2 3; do screencapture -x -o -l${${line#*id=}%% *} build/try/${${line#*SHOT }%% *}.png 2>/dev/null && break; sleep 0.1; done || true
  fi
  sleep 0.1
done
cut -c1-300 $log; ls build/try/*.png 2>/dev/null || true
