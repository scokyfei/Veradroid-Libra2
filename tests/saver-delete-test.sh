#!/bin/sh
# 屏保页删图 + 透明息屏（Kobo）：
#  1. 宿主 saver.sh 的 saver_delete：删 Kobo 盘 .adds/Veradroid-Libra2/screensaver 里的一张图 + 转换缓存 + 给桌面看的临时副本 +
#     .cached / .skipped 里的那一行；只认普通屏保图片名；软链、路径、default.png、说明文件不删；同名的 Android 那份（sd-）不碰；没有这个文件算已删。
#  2. webadmin.sh 的 wa 动词 saverdel（只有 VeraHome 私有目录里的请求才到这里，FIFO 是所有应用都能写的）；中文 / 空格文件名要能带进来。
#  3. VeraHome：SaverDelete（纯 Java）的 JVM 测试；有 API 25 的 android.jar 时再把屏保页相关的类对 API 25 编译一遍。
#  4. 静态检查：Kobo 自带不能删、确认框、长按、批量、缩略图不再按 RGB_565 解码带透明的图；透明息屏接线。
cd "$(dirname "$0")/.." || exit 2
fail=0
F() { echo "FAIL $*"; fail=1; }
H=android/packages/VeraHome
J=$H/src/com/veradroid/home
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
s=host/kobo/boot/lib/saver.sh; w=host/kobo/boot/lib/webadmin.sh
sh -n $s || F "$s: syntax"
sh -n $w || F "$w: syntax"
grep -q '^saver_delete() {' $s || F "$s: no saver_delete"
grep -q '^SAVER_EXTS=' $s || F "$s: no SAVER_EXTS"
grep -q '^SAVER_CACHE=' $s || F "$s: no SAVER_CACHE"
grep -q '^saver_is_img() {' $s || F "$s: no saver_is_img"
grep -q '^    saverdel) ' $w && grep -q 'saver_delete' $w || F "$w: no saverdel verb"
grep -q 'saverdel ' $w && grep -q 'raw1' $w || F "$w: saverdel filename is still ASCII-filtered"
# 宿主命令 FIFO 谁都能写：删图不能走 FIFO 的 saver 命令
grep -q 'saver_delete\|saverdel' host/kobo/boot/lib/cmd.sh && F "cmd.sh: deletion must not be reachable from the world-writable FIFO"

# fake host tree
D=$T/kobo; VD=$D/vd; X=$D/x; SYS=$D/sys; SAVER_CACHE=$SYS/data/media/0/Screensaver/.vd-cache
mkdir -p $VD/screensaver $X/saver $SAVER_CACHE $SYS/data/media/0/Screensaver
for n in a.jpg "古风 1.PNG" keep.png default.png "两张.webp"; do printf 'fake' > "$VD/screensaver/$n"; printf 'fake' > "$X/saver/$n"; done
printf 'note' > "$VD/screensaver/把屏保图片放这里.txt"; printf 'x' > "$VD/screensaver/.hidden.png"
ln -s "$D/outside" "$VD/screensaver/link.png"; printf 'outside' > "$D/outside"
printf 'c' > "$SAVER_CACHE/vd-a.jpg.png"; printf '1 2' > "$SAVER_CACHE/vd-a.jpg.png.src"
printf 'c' > "$SAVER_CACHE/sd-a.jpg.png"; printf '1 2' > "$SAVER_CACHE/sd-a.jpg.png.src"      # Android 里同名的另一份
printf 'c' > "$SAVER_CACHE/vd-古风 1.PNG.png"; printf 'c' > "$SAVER_CACHE/vd-keep.png.png"
printf 'a.jpg\n古风 1.PNG\nkeep.png\n' > $X/saver/.cached; printf 'big.png\t99\tsize\na.jpg\t9\tcount\nkeep.png\t3\tcount\n' > $X/saver/.skipped
printf 'x' > $SYS/data/media/0/Screensaver/a.jpg
LOGF=$D/log; : > $LOGF
{ sed -n '/^SAVER_EXTS=/p' $s; echo "SAVER_CACHE=$SAVER_CACHE"; sed -n '/^saver_is_img() {/,/^}/p;/^saver_delete() {/,/^}/p' $s; } > $T/fn
run() { ( t() { echo "$*" >> "$LOGF"; }; . "$T/fn"; saver_delete "$1" ); }
r=$(run a.jpg); [ "$r" = "ok=1" ] || F "delete a.jpg -> $r"
[ ! -e "$VD/screensaver/a.jpg" ] || F "original not deleted"
[ ! -e "$SAVER_CACHE/vd-a.jpg.png" ] && [ ! -e "$SAVER_CACHE/vd-a.jpg.png.src" ] || F "usb cache not deleted"
[ ! -e "$X/saver/a.jpg" ] || F "preview copy not deleted"
[ -f "$SAVER_CACHE/sd-a.jpg.png" ] && [ -f "$SAVER_CACHE/sd-a.jpg.png.src" ] && [ -f $SYS/data/media/0/Screensaver/a.jpg ] || F "same-name Android picture / cache was touched"
grep -q '^a.jpg' $X/saver/.cached $X/saver/.skipped && F "a.jpg still in .cached / .skipped"
grep -q '^keep.png' $X/saver/.cached && grep -q '^big.png' $X/saver/.skipped && grep -q '^keep.png' $X/saver/.skipped || F "other lines lost in .cached / .skipped"
[ -f "$VD/screensaver/keep.png" ] && [ -f "$SAVER_CACHE/vd-keep.png.png" ] || F "other picture touched"
grep -q 'deleted' $LOGF || F "no log line"
r=$(run a.jpg); [ "$r" = "ok=1" ] || F "second delete should be ok: $r"
r=$(run "古风 1.PNG"); [ "$r" = "ok=1" ] && [ ! -e "$VD/screensaver/古风 1.PNG" ] && [ ! -e "$SAVER_CACHE/vd-古风 1.PNG.png" ] || F "name with space / Chinese: $r"
for bad in "../x.png" "a/b.png" ".hidden.png" "default.png" "default.PNG" "把屏保图片放这里.txt" "x.sh" "" "link.png"; do
    r=$(run "$bad"); case "$r" in error=name*) ;; *) F "'$bad' should be refused, got: $r" ;; esac
done
[ -f "$VD/screensaver/default.png" ] && [ -f "$VD/screensaver/把屏保图片放这里.txt" ] && [ -f "$VD/screensaver/.hidden.png" ] && [ -L "$VD/screensaver/link.png" ] && [ -f "$D/outside" ] || F "a refused name was deleted anyway"
printf 'x' > "$VD/screensaver/a b.JPG"; r=$(run "a b.JPG"); [ "$r" = "ok=1" ] && [ ! -e "$VD/screensaver/a b.JPG" ] || F "upper-case extension: $r"
mkdir "$VD/screensaver/dir.png"; r=$(run dir.png); case "$r" in error=name*) ;; *) F "directory named dir.png: $r" ;; esac
# 软链父目录 / 只读目录一律拒绝（strict path-traversal / symlink rejection）
mkdir -p $D/ro-parent; ln -s $VD/screensaver $D/ro-parent/screensaver
r=$( ( VD=$D/ro-parent; t() { :; }; . "$T/fn"; saver_delete keep.png ) )
case "$r" in error=name*) ;; *) F "symlinked screensaver dir should be refused, got: $r" ;; esac
[ -f "$VD/screensaver/keep.png" ] || F "symlink refusal deleted the target"
# 删不掉：把文件放进只读目录（root 跑时 rm 总能成功，跳过）
if [ "$(id -u)" != 0 ]; then
    mkdir -p $D/ro-parent2/screensaver; printf 'x' > $D/ro-parent2/screensaver/z.png; chmod 555 $D/ro-parent2/screensaver
    r=$( ( VD=$D/ro-parent2; t() { :; }; . "$T/fn"; saver_delete z.png ) )
    case "$r" in error=rm) ;; *) F "read-only folder should give error=rm, got $r" ;; esac
    chmod 755 $D/ro-parent2/screensaver
fi

# --- VeraHome：纯 Java 部分的 JVM 测试 ---
if command -v javac >/dev/null 2>&1 && javac -version >/dev/null 2>&1 && java -version >/dev/null 2>&1; then
    o=$T/jvm; mkdir -p $o/src/com/veradroid/home $o/out
    cp $J/SaverDelete.java $J/SaverFormat.java $H/tests-jvm/com/veradroid/home/SaverDeleteTest.java $o/src/com/veradroid/home/
    javac -encoding UTF-8 -nowarn -d $o/out $o/src/com/veradroid/home/*.java 2>&1 | grep -v '^Note'
    java -Dfile.encoding=UTF-8 -Djava.io.tmpdir=$T -cp $o/out com.veradroid.home.SaverDeleteTest || fail=1
    # 屏保页相关的类对 API 25 编译（只检查屏保自己的文件有没有错）
    AJ=
    for c in ${VD_ANDROID_JAR:-} build/tools/android/android.jar; do [ -f "$c" ] && AJ=$c; done
    if [ -n "$AJ" ]; then
        e=$(javac -encoding UTF-8 -nowarn -Xmaxerrs 1000 -source 8 -target 8 -proc:none -bootclasspath "$AJ" -sourcepath $H/src -d $T/api25 \
            $J/ScreensaverActivity.java $J/SaverImage.java $J/SaverDelete.java $J/SaverFormat.java 2>&1 | grep 'error:' | grep -E '/(ScreensaverActivity|SaverImage|SaverDelete|SaverFormat)\.java' )
        [ -z "$e" ] || { F "API 25 compile errors in the saver classes:"; echo "$e"; }
    else echo "saver-delete: no API 25 android.jar here (set VD_ANDROID_JAR), compile check skipped"; fi
else echo "saver-delete: no working JDK here, JVM part skipped"; fi

# --- 静态检查 ---
S=$J/ScreensaverActivity.java
need() { grep -qE "$2" "$1" || F "$(basename "$1"): $3"; }
forbid() { grep -qE "$2" "$1" && F "$(basename "$1"): $3" || true; }
need $S 'SaverDelete\.deletable' 'selection must go through SaverDelete.deletable (Kobo 自带 cannot be picked)'
need $S 'confirmDelete\(\)' 'no confirm dialog'
need $S '删了不能恢复|SaverDelete\.confirmMessage' 'confirm text missing'
need $S 'setOnLongClickListener' 'no long press'
need $S 'HostReq\.run\(.*"saverdel"' 'USB pictures must be deleted through the wa request'
need $S 'SaverDelete\.choiceAfter' 'selection must be repaired after deleting the one in use'
need $S 'SaverDelete\.deleteCache' 'cache not deleted with the picture'
need $S 'onBackPressed' 'back should leave delete mode first'
need $S 'KFB_SAVER_TRANS' 'no transparent-screensaver setting'
need $S 'onWhite\(' 'transparent thumbnails must be drawn over white'
forbid $S 'RGB_565 : ' 'thumbnails must not be RGB_565 for non-PNG (transparent webp / gif turn black)'
forbid $S 'startAnimation|ObjectAnimator|ViewPropertyAnimator|animate\(\)' 'e-ink: no animations'
forbid $J/SaverDelete.java 'import android\.' 'SaverDelete must stay plain Java'
need host/kobo/boot/lib/settings.sh 'KFB_SAVER_TRANS=0' 'KFB_SAVER_TRANS default missing'
need host/kobo/boot/lib/settings.sh 'KFB_SAVER_TRANS\) case "\$v" in 0\|1\)' 'KFB_SAVER_TRANS validation missing'
need host/kobo/boot/lib/sleep.sh 'KFB_SAVER_TRANS' 'sleep.sh ignores KFB_SAVER_TRANS'
need host/kobo/boot/lib/sleep.sh 'saver_png_alpha' 'sleep.sh does not check for a transparent PNG'
[ $fail = 0 ] && echo "saver-delete: ok"
exit $fail
