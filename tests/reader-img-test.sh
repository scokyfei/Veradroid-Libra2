#!/bin/sh
# Built-in reader: EPUB pictures and MOBI / AZW3 (Epub.java + Mobi.java, fix/legacy-field-1126). Static checks, plus the JVM test
# BookImgTest over tests/reader/gen_img_books.py's books when python3 and a JDK are installed. The MOBI / AZW3
# books need calibre's ebook-convert; without it only the EPUB is checked (BookImgTest prints "skip").
cd "$(dirname "$0")/.." || exit 2
H=android/packages/VeraHome
S=$H/src/com/veradroid/home
fail=0
need()   { grep -qE "$2" "$1" || { echo "FAIL $(basename "$1"): $3"; fail=1; }; }
forbid() { grep -qE "$2" "$1" && { echo "FAIL $(basename "$1"): $3"; fail=1; } || true; }
forbid "$S/Mobi.java" 'import android\.' 'Mobi.java must stay plain Java (tests-jvm)'
need   "$S/Lib.java" 'mobi' 'MOBI is a builtin format'
if command -v python3 >/dev/null 2>&1 && command -v javac >/dev/null 2>&1 && javac -version >/dev/null 2>&1; then
    o=${TMPDIR:-/tmp}/vd-img-jvm.$$; rm -rf $o; mkdir -p $o/books
    python3 tests/reader/gen_img_books.py $o/books >/dev/null || fail=1
    javac -encoding UTF-8 -nowarn -d $o $S/Epub.java $S/Mobi.java $H/tests-jvm/com/veradroid/home/BookImgTest.java 2>&1 | grep -v '^Note'
    java -cp $o com.veradroid.home.BookImgTest $o/books > $o/out.txt 2>&1 || fail=1
    grep -E '^(FAIL|skip)' $o/out.txt; tail -1 $o/out.txt
    rm -rf $o
else
    echo "no python3 / JDK here: JVM test skipped (install a JDK and run sh tests/reader-img-test.sh)"
fi
[ $fail = 0 ] && echo "reader-img: ok"
exit $fail
