# 屏保挑选（VeraHome 的 ScreensaverActivity，docs/host-settings.md 第 10 节）。
# 选择存在 Android 存储里的一个小文件（桌面写，宿主在每次进屏保时读）：
#   $SYS/data/media/0/Screensaver/.vd-saver   （Android 里 /sdcard/Screensaver/.vd-saver）
#     mode=kindle   用 Kindle 自带的屏保图（默认）
#     mode=rotate   轮换用户的全部图片（veradroid/screensaver/ 和 Android 的 Screensaver/）
#     mode=one      只用一张：file=sd/<文件名>（Android 的 Screensaver/）或 file=vd/<文件名>（Kindle 的 veradroid/screensaver/）
# 没有这个文件 = 以前的做法（有用户图就轮换，没有就用 Kindle 自带的），老用户行为不变。
SAVER_SEL=$SYS/data/media/0/Screensaver/.vd-saver
# 读选择：设 smode（kindle / rotate / one / 空=旧做法）和 sone（一张图的宿主路径）
saver_choice() {
    smode=; sone=
    [ -f "$SAVER_SEL" ] && [ ! -L "$SAVER_SEL" ] || return 0
    smode=$(sed -n 's/^mode=\([a-z]*\)$/\1/p' "$SAVER_SEL" | tail -1)
    case "$smode" in kindle|rotate|one) ;; *) smode= ; return 0 ;; esac
    [ "$smode" = one ] || return 0
    sf=$(sed -n 's/^file=\(.*\)$/\1/p' "$SAVER_SEL" | tail -1)
    sname=${sf#*/}
    case "$sname" in ''|*/*|.*) smode=rotate; return 0 ;; esac          # 只认文件名，不认路径（.. 之类一律不要）
    case "$sf" in
        sd/*) sone="$SYS/data/media/0/Screensaver/$sname" ;;
        vd/*) sone="$VD/screensaver/$sname" ;;
    esac
    [ -n "$sone" ] && [ -f "$sone" ] && [ ! -L "$sone" ] || { sone=; smode=rotate; }   # 那张图被删了：退回轮换
    return 0
}
# 给桌面看 veradroid/screensaver/ 里的图（Android 看不到 Kindle 的 veradroid 文件夹）：临时拷到 $X/saver/（tmpfs，Android 里 /dev/kfb/saver/），
# 另拷一张 Kindle 自带的屏保图当“Kindle 自带”的预览。页面关掉时 saver done 删掉。每张不超过 8 MB，最多 60 张。
saver_cmd() {
    case "$1" in
    list)
        if [ -L "$X/saver" ] || [ ! -d "$X/saver" ] ||
            [ "$(stat -c '%u' "$X/saver" 2>/dev/null)" != 0 ]; then
            rm -rf "$X/saver" && mkdir -m 0755 "$X/saver" && chown 0:0 "$X/saver" || return 0
        fi
        _saver_tmp=$(mktemp -d "$W/saver.XXXXXX") || return 0
        (
            trap 'rm -rf "$_saver_tmp"' EXIT INT TERM
            n=0
            for f in "$VD"/screensaver/*.[pP][nN][gG] "$VD"/screensaver/*.[jJ][pP][gG] "$VD"/screensaver/*.[jJ][pP][eE][gG] \
                     "$VD"/screensaver/*.[bB][mM][pP] "$VD"/screensaver/*.[gG][iI][fF] "$VD"/screensaver/*.[wW][eE][bB][pP]; do
                [ -f "$f" ] && [ ! -L "$f" ] || continue
                case "$f" in */default.png|*/default.PNG) continue ;; esac
                [ "$(wc -c < "$f")" -le 33554432 ] || continue
                cp "$f" "$_saver_tmp/" 2>/dev/null && n=$((n + 1))
                [ $n -ge 60 ] && break
            done
            for d in /mnt/onboard/.kobo/screensaver /mnt/onboard/.adds/koreader/screensaver; do
                [ -d "$d" ] || continue
                for f in "$d"/*.[pP][nN][gG] "$d"/*.[jJ][pP][gG] "$d"/*.[jJ][pP][eE][gG] "$d"/*.[bB][mM][pP] "$d"/*.[gG][iI][fF]; do
                    [ -f "$f" ] && [ ! -L "$f" ] && { cp "$f" "$_saver_tmp/.kindle-preview.png"; break 2; }
                done
            done
            if [ -x "$FBINK" ]; then
                eval "$("$FBINK" -e 2>/dev/null)" 2>/dev/null || true
                [ -n "${viewWidth:-}" ] && [ -n "${viewHeight:-}" ] && echo "$viewWidth $viewHeight" > "$_saver_tmp/.panel"
            fi
            chmod 755 "$_saver_tmp"; chmod 644 "$_saver_tmp"/* "$_saver_tmp/.kindle-preview.png" "$_saver_tmp/.panel" 2>/dev/null
            # $X/saver stays the same root-owned 0755 directory; only its contents change.
            rm -rf "$X/saver"/* "$X/saver"/.[!.]* "$X/saver"/..?* 2>/dev/null || true
            for _sf in "$_saver_tmp"/* "$_saver_tmp"/.[!.]* "$_saver_tmp"/..?*; do
                [ -e "$_sf" ] || [ -L "$_sf" ] || continue
                mv -f "$_sf" "$X/saver/" || exit 1
            done
            rm -rf "$_saver_tmp"
            kfb_atomic_write "$X/ctl/saver.listed" 0644 < /dev/null
            t "screensaver: exported $n image(s) from screensaver dir for picker"
        )
        return 0 ;;
    done) rm -rf "$X/saver"/* "$X/saver"/.[!.]* "$X/saver"/..?* 2>/dev/null || true
          rm -rf "$W"/saver.* "$X/ctl/saver.listed" 2>/dev/null || true ;;
    esac
}

# 屏保图片的格式（和桌面 SaverFormat.EXTS 一样，不分大小写）：宿主能直接画的 PNG / JPEG / GIF / BMP，
# 桌面转过缓存的 webp / heic 等也认；真正的格式看文件头（sleep.sh 画之前会判断能不能画）。
SAVER_EXTS='png jpg jpeg jpe jfif bmp gif webp heic heif avif tif tiff'
SAVER_CACHE=$SYS/data/media/0/Screensaver/.vd-cache
saver_is_img() {   # $1 = 文件名：扩展名在 SAVER_EXTS 里（不分大小写），不以 . 开头，不含路径
    case "${1##*/}" in .*|*/*|*\\*) return 1 ;; *.*) ;; *) return 1 ;; esac
    se=$(printf '%s' "${1##*.}" | tr 'A-Z' 'a-z')
    case " $SAVER_EXTS " in *" $se "*) return 0 ;; esac
    return 1
}

# 屏保页的“删除”：删 Kobo 盘 .adds/Veradroid-Libra2/screensaver 里的一张图（Android 看不到那个文件夹，只能宿主删）
# + 它的转换缓存（.vd-cache/vd-<名字>.png 和 .src）+ 给桌面看的临时副本（$X/saver/）和 .cached / .skipped 里的那一行。
# 只删这一个名字：Android 的 Screensaver/<名字>（sd-）和它的缓存是另一份，不碰。名字必须是普通屏保图片文件名
# （不含 / \ ..、不以 . 开头、扩展名在 SAVER_EXTS 里、不是 default.png），软链不删；没有这个文件算已经删好。
# 从桌面经 wa 请求 saverdel 来（webadmin.sh），输出写给桌面看：ok=1 / error=name / error=rm。
saver_delete() {
    sdn_=$1
    case "$sdn_" in ''|*/*|*\\*|.*|..) echo "error=name"; return 0 ;; esac
    [ "$(printf '%s' "$sdn_" | tr -d '\000-\037\177')" = "$sdn_" ] || { echo "error=name"; return 0; }
    saver_is_img "$sdn_" || { echo "error=name"; return 0; }
    case "$sdn_" in default.png|default.PNG) echo "error=name"; return 0 ;; esac
    [ -L "$VD/screensaver" ] && { echo "error=name"; return 0; }
    sdf_=$VD/screensaver/$sdn_
    if [ -L "$sdf_" ]; then echo "error=name"; return 0; fi
    if [ -e "$sdf_" ]; then
        [ -f "$sdf_" ] || { echo "error=name"; return 0; }
        rm -f "$sdf_" 2>/dev/null
        if [ -e "$sdf_" ]; then t "screensaver: could not delete $sdf_"; echo "error=rm"; return 0; fi
    fi
    # 缓存目录可能是软链（Screensaver 是 Android 可写的 777 目录）：软链时不清缓存，免得删到别处。
    sdc_=$SAVER_CACHE
    if [ -L "$SYS/data/media/0/Screensaver" ] || [ -L "$SAVER_CACHE" ]; then sdc_=; fi
    if [ -n "$sdc_" ]; then rm -f "$sdc_/vd-$sdn_.png" "$sdc_/vd-$sdn_.png.src" 2>/dev/null; fi
    rm -f "$X/saver/$sdn_" 2>/dev/null
    for sdl_ in .skipped .cached; do
        [ -f "$X/saver/$sdl_" ] || continue
        SDN=$sdn_ awk -F'\t' 'BEGIN { n = ENVIRON["SDN"] } $1 != n' "$X/saver/$sdl_" > "$X/saver/$sdl_.new" 2>/dev/null && cat "$X/saver/$sdl_.new" > "$X/saver/$sdl_" 2>/dev/null
        rm -f "$X/saver/$sdl_.new" 2>/dev/null
    done
    t "screensaver: deleted screensaver/$sdn_ (and its converted copy)"
    echo "ok=1"
    return 0
}
