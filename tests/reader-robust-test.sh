#!/bin/sh
# Reader parser robustness (hunt 11-26): HUFF zero-bit code, truncated MOBI fd leak, UTF-8 cut mid-character. Needs a JDK.
cd "$(dirname "$0")/.." || exit 2
H=android/packages/VeraHome; S=$H/src/com/veradroid/home
command -v javac >/dev/null 2>&1 && javac -version >/dev/null 2>&1 || { echo "no JDK here: skipped"; exit 0; }
o=${TMPDIR:-/tmp}/vd-robust.$$; rm -rf $o; mkdir -p $o
javac -encoding UTF-8 -nowarn -d $o $S/Epub.java $S/Mobi.java $H/tests-jvm/com/veradroid/home/ReaderRobustTest.java 2>&1 | grep -v '^Note'
TO=""
command -v timeout >/dev/null 2>&1 && TO="timeout 60"
$TO java -cp $o com.veradroid.home.ReaderRobustTest; rc=$?
rm -rf $o; exit $rc
