# SPDX-License-Identifier: GPL-3.0-or-later
# Re-create installd profile / data dirs immediately before pm install.
# A clean 32-bit image (or a mid-boot race) can drop them; installd then
# fails with create_app_data -1 / "Failed to prepare .../profiles/cur/0/<pkg>"
# (WeRead on KT5 2022, user diag).
ensure_installd_dirs() {
    mkdir -p $SYS/data/misc/profiles/cur/0 $SYS/data/misc/profiles/ref              $SYS/data/data $SYS/data/app $SYS/data/app-lib $SYS/data/dalvik-cache 2>/dev/null
    chown 1000:1000 $SYS/data/misc/profiles $SYS/data/misc/profiles/cur         $SYS/data/misc/profiles/cur/0 $SYS/data/misc/profiles/ref 2>/dev/null
    chmod 0771 $SYS/data/misc/profiles $SYS/data/misc/profiles/cur         $SYS/data/misc/profiles/cur/0 $SYS/data/misc/profiles/ref         $SYS/data/data $SYS/data/app 2>/dev/null
}

# 开机后处理：等 sys.boot_completed=1，把 $VD/apps/*.apk 装进系统（装好即删），装完打开桌面。
# 用户把 APK 通过 USB 放进 Kindle 的 veradroid/apps/ 即可。
# 剪贴板：TrustManager 的“设备已锁定”默认是 1，只有锁屏报告状态变化时才重算；我们没有 SystemUI 锁屏，
# ClipboardService 于是对所有应用返回空剪贴板。替锁屏报告一次（ITrustManager 第 5 个方法 reportKeyguardShowingChanged），
# 它按“没有密码、没显示锁屏”重算成未锁定。开机后、system_server 软重启后、屏保解冻后各调一次（重复调用无副作用）。
trust_unlock() {
    adb_sh 'service call trust 5' >/dev/null 2>&1
}
# 桌面（VeraHome）和输入法（VeraIME）是镜像里的系统应用，开机 dexopt 只给它们 verify-profile（解释执行 + JIT）：
# 方块主页第一次画 1.5–2.2 s（Voyage 模拟器）。编成 speed 以后同一台 0.9–1.05 s，之后两次重搭 1.3–1.8 s -> 0.8–0.9 s、0.6–0.7 -> 0.35 s。
# 编一次约 10 秒（Voyage 模拟器 dex2oat，odex 3 MB），换了镜像（升级）以后开机 dexopt 会把它打回 verify-profile，所以每次开机看一眼
# dalvik-cache 里 odex 的过滤器（直接读 OAT 头，不起 JVM），不是 speed 就在开机 90 秒后低优先级编一次。冻结 / 屏保时不编。
home_aot() {
    for ap in VeraHome:com.veradroid.home VeraIME:com.veradroid.ime; do
        pkg=${ap#*:}
        # 桌面 / 输入法升级后装进 /data/app（不再是镜像里的 system 应用）：编译产物在 <dir>/oat/arm/base.odex。
        # 只看 dalvik-cache 里的 system@... 会在更新后看到一个旧的 speed odex，于是每次开机都跳过真正要编的 overlay。
        uapk=
        if [ -f "$SYS/data/system/packages.xml" ]; then
            uc=$(sed -n "s#.*<package name=\"$pkg\" codePath=\"/data/app/\([^\"/]*\)\".*#\1#p" "$SYS/data/system/packages.xml" 2>/dev/null | head -n 1)
            [ -n "$uc" ] && [ -f "$SYS/data/app/$uc/base.apk" ] && uapk="$SYS/data/app/$uc/base.apk"
        fi
        if [ -z "$uapk" ]; then
            for d in "$SYS"/data/app/"$pkg"-*; do
                [ -f "$d/base.apk" ] || continue
                if [ -z "$uapk" ] || [ "$d/base.apk" -nt "$uapk" ]; then
                    uapk="$d/base.apk"
                fi
            done
        fi
        f=none
        if [ -n "$uapk" ]; then
            o=${uapk%/*}/oat/arm/base.odex
            if [ -s "$o" ] && [ ! "$uapk" -nt "$o" ]; then
                f=$(dd if="$o" bs=4096 count=4 2>/dev/null | tr '\0' '\n' 2>/dev/null | sed -n '/^compiler-filter$/{n;p;q;}')
            elif [ -f "$o" ]; then
                f=stale        # apk 比 odex 新：升级后的 odex 是旧的，必须重编
            fi
        else
            # 还是镜像里的系统应用：编译产物在 dalvik-cache
            o=$SYS/data/dalvik-cache/arm/system@priv-app@${ap%%:*}@${ap%%:*}.apk@classes.dex
            [ -f "$o" ] || o=$SYS/data/dalvik-cache/arm/system@app@${ap%%:*}@${ap%%:*}.apk@classes.dex
            [ -f "$o" ] || continue
            f=$(dd if="$o" bs=4096 count=4 2>/dev/null | tr '\0' '\n' 2>/dev/null | sed -n '/^compiler-filter$/{n;p;q;}')
        fi
        case "$f" in speed|everything) continue ;; esac
        # 一次只跑一个 dex2oat：应用的预编译（compile.sh）正在编、或者别的 dex2oat 在跑时等它们做完（PW4 模拟器：和微信读书的编译
        # 撞在一起、换页时，编桌面用了 1205 秒，单独编 9 秒；0.98 门禁 PW6 第一次开机两边也叠在一起）。只是排着队等前台应用的
        # 工作进程不算忙（以前等 compile.pid，会被它挡满 30 分钟）。最多等 30 分钟，冻结 / 屏保时不编。编的时候写 $W/aot.pid，
        # 预编译的工作进程看到就先不开始下一个。
        hw=0
        while pidof dex2oat >/dev/null 2>&1 || [ "$(sed -n 's/^state=//p' $X/ctl/compile.status 2>/dev/null)" = running ] || [ -f $W/frozen ] || [ -f $W/saver_frozen ]; do
            hw=$((hw + 1)); [ $hw -gt 180 ] && { t "aot: ${ap#*:} skipped (compiler busy for 30 min)"; return 0; }
            sleep 10
        done
        read -r ah _ < /proc/self/stat; echo "$ah" > $W/aot.pid
        a0=$(cut -d' ' -f1 /proc/uptime)
        t "aot: ${ap#*:} ${f:-?} (apk=${uapk:-system})"
        adb_sh "cmd package compile -m speed -f ${ap#*:}" > $W/aot.out 2>&1 &
        ac=$!
        # 和应用的预编译一样：dex2oat 调成 nice 19 + IO 空闲、内存危险时停掉（compile.sh）
        type compile_babysit >/dev/null 2>&1 && compile_babysit "$ac" "${ap#*:}" "${ap%%:*}"
        wait $ac; rm -f $W/aot.pid
        r=$(tr -d '\r' < $W/aot.out | tail -1)
        f2=; type odex_filter >/dev/null 2>&1 && f2=$(odex_filter "${ap#*:}" 2>/dev/null)
        t "aot: ${ap#*:} ${f:-?} -> ${f2:-?} speed: $r ($(awk -v a=$a0 -v b=$(cut -d' ' -f1 /proc/uptime) 'BEGIN{printf "%.0f", b-a}') s)"
    done
}
adb_sh() {
    # Refresh into a live container; never run host sh if vd_in fails (empty prefix).
    pref=$(vd_in) || return 1
    [ -n "$pref" ] || return 1
    # am / pm / settings 是 ART 进程：栈限制按正在跑的镜像定（vd_art_stack，在子 shell 里改，不影响调用者），
    # 并且 Kobo 4.1.15 缺少 CONFIG_ADVISE_SYSCALLS，必须带上 libkobo_madvise.so 否则 app_process 直接段错误。
    ( vd_art_stack
      $pref /system/bin/sh -c "export PATH=/system/bin:/system/xbin ANDROID_DATA=/data ANDROID_ROOT=/system LD_PRELOAD=/system/lib/libvdshim.so:/system/lib/libkobo_madvise.so; $*" )
}

# 包是否已安装：读 PackageManager 自己维护的 packages.list（宿主上直接读文件，不用为一次查询起一个 JVM）
pkg_installed() { grep -q "^$1 " $SYS/data/system/packages.list 2>/dev/null; }

# ---- apps 文件夹里装不上的 APK（用户诊断：一个下载不完整的 APK 每次开机都重试，用户一直不知道为什么）----
apk_size() { wc -c < "$1" 2>/dev/null | tr -d ' '; }
# 安装前的检查：返回 0 并打印原因 = 这个文件肯定装不上
apk_precheck() {
    sz=$(apk_size "$1")
    [ "${sz:-0}" -ge 1024 ] 2>/dev/null || { echo "文件是空的或太小（${sz:-0} 字节），多半是下载或拷贝没有完成。请重新下载后再放进来。"; return 0; }
    case "$(dd if="$1" bs=4 count=1 2>/dev/null | od -An -tx1 | tr -d ' \n')" in
        504b0304) return 1 ;;
    esac
    echo "这不是 APK 安装包（文件开头不是 ZIP 格式，可能是网页、压缩包或别的文件改了名字）。请从应用官网重新下载 .apk 文件。"
    return 0
}
# PackageManager 的失败代码 -> 给用户看的原因
apk_fail_reason() { # $1 = pm 输出  $2 = apk（可选，用来进一步判断“格式不对”是哪一种）
    case "$1" in
    *INSTALL_FAILED_OLDER_SDK*) echo "这个版本要求更新的 Android，VeraDroid 是 Android 7.1。请换一个支持 Android 7 的旧版本。" ;;
    *INSTALL_FAILED_NO_MATCHING_ABIS*|*INSTALL_FAILED_CPU_ABI_INCOMPATIBLE*) echo "这个安装包只有 64 位或 x86 版本，Kobo 只能运行 32 位 ARM（armeabi-v7a）的应用。" ;;
    *INSTALL_FAILED_INSUFFICIENT_STORAGE*) echo "Android 的存储空间不够。删掉一些应用或书后，把文件名末尾的 .failed 去掉，重启 VeraDroid 会再装一次。" ;;
    *INSTALL_FAILED_UPDATE_INCOMPATIBLE*|*INSTALL_FAILED_INCONSISTENT_CERTIFICATES*|*INSTALL_FAILED_SHARED_USER_INCOMPATIBLE*)
        echo "已经装着同一个应用，但签名不一样（来源不同）。先在桌面上卸载旧的再装。" ;;
    *INSTALL_FAILED_DUPLICATE_PERMISSION*|*INSTALL_FAILED_CONFLICTING_PROVIDER*) echo "和已经装着的另一个应用冲突（同名的权限或内容提供者）。" ;;
    *INSTALL_FAILED_MISSING_SPLIT*|*INSTALL_FAILED_INVALID_APK*) echo "这是拆分安装包（APKS / XAPK）里的一部分，单独装不上。请下载完整的单个 APK。" ;;
    *INSTALL_FAILED_MISSING_SHARED_LIBRARY*) echo "这个应用需要 Google 服务或系统里没有的组件，VeraDroid 里不能运行。" ;;
    *INSTALL_PARSE_FAILED_NO_CERTIFICATES*|*INSTALL_PARSE_FAILED_CERTIFICATE_ENCODING*|*INSTALL_PARSE_FAILED_INCONSISTENT_CERTIFICATES*)
        echo "安装包没有签名或签名损坏，多半是文件不完整。请重新下载。" ;;
    *INSTALL_PARSE_FAILED_*|*INSTALL_FAILED_INVALID_URI*)
        # 没下载完的 ZIP（结尾的中央目录没了，PackageManager 报 "zipro: Invalid file"）和拆分包（ZIP 里只有几个 .apk）分开说
        if [ -n "$2" ] && [ -f "$2" ]; then
            if ! tail -c 65558 "$2" 2>/dev/null | od -An -tx1 -v | tr -d ' \n' | grep -q 504b0506; then
                echo "安装包不完整（文件结尾缺了一截，多半是下载或拷贝中断了）。请重新下载后再放进来。"; return 0
            fi
            if command -v unzip >/dev/null 2>&1; then
                l=$(unzip -l "$2" 2>/dev/null | awk '$1 ~ /^[0-9]+$/ && NF >= 4 { print $NF }')
                if ! printf '%s\n' "$l" | grep -qx 'AndroidManifest.xml' && printf '%s\n' "$l" | grep -q '\.apk$'; then
                    echo "这是拆分安装包（APKS / XAPK，里面装着几个 APK），VeraDroid 只能装单个 APK。请下载完整的 APK 版本。"; return 0
                fi
            fi
        fi
        echo "安装包已损坏或格式不对，Android 7.1 读不了它的清单文件。请重新下载，或换一个旧一点的版本。" ;;
    *) echo "安装失败：$(printf '%s' "$1" | sed -n 's/.*Failure \[\([A-Z_]*\).*/\1/p' | head -1)。" ;;
    esac
}
# 重试计数（只在“没有拿到结论”时累加）：放在系统目录里，不在用户看得见的 apps 文件夹里
apk_tries_key() { printf '%s:%s' "$(basename "$1")" "$(apk_size "$1")" | tr -c 'A-Za-z0-9._:\n-' '_'; }
apk_tries_inc() {
    k=$(apk_tries_key "$1"); n=$(awk -v k="$k" '$1 == k { print $2 }' $SYS/apk-tries 2>/dev/null | tail -1)
    n=$(( ${n:-0} + 1 ))
    { grep -v "^$k " $SYS/apk-tries 2>/dev/null; echo "$k $n"; } > $SYS/apk-tries.tmp && mv -f $SYS/apk-tries.tmp $SYS/apk-tries
    echo $n
}
apk_tries_clear() { k=$(apk_tries_key "$1"); [ -f $SYS/apk-tries ] && { grep -v "^$k " $SYS/apk-tries > $SYS/apk-tries.tmp; mv -f $SYS/apk-tries.tmp $SYS/apk-tries; }; }
# 装不上：改名成 <文件名>.failed（不再每次开机重试），旁边写一个说明，Android 里弹通知（VeraHome 的 HostService 读 ctl/notice.*）
apk_failed() { # $1 = apk  $2 = 原因（中文）  $3 = pm 原始输出（可空）
    nm=$(basename "$1")
    apk_tries_clear "$1"
    mv -f "$1" "$1.failed" 2>/dev/null
    {
        echo "$nm 没有装上。"
        echo
        echo "原因：$2"
        echo
        echo "这个文件已经改名为 $nm.failed，VeraDroid 不会再自动安装它。"
        echo "换一个能用的安装包放进这个文件夹即可；想再试一次，就把文件名末尾的 .failed 去掉。"
        [ -n "$3" ] && { echo; echo "系统返回：$(printf '%s' "$3" | tr '\r\n' '  ' | cut -c1-300)"; }
    } > "$1.failed.txt" 2>/dev/null
    t "after_boot: install FAILED, renamed to $nm.failed: $2"
    notice "应用没有装上：$nm" "$2"
}
# 在 Android 里给用户看一条通知（VeraHome 的 HostService：通知栏一条 + 屏幕上一个提示框）。第一行标题，其余是正文。
notice() {
    [ -d $X/ctl ] || return 0
    n=$(date +%s)$$
    ctl_emit "notice.$n" "$1
$2"
}

# 开机完成后的数据自检：检查 PackageManager 是否在本次开机误删了用户 0 的数据（uiderrors.txt 里新出现 "Destroying user"）。
boot_data_check() {
    ue=$SYS/data/system/uiderrors.txt; n0=$(cat $W/uiderr.lines 2>/dev/null); n0=${n0:-0}
    if [ -f $ue ] && tail -n +$((n0 + 1)) $ue 2>/dev/null | grep -q 'Destroying user'; then
        m="!!! ANDROID USER DATA DESTROYED by PackageManager during this boot: $(tail -n +$((n0 + 1)) $ue | grep 'Destroying user' | head -n 1 | cut -c1-200)"
        t "$m"; echo "veradroid: $m" > /dev/kmsg 2>/dev/null; echo "[$(date '+%F %T')] $m" >> $VD/DOCUMENTS-LOSS.log 2>/dev/null
    fi
    return 0
}
# 带着系统字体开机完成了（container.sh 的 sysfont_prepare）：清掉 2 次开机失败计数。
# container_start 的 sysfont_mount 在 mount namespace 里异步跑，会在 veradroid.sh 启动时
# settings_publish 之后几秒才写 $W/sysfont/mounted；这里再发布一次，让 SYSTEM_FONT_LIVE 生效。
# 独立成函数，测试可以按真实冷启动顺序（prepare -> 启动时 publish -> mounted -> 本函数）驱动。
afterboot_sysfont_done() {
    rm -f "$SYS/sysfont.try"
    if [ -f "$W/sysfont/mounted" ] && type settings_publish >/dev/null 2>&1; then
        settings_load 2>/dev/null || true
        settings_publish
    fi
}
after_boot() {
    # Re-assert binder before waiting — covers init races that hide the node.
    binder_repair 2>/dev/null || true
    local i=0 w=2 n t0 el P0
    MEDIA_STOPPED=
    t0=$(cut -d. -f1 /proc/uptime); P0=$(cat $W/pid 2>/dev/null)
    # First boot after an upgrade re-dexopts every app (the installer clears dalvik-cache): with a big app such as
    # WeRead that took 11 min on a 5.17 emulator. Giving up after 5 min skipped the whole after_boot for that session
    # (no $W/booted -> no background compile, no IME / .vdhome / time format fixes). Keep waiting up to 30 min:
    # every 2 s for the first 5 min, then every 10 s. The loop still ends at once when the container goes away.
    while :; do
        # Re-read live pid each iteration (container may have been restarted; shell $P goes stale).
        P=$(cat $W/pid 2>/dev/null)
        [ -n "$P" ] && kill -0 "$P" 2>/dev/null || return 0
        # Android was restarted while we waited: the new start has its own after_boot.
        [ -z "$P0" ] || [ "$P" = "$P0" ] || return 0
        # Share boot_watch's chroot poll while boot_watch is alive (avoids duplicate 2s chroot contention on single-core CPU).
        [ -f "$W/boot_completed" ] && break
        if ! alive "$W/boot.pid"; then
            [ "$(adb_sh 'getprop sys.boot_completed' 2>/dev/null | tr -d '\r\n')" = 1 ] && break
        fi
        # SLIM=1 已在 init.kindle.rc 中禁用 mediacodec/mediaextractor；仅 SLIM=0 时才需检查无 seccomp 下的崩溃循环。
        if [ "${SLIM:-1}" = 0 ] && [ -z "$MEDIA_STOPPED" ] && ! grep -q '^Seccomp:' /proc/self/status 2>/dev/null &&
           [ -n "$(adb_sh 'getprop init.svc.mediacodec' 2>/dev/null | tr -d '\r\n')" ]; then
            adb_sh 'setprop ctl.stop mediacodec; setprop ctl.stop mediaextractor' >/dev/null 2>&1 && { MEDIA_STOPPED=1; t "no seccomp: stopped mediacodec / mediaextractor"; }
        fi
        el=$(( $(cut -d. -f1 /proc/uptime) - t0 ))
        [ $el -ge 1800 ] && { t "after_boot: boot not completed after ${el}s"; return 0; }
        [ $el -ge 300 ] && w=10
        # Progress every ~30 s (every ~60 s after 5 min) so long first boots are diagnosable in veradroid.log
        i=$((i + 1)); n=15; [ $w = 10 ] && n=6
        [ $((i % n)) -eq 0 ] && t "after_boot: still waiting for boot_completed (${el}s)"
        sleep $w
    done
    t "after_boot: boot completed"
    cmd_fifo_permissions booted || t "cmd: could not restrict FIFO after boot"
    # Only $X itself stays sticky; cmd_fifo_permissions booted just tightened $X/ctl and $X/home to 0700.
    chmod 1777 "$X" 2>/dev/null || true
    rm -f "$VD/state/boot.dexopt.grace"
    afterboot_sysfont_done
    type lock_reset_check >/dev/null 2>&1 && lock_reset_check   # USB 上的锁屏密码重置文件（lock.sh）
    boot_data_check
    cut -d. -f1 /proc/uptime > $W/booted     # compile.sh：开机完成一分钟后才开始后台预编译（看门狗）
    # 有些机型/模拟器上 epd 收不到 Android 首帧，splash_end 的 FULL 也可能落在 e-ink 尚未就绪时；
    # 开机完成后再强制一次整页 GC16，避免停在原生 Kindle/黑屏。
    epd_send FULL
    sleep 1
    # 下面这些都是写进 Android 数据库后就一直有效的设置（settings / pm disable）。
    # 每个版本只做一次；恢复出厂会清掉 data，标记跟着没了，自然重做。
    ABV="$(cat $SYS/version 2>/dev/null)-kobo7"; ABM=$SYS/data/.vd-afterboot
    AB_ONCE=
    [ -n "$ABV" ] && [ "$(cat $ABM 2>/dev/null)" = "$ABV" ] || AB_ONCE=1
    if [ -n "$AB_ONCE" ]; then
        # Persistent e-ink settings (previously re-run on every boot by init.kindle.rc vd_setup)
        # + AOSP crash dialog suppression + Provision flags so HOME key works without SetupWizard.
        adb_sh 'settings put system screen_off_timeout 2147483647; settings put system sound_effects_enabled 0; settings put global stay_on_while_plugged_in 0; settings put global window_animation_scale 0; settings put global transition_animation_scale 0; settings put global animator_duration_scale 0; settings put global captive_portal_server connect.rom.miui.com; settings put global captive_portal_use_https 0; settings put global hide_error_dialogs 1; settings put global show_first_crash_dialog 0; settings put global show_restart_in_crash_dialog 0; settings put global device_provisioned 1; settings put global wifi_scan_always_enabled 0; settings put secure user_setup_complete 1; settings put secure enabled_notification_listeners com.veradroid.home/com.veradroid.home.NotifService' >/dev/null 2>&1
        # 用不到的后台服务：通知排序助手常驻约 9–37 MB
        adb_sh 'pm disable-user --user 0 android.ext.services' >/dev/null 2>&1
        ep=$(pidof android.ext.services 2>/dev/null)
        [ -n "$ep" ] && kill $ep 2>/dev/null || true
        slim_after_boot
        if lowmem; then
            extra_dis=
            for p in com.android.printspooler com.android.managedprovisioning com.android.companiondevicesupport com.android.bookmarkprovider com.android.providers.calendar com.android.calendar com.android.sharedstoragebackup com.android.camera2 com.android.gallery3d; do
                pkg_installed "$p" && extra_dis="$extra_dis $p"
            done
            [ -n "$extra_dis" ] && adb_sh 'for p in'"$extra_dis"'; do pm disable-user --user 0 $p >/dev/null 2>&1; done' >/dev/null 2>&1 || true
            t "low-ram: persistent settings applied + extra pkgs disabled"
        fi
    fi
    lmk_tune          # 运行时参数，不持久：每次开机都要做
    proc_limit_apply  # 机型文件的 PROC_LIMIT（memory.sh）：同样不持久
    tune_vm_reapply   # Android /init.rc 在开机时改写了 dirty_*：boot_completed 后重新压回机型值
    adb_sh 'setprop log.tag.NetlinkListener S' >/dev/null 2>&1 || true  # build.prop 之外的兜底，压住 netd/vold EIO 噪声
    trust_unlock      # 剪贴板可读（见 trust_unlock）
    # 默认桌面固定为 VeraHome（装了自带“桌面”入口的应用后，系统会让用户重新选）。cmd 走 binder，不起 JVM，约 0.1 秒。
    adb_sh 'cmd package set-home-activity com.veradroid.home/.HomeActivity' >/dev/null 2>&1
    chmod 777 $SYS/data/media $SYS/data/media/0 2>/dev/null   # init / vold 会把它们改回 770，传书和读书应用都要能进去
    # 商店 / 传书 / 在线更新的下载暂存目录：宿主固定从这里 pm install。
    # 以前它可能不存在或者属主不对，商店点“安装”会报“无法创建下载目录”。
    # /data/media/0 is 0771 root:sdcard_rw on a clean image; VeraHome's uid is
    # not in that group, so it cannot even traverse into .upload. Fix the parent
    # too, or every transfer fails with "Permission denied".
    # 离线更新文件夹（lib/localupdate.sh）：装好就有这个文件夹和一份说明，用户才知道离线包往哪里放
    if [ ! -f $VD/update/README.txt ]; then
        mkdir -p $VD/update 2>/dev/null && cat > $VD/update/README.txt 2>/dev/null <<'RDME'
VeraDroid for Kobo Libra 2 离线升级目录

1. 离线系统升级：将 Veradroid-Libra2-x.y.z-upgrade.zip（或完整安装包 zip）放入本目录，
   下次启动 VeraDroid 时会自动校验并增量更新，也可在“系统与维护 -> 离线系统升级”中立即应用。
2. 自动安装应用：可将 Android 安装包（.apk）放入上级目录的 apps/ 文件夹，
   启动后会自动安装并删除原安装包。
RDME
    fi
    upload_dir_fix || t "after_boot: upload staging dir $SYS/data/media/0/.upload is not usable ($(ls -ldn $SYS/data/media/0/.upload 2>&1))"
    # 桌面的主题 / 状态目录 .vdhome：系统重装后 VeraHome 的 uid 可能变了（Scribe 2 模拟器实测 u0_a4 -> u0_a2），
    # 目录还属于旧 uid 时壁纸 / 自定义图标写不进去。每次开机把它交给当前的 VeraHome。
    hu=$(awk '$1 == "com.veradroid.home" { print $2; exit }' $SYS/data/system/packages.list 2>/dev/null)
    # /sdcard/VeraDroid（壁纸图库、自定义图标）也是 VeraHome 建的 0700 目录，同样要跟着换属主：rc089 矩阵 kt6-5192 上重装后
    # VeraHome 从 10006 变成 10001，这个目录还属于 10006，网页传壁纸报“空间不够：剩余 0 MB”、VeraDroid/icons 里的图标不生效。
    case "$hu" in ''|*[!0-9]*) ;; *) for hd in .vdhome VeraDroid; do [ -d $SYS/data/media/0/$hd ] && chown -R "$hu" $SYS/data/media/0/$hd 2>/dev/null; done ;; esac
    # VeraHome / VeraIME 的数据目录可能还属于重装前的 uid（installd 会拒绝建目录，设置与请求文件写不进去）。
    # container.sh 在容器启动前修一次；这里再修一次，覆盖启动期间 system_server 重建数据目录的情况。
    type appdata_owner_fix >/dev/null 2>&1 && appdata_owner_fix
    # WeRead and other readers keep downloads under /sdcard/Android/data and
    # /sdcard/WeRead.  The parents are often 0770 root:root after a clean
    # install, so the app's DownloadService never finishes.
    mkdir -p $SYS/data/media/0/Android/data $SYS/data/media/0/Android/obb \
             $SYS/data/media/0/WeRead $SYS/data/media/0/Download 2>/dev/null
    chmod 777 $SYS/data/media/0/Android $SYS/data/media/0/Android/data \
              $SYS/data/media/0/Android/obb $SYS/data/media/0/WeRead \
              $SYS/data/media/0/Download 2>/dev/null
    # Books pushed by the host are root:root 0600; KOReader runs as an app uid
    # and cannot read them. Make the book directory readable on every boot.
    mkdir -p $SYS/data/media/0/Books 2>/dev/null
    chmod 777 $SYS/data/media/0/Books 2>/dev/null
    find $SYS/data/media/0/Books -type f -print0 2>/dev/null | xargs -0 chmod 644 2>/dev/null   # 一次 chmod，不是每本书 fork 一次
    # installd creates per-app profile dirs here; a clean 32-bit image may not have
    # them, and then every new APK fails with create_app_data -1.
    ensure_installd_dirs
    # 安装时只做 interpret-only（装得快，传书 / 商店装 127 MB 的微信读书不用在安装里等 dex2oat），
    # 装完由 compile.sh 在后台低优先级编成 speed（F6）。APP_COMPILE=off 时保持以前的做法：
    # PW6 (957 MB) 安装时直接 speed；512 MB 机型 interpret-only。不在开机时编译（QEMU 上开机期间的 dex2oat 不可靠）。
    mt=$(awk '/^MemTotal:/{print $2}' /proc/meminfo)
    if [ "${APP_COMPILE:-auto}" != off ]; then
        adb_sh 'setprop pm.dexopt.install interpret-only; setprop pm.dexopt.bg-dexopt interpret-only' >/dev/null 2>&1
    elif [ "${mt:-0}" -ge 700000 ]; then
        adb_sh 'setprop pm.dexopt.install speed; setprop pm.dexopt.bg-dexopt speed' >/dev/null 2>&1
    else
        adb_sh 'setprop pm.dexopt.install interpret-only; setprop pm.dexopt.bg-dexopt interpret-only' >/dev/null 2>&1
    fi
    # 系统自带的 WebView（Chromium 52，读 /data/local/tmp/webview-command-line，调试版系统才有这个口子）。
    # 镜像里有空 GLES2（libGLESv2_vdnull，docs/webview-nogpu.md）时：不能 --disable-gpu——那样 WebView 不建同步合成器，
    # 网页正文永远空白；GPU 线程拿空 GLES2 建上下文，网页由 CPU 画。关掉要媒体服务的视频编解码探测（没有 mediaserver，
    # 探测会抛异常让 WebView 崩），关掉会画到 GPU 纹理里的加速 canvas / WebGL（空 GLES2 画不出东西，页面会自己退回软件）。
    # 旧镜像没有这个库：保持原来的 --disable-gpu（至少不崩）。
    mkdir -p "$SYS/data/local/tmp" 2>/dev/null
    chown 0:0 "$SYS/data/local/tmp" 2>/dev/null || true
    chmod 755 "$SYS/data/local/tmp" 2>/dev/null || true
    wv_tmp=$(mktemp "$SYS/data/local/tmp/.wv.XXXXXX" 2>/dev/null) || wv_tmp=
    if [ -n "$wv_tmp" ]; then
        if [ -f "$SYS/rootfs/system/lib/libGLESv2_vdnull.so" ]; then
            echo "webview --skip-gpu-data-loading --disable-accelerated-video-decode --disable-webrtc-hw-encoding --disable-webrtc-hw-decoding --disable-accelerated-2d-canvas --disable-webgl --disable-gpu-rasterization" > "$wv_tmp"
        else
            echo "webview --skip-gpu-data-loading --disable-gpu" > "$wv_tmp"
        fi
        chmod 644 "$wv_tmp" 2>/dev/null
        if [ -L "$SYS/data/local/tmp/webview-command-line" ] ||
            { [ -e "$SYS/data/local/tmp/webview-command-line" ] && [ ! -f "$SYS/data/local/tmp/webview-command-line" ]; }; then
            rm -rf "$SYS/data/local/tmp/webview-command-line" 2>/dev/null
        fi
        mv -f "$wv_tmp" "$SYS/data/local/tmp/webview-command-line" 2>/dev/null || rm -f "$wv_tmp" 2>/dev/null
    fi
    local d=$VD/apps f
    # 装好后删不掉的安装包（KT6 / Scribe 5.17+ 的加密存储上，中文文件名的 rm 会失败：用户诊断，
    # 每次进 Android 都把微信读书重装一遍，正在看书时被强制关掉）：按 名字 大小 修改时间 记下，以后跳过
    APK_DONE=$SYS/data/.vd-apk-done
    apk_key() { printf '%s %s %s' "$(basename "$1")" "$(apk_size "$1")" "$(stat -c %Y "$1" 2>/dev/null)"; }
    apk_done_has() { [ -f "$APK_DONE" ] && grep -qxF "$(apk_key "$1")" "$APK_DONE"; }
    for f in "$d"/*.apk; do
        [ -f "$f" ] || continue
        if apk_done_has "$f"; then t "after_boot: $(basename "$f") was installed before (file could not be removed), skip"; continue; fi
        # Never replace the system VeraHome/VeraIME with a data-app copy on every boot:
        # that force-stops Home, changes its code path and can leave the UI frozen.
        case "$(basename "$f")" in
            VeraHome.apk)
                if pkg_installed com.veradroid.home; then
                    t "after_boot: VeraHome already system app, skip"; continue
                fi ;;
            VeraIME.apk)
                if pkg_installed com.veradroid.ime; then
                    t "after_boot: VeraIME already installed, skip"; continue
                fi ;;
        esac
        t "after_boot: install $(basename "$f") ($(apk_size "$f") bytes)"
        # 文件本身就不是安装包（空文件、网页、没下载完）：不用起 pm，直接告诉用户
        if bad=$(apk_precheck "$f"); then
            apk_failed "$f" "$bad" ""
            continue
        fi
        # /data/local/tmp 在容器内可写；pm 需要读得到文件
        ensure_installd_dirs
        mkdir -p "$SYS/data/local/tmp" 2>/dev/null
        chown 0:0 "$SYS/data/local/tmp" 2>/dev/null || true
        chmod 755 "$SYS/data/local/tmp" 2>/dev/null || true
        rm -rf "$SYS/data/local/tmp/vdinst.apk" 2>/dev/null
        vdinst_tmp=$(mktemp "$SYS/data/local/tmp/.vdinst.XXXXXX" 2>/dev/null) || vdinst_tmp=
        if [ -n "$vdinst_tmp" ] && cp "$f" "$vdinst_tmp" 2>/dev/null; then
            chmod 644 "$vdinst_tmp" 2>/dev/null
            mv -f "$vdinst_tmp" "$SYS/data/local/tmp/vdinst.apk" 2>/dev/null || rm -f "$vdinst_tmp" 2>/dev/null
        else
            rm -f "$vdinst_tmp" 2>/dev/null
        fi
        # 安装期间不要冻结 Android（屏保 / 休眠时 sleep.sh 看这个标记）：冻在 dex2oat 中间，解冻后 PackageManager
        # 的线程还卡着，system_server 会被自己的 Watchdog 杀掉（用户诊断：屏保 4.5 小时后解冻，Android 重启）
        read -r mypid _ < /proc/self/stat; echo "$mypid" > $W/installing    # 本进程（after_boot 是后台子 shell，$$ 是早已退出的父进程）
        type compile_hold >/dev/null 2>&1 && compile_hold      # 后台编译拿着 PackageManager 的锁：先让开（compile.sh）
        if type wa_apkinst_status >/dev/null 2>&1; then wa_apkinst_status installing "$(basename "$f")" "start=$(date +%s)" from=apps
        elif type vp_kvw >/dev/null 2>&1; then vp_kvw $X/ctl/apkinst.status state=installing "name=$(basename "$f")" "start=$(date +%s)" from=apps; fi
        sz=$(apk_size "$f")
        r=$(adb_sh "cmd package install -r -d -g -S $sz < /data/local/tmp/vdinst.apk" 2>&1)
        case "$r" in *Success*) ;; *) r=$(adb_sh 'pm install -r -d -g /data/local/tmp/vdinst.apk' 2>&1) ;; esac
        type compile_release >/dev/null 2>&1 && compile_release
        rm -f $W/installing
        printf '%s\n' "$r" | tail -n 3 >> $LOG
        ist=error; printf '%s' "$r" | grep -q Success && ist=done
        if type wa_apkinst_status >/dev/null 2>&1; then wa_apkinst_status "$ist" "$(basename "$f")" "result=$(printf '%s' "$r" | tail -n 1)" from=apps
        elif type vp_kvw >/dev/null 2>&1; then vp_kvw $X/ctl/apkinst.status "state=$ist" "name=$(basename "$f")" "result=$(printf '%s' "$r" | tail -n 1)" from=apps; fi
        if printf '%s' "$r" | grep -q Success; then
            AB_ONCE=1      # 装了东西（可能是输入法）：下面的输入法设置要重做
            apk_tries_clear "$f"
            rm -f "$f" 2>/dev/null; [ -e "$f" ] && mv -f "$f" "$f.installed" 2>/dev/null
            if [ -e "$f" ]; then
                apk_key "$f" >> "$APK_DONE"; echo >> "$APK_DONE"
                t "after_boot: installed; could not remove the apk, recorded so it is not installed again"
            else
                t "after_boot: installed, apk removed"
            fi
        elif printf '%s' "$r" | grep -q 'Failure \['; then
            # PackageManager 明确拒绝了这个文件：每次开机重试也不会变，改名停掉重试，并告诉用户为什么
            apk_failed "$f" "$(apk_fail_reason "$r" "$f")" "$r"
        else
            # 没有拿到 PackageManager 的结论（中途停止 / 回到 Kindle / 系统重启）：留着下次开机再装，最多试 3 次
            n=$(apk_tries_inc "$f")
            if [ "$n" -ge 3 ]; then
                apk_failed "$f" "连续 $n 次开机都没能装完（安装过程中系统停止了）。可以在传书网页里重新上传安装。" "$r"
            else
                t "after_boot: install interrupted ($n/3), apk kept for the next boot"
            fi
        fi
        rm -f $SYS/data/local/tmp/vdinst.apk
    done
    # 输入法：VeraIME 装好后确保在已启用列表中；仅当默认输入法为空或所属包已卸载时才设为默认，保留用户第三方输入法
    if [ -n "$AB_ONCE" ] && pkg_installed com.veradroid.ime; then
        ime='com.veradroid.ime/.VeraImeService'
        cur_en=$(adb_sh 'settings get secure enabled_input_methods' 2>/dev/null | tr -d "\r\n'\"\\\`\$")
        case "$cur_en" in
            ''|null) adb_sh "settings put secure enabled_input_methods '$ime'" >/dev/null 2>&1 ;;
            *"$ime"*) ;;
            *) adb_sh "settings put secure enabled_input_methods '${cur_en}:${ime}'" >/dev/null 2>&1 ;;
        esac
        cur_def=$(adb_sh 'settings get secure default_input_method' 2>/dev/null | tr -d '\r\n')
        def_pkg=${cur_def%%/*}
        if [ -z "$cur_def" ] || [ "$cur_def" = null ] || [ -z "$def_pkg" ] || ! pkg_installed "$def_pkg"; then
            adb_sh "settings put secure default_input_method '$ime'" >/dev/null 2>&1
            t "after_boot: VeraIME enabled (default)"
        else
            t "after_boot: VeraIME enabled (kept default $cur_def)"
        fi
    fi
    # 软键盘随实体键盘一起弹出：虚拟键盘设备存在时 Android 默认 show_ime_with_hard_keyboard=0 不弹软键盘。
    # 只在装机 / 版本升级后做一次（AB_ONCE）：用户给实体蓝牙键盘手动改回 0 以后，后续开机必须尊重这个选择。
    if [ -n "$AB_ONCE" ]; then
        if ! grep -q 'name="show_ime_with_hard_keyboard" value="1"' "$SYS/data/system/users/0/settings_secure.xml" 2>/dev/null; then
            adb_sh 'settings put secure show_ime_with_hard_keyboard 1' >/dev/null 2>&1 &&
                t "after_boot: show_ime_with_hard_keyboard=1"
        fi
    fi
    [ -n "$AB_ONCE" ] && [ -n "$ABV" ] && echo "$ABV" > $ABM
    ( sleep 90; home_aot ) </dev/null >>$LOG 2>&1 &
    echo $! > $W/homeaot.pid
    ( sleep 5; weread_boot_prefetch ) </dev/null >>$LOG 2>&1 &
    echo $! > $W/prefetch.pid
    # 可选 DNS：settings.conf 里的 DNS_MODE 在开机后重新应用到 netd（DHCP 会把它改回自动）
    dns_apply
    # 12 / 24 小时制跟 Kindle（tz.sh；值没变就不写）
    type time_format_apply >/dev/null 2>&1 && time_format_apply
    type tz_sync_live >/dev/null 2>&1 && tz_sync_live       # 开机前按偏移猜的时区，后台已经查到准确名字时换掉
    # 后台瘦身（appslim.sh）：Android 已起来、$W/booted 已写下（appslim_tick 只在那之后工作）。低优先级、不挡开机。
    type appslim_all >/dev/null 2>&1 && ( appslim_lowprio; appslim_all boot ) </dev/null >>"$LOG" 2>&1 &
}

# Warm Linux page cache for WeRead's compact odex and core native libs after boot
# (only when MemAvailable >= 180 MB; low priority so UI stays responsive).
weread_boot_prefetch() {
    [ -f "$W/frozen" ] || [ -f "$W/saver_frozen" ] && return 0
    avail=$(awk '/^MemAvailable:/{printf "%d", $2/1024}' /proc/meminfo 2>/dev/null)
    [ "${avail:-0}" -ge 180 ] || return 0
    renice -n 19 -p $$ >/dev/null 2>&1 || true
    wdir=
    for d in "$SYS"/data/app/com.tencent.weread.eink-*; do
        [ -d "$d" ] && { wdir=$d; break; }
    done
    [ -n "$wdir" ] || return 0
    bytes=0
    odex="$wdir/oat/arm/base.odex"
    if [ -f "$odex" ]; then
        # Warm up to 24 MB of base.odex (entire speed-profile odex, or hot prefix of full speed odex)
        # without evicting active working set on 512 MB RAM.
        dd if="$odex" of=/dev/null bs=262144 count=96 >/dev/null 2>&1 || true
        sz=$(wc -c < "$odex" 2>/dev/null || echo 0)
        [ "$sz" -gt 25165824 ] && sz=25165824
        bytes=$((bytes + sz))
    fi
    for f in "$wdir"/lib/arm/libleveldb-android.so \
             "$wdir"/lib/arm/libmoai-sqlite.so \
             "$wdir"/lib/arm/libc++_shared.so; do
        [ -f "$f" ] || continue
        sz=$(wc -c < "$f" 2>/dev/null || echo 0)
        dd if="$f" of=/dev/null bs=262144 >/dev/null 2>&1 || true
        bytes=$((bytes + sz))
    done
    [ "$bytes" -gt 0 ] && t "prefetch: warmed WeRead page cache ($((bytes / 1048576)) MB)"
    return 0
}

# 小内存机型（< 700 MB：PW5 / KT5 / KT6 / 老机型）：ActivityManager 按“内存 + 屏幕尺寸”给 lmkd 选杀进程的门槛，
# Kindle 的大屏让它选了大屏手机那一档：文件缓存低于 72 MB 就连前台应用也杀。512 MB 的 Kindle 上微信读书（墨水屏版）
# 每 12 秒被杀一次、无限重启（KT5 模拟器实测）。开机后用 vdlmk 把门槛降下来（单位：页 = 4 KB）：
# 前台 8 MB、可见 12 MB、可感知 16 MB、备份 20 MB、缓存 24–32 MB。957 MB 的 PW6 不改。
lmk_tune() {
    mt=$(awk '/^MemTotal:/{print $2}' /proc/meminfo)
    [ -n "$mt" ] && [ "$mt" -lt 700000 ] || return 0
    if [ ! -e /sys/module/lowmemorykiller/parameters/minfree ] && [ ! -d /sys/fs/cgroup/memory ]; then
        t "lmk: kernel LMK and memcg absent; relying on zram + AM proc_limit=${PROC_LIMIT:-2} + bgtrim"
        return 0
    fi
    [ -x "$VD/bin/vdlmk" ] || { t "lmk: vdlmk missing"; return 0; }
    s=/proc/$P/root/dev/socket/lmkd
    i=0; while [ ! -S "$s" ] && [ $i -lt 30 ]; do sleep 1; i=$((i + 1)); done
    if [ -S "$s" ]; then
        "$VD/bin/vdlmk" "$s" 2048:0 3072:100 4096:200 5120:300 6144:900 8192:906 >>$LOG 2>&1 \
            && t "lmk: targets sent to lmkd" || t "lmk: vdlmk failed"
    else
        t "lmk: lmkd socket missing; targets could not be sent"
    fi
}
