#!/bin/zsh
# Everything that must pass before a commit. It opens no window and takes a few seconds.
cd "$(dirname "$0")"
blood=${BLOOD:-$HOME/.blood/bin/blood}
failed=0
fail() { echo "FAILED: $1"; failed=1; }

$blood check > build/check.txt 2>&1 || { tail -20 build/check.txt; fail "it does not compile"; }
$blood test > build/test.txt 2>&1 || { grep -v '^ok: ' build/test.txt | tail -20; fail "a test"; }
# Warnings in our own files. Advice is worth reading, but does not fail.
$blood lint 2>&1 | grep '^src/.* warning lint' | cut -c1-200 > build/lint.txt
[ -s build/lint.txt ] && { cat build/lint.txt; fail "Blood lint"; }
for f in src/*.m; do
  clang -std=gnu23 -fobjc-arc -fsyntax-only -Wall -Wextra -Wshadow -Wunused -Werror -Isrc $f 2> build/clang.txt || { head -8 build/clang.txt; fail "$f"; }
done
# Nothing should grow until nobody can follow it.
for f in src/*.(blood|m|py|h)(N); do
  n=$(wc -l < $f)
  [ $n -gt 700 ] && fail "$f has $n lines, and 700 is the limit. Split it by what it does."
done
for f in src/*.blood(N); do
  awk -v f=$f '/^(priv |pub )?fn /{s=NR; n=$0} /^}/{ if (s && NR-s > 100) { sub(/\(.*/, "", n); print f ": " n " has " NR-s " lines, and 100 is the limit" } s=0 }' $f
done > build/long.txt
for f in src/*.m(N); do
  awk -v f=$f '/^[a-zA-Z].*\) *\{$/{s=NR; n=$0} /^}/{ if (s && NR-s > 100) print f ": " substr(n, 1, 60) " has " NR-s " lines, and 100 is the limit"; s=0 }' $f
done >> build/long.txt
[ -s build/long.txt ] && { cat build/long.txt; fail "a function is too long"; }
# Nothing private: home folders, addresses, keys.
git grep -nIE '/Users/[a-z]|[a-z0-9._]+@(gmail|hey|icloud)\.com|ntn_[A-Za-z0-9]{8}|sk-[A-Za-z0-9]{8}' -- . ':!check.sh' && fail "something private"
[ $failed = 0 ] && echo "all good"
exit $failed
