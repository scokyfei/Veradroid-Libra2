# Kobo Libra 2 (N418) 功能变更与系统优化清单

本文档完整汇总 `kobo-libra2` 分支自项目启动（`5dc32b2`）至今在 **Kobo Libra 2（单核 i.MX6SL Cortex-A9 1 GHz + 512 MB RAM，Linux 4.1.15）** 上完成的**全部功能新增、精简/移除项、底层硬件修复**与**系统级优化措施**，并按作用范围分为：

1. **项目功能增删与硬件适配全景（新增功能 / 精简移除 / 关键硬件修复）**
2. **全局系统、内核与墨水屏显示层优化（对所有程序均生效）**

> 每次新增功能或调整优化措施后，请同步更新本清单。

---

## 零、项目全景：功能增删与底层硬件适配汇总

### （一）新增功能清单

| 类别 | 新增功能 | 核心说明 | 主要代码位置 |
| :--- | :--- | :--- | :--- |
| **系统移植与启动** | **Kobo Libra 2 容器底座与双入口启动** | 基于 `busybox unshare -m` + 静态 `pivot_init` + `HOSTNS=1` 共用 `wlan0`，集成 `binder_linux`/`kobo_zsmalloc`/`kobo_zram` 内核模块与 `madvise` 兼容垫片；支持从 **KOReader 插件** 与 **NickelMenu** 一键启动，自动暂停/恢复 Nickel 或 KOReader 与 `/dev/fb0`，退出后完全卸载 ext4 镜像不影响 USB 传书。 | `host/kobo/boot/`、`host/kobo/koplugin/`、`tools/kobo/build-kobo-bin.sh`、`deploy-kobo.sh` |
| **操控与手势** | **重力感应自动旋转 (`KFB_AUTO_ROTATE`)** | 读取 Kobo `kx122` 加速度计，支持 `0° ↔ 180°`（竖屏）与 `90° ↔ 270°`（横屏）实时无重启旋转，触摸坐标、手势与实体翻页键全部自动随动。 | `input/legacy/vinput.c`、`host/kobo/boot/lib/settings.sh` |
| | **实体翻页键互换 & 14 种可定制长按功能** | 支持 `PAGE_KEYS_SWAP` 上下键互换（跟随旋转），并可为上一页/下一页键分别配置 **14 种长按快捷动作**（`关` / `全刷消残影` / `返回` / `快捷面板` / `回桌面` / `切换应用` / `夜间反色` / `开关前光` / `前光调亮` / `前光调暗` / `截屏` / `开关Wi-Fi` / `立即休眠` / `返回Kobo`）与长按阈值（`0.35s–1.0s`）。 | `input/legacy/vinput.c`、`host/kobo/boot/action.sh`、`BlocksSettings.java`、`HostSettingsActivity.java` |
| | **左右边缘上下滑动无级调光 / 色温（含互换开关）** | 支持总开关 `G_EDGE_LIGHT` 与左右功能互换 `G_EDGE_LIGHT_SWAP`：默认靠近实体翻页键一侧调亮度、另一侧调色温，旋转后自动保持与按键同侧且上滑调高/下滑调低，50 ms 直写 sysfs 平滑无闪屏，松手弹出百分比角标，不干扰边缘轻点与横滑翻页。 | `input/legacy/vinput.c`、`settings.sh`、`BlocksSettings.java`、`HostSettingsActivity.java`、`HomeActivity.java` |
| | **底边三段手势与全局手势体系** | 适配 Elan 触摸屏并完整打通底边三段上划（左/中/右/停住）、顶边下拉快捷面板、双指轻点/长按/滑动、四角长按（默认左下角长按 2 秒返回 Kobo）。 | `input/legacy/vinput.c`、`host/kobo/boot/lib/input.sh` |
| **显示与阅读画质** | **阅读专属翻页动画 (`KFB_ANIM_MODE`)** | 实现 Kobo 硬件分段条带滑动动画，并通过 `HostService` `READER 0|1` + `vinput` `DIR` 门控**严格限定仅在阅读页翻页时生效**（桌面、书架、设置、弹窗、开/关书等过渡均不触发）。 | `display/legacy/epd.c`、`input/legacy/vinput.c`、`HostService.java` |
| | **Eclipse 硬件夜间波形 + KOReader 风格残影控制** | 支持夜间原生 `GLKW16`/`GCK16` 波形（`KFB_ECLIPSE`）、暗底压纯黑（`KFB_DARKCRUSH`）、大图后自动清残影（`KFB_HEAVY_FLASH`）、非翻页定时全刷（`KFB_GCN`）、切应用首屏全刷（`KFB_NEWWIN`）以及流畅/均衡/画质三档显示预设与单应用独立配置。 | `display/legacy/epd.c`、`host/kobo/boot/lib/appprof.sh`、`BlocksSettings.java`、`HostSettingsActivity.java` |
| | **4 档实时 E-Ink 文字笔锋加黑 (`KFB_FONT_GAMMA`) + 插图智能抖动 (`KFB_IMG_DITHER`)** | 在 Skia NEON 字形混合层对文字抗锯齿边缘做可调 Gamma 曲线加黑（`关 / 轻度 / 适中 / 浓郁`），翻页实时生效且对封面、插图灰阶零影响；同时在关闭全局抖动时，对页面中 `32×32` 灰度插图/封面瓦片自动做 4×4 Bayer 有序抖动，正文文字区保持零抖动锐利边缘（彻底绕过 Kobo EPDC v2 局刷硬件抖动错位 Bug）。 | `tools/kobo/libkobo_madvise.c`、`display/legacy/epd.c`、`settings.sh`、`BlocksSettings.java` |
| **电源与系统服务** | **6 大板块分层设置、真 `mem` 深度休眠、CPU 静止限频与无操作息灯** | 将 VeraHome 设置重构为 **6 大互斥一级板块**（`显示与阅读画质`、`按键与手势操控`、`电源与省电`、`网络与传书存储`、`桌面与外观`、`系统与维护`）+ 常用/高级二级分层，消除重复入口且零遗漏；锁屏后等待 EPDC 9s VEE 稳压即进入硬件 `mem` 深度休眠；无输入超 10s 自动将 CPU 最高频柔和限制在 `792 MHz`（触屏/按键瞬间恢复 `1 GHz`）；支持独立于休眠的「无操作自动息灯（`FL_TIMEOUT`，触屏/按键瞬间恢复原亮度）」；并补齐即时电量广播、屏保、WebAdmin、Wi-Fi 真开关、`ethernet-service-wifi.jar`、系统字体与原生 PNG 截屏。 | `input/legacy/vinput.c`、`host/kobo/boot/lib/sleep.sh`、`cmd.sh`、`BlocksHome.java`、`BlocksSettings.java`、`HostSettingsActivity.java` |

### （二）精简、移除与屏蔽项

| 移除 / 屏蔽项 | 具体变更与收益 | 涉及位置 |
| :--- | :--- | :--- |
| **移除全部 Kindle 专属接口与界面品牌字样** | 彻底移除 `lipc`、`initctl`、`/dev/shm`、`/mnt/base-us` 等 Kindle 宿主调用，并将 VeraHome APK、WebAdmin 及宿主脚本全面 Kobo 品牌化（静态测试确保零用户可见 Kindle 残留）。 | `host/kobo/boot/`、`android/packages/VeraHome/`、`tests/kobo-libra2-test.sh` |
| **隐藏 Kobo 不支持的设置项并移除常驻返回模式** | 隐藏不支持的 `ADB Wi-Fi`、Kindle 专属 `WIFI_PS` 选项；锁定 `RETURN_MODE=off`，退出 VeraDroid 时完整清理所有挂载与 loop 设备，确保 Kobo USB 传书永远可用。 | `host/kobo/boot/lib/settings.sh`、`BlocksSettings.java`、`HostSettingsActivity.java` |
| **移除 Android 原生 FUSE `sdcard` 守护进程** | 用极简 C 绑定挂载进程 `kobo-sdcard` 直接覆盖 `/system/bin/sdcard`，消除 `/sdcard` 读写全部 FUSE 上下文切换开销并常驻节省 ~4 MB RAM。 | `tools/kobo/kobo-sdcard.c`、`host/kobo/boot/lib/container.sh` |

### （三）关键实机硬件 Bug 修复

- **Elan 触摸屏重复 `ABS_MT_TRACKING_ID` 与唤醒幽灵触摸死锁**：修复 Elan 驱动每帧重复上报相同 `TRACKING_ID` 导致手势起点被重置的问题，以及深度休眠唤醒后内核残留槽位触发幽灵触摸锁死。
- **自动休眠 10 分钟定时误唤醒、充电不休眠与超时不即时生效**：Linux 4.1 内核 `alarmtimer_suspend()` 在挂起时重设 `rtc_ricoh619` 硬件闹钟（Android `healthd`/闹钟每 10 分钟唤醒一次）；现通过对比 `/proc/interrupts` 物理按键/霍尔传感器中断（`Power` / `Hall` / `PageUp` / `PageDown`）精准区分真人唤醒与伪唤醒，伪唤醒保持黑屏冻结并在 1 秒内静默重进 `mem` 深度休眠；移除 `sleep_watch` 的 `kobo_is_charging && continue` 限制使充电时正常息灯进屏保（拔线后 15 秒内自动升级为 `mem` 深度休眠），并改为每次动态读取 `SLEEP_TIMEOUT` 与校对时钟回跳。
- **EPDC v2 局部刷新边缘裁切与切页全黑闪帧**：修复 Kobo EPDC v2 局刷边界裁切错位，并过滤 Activity 切换瞬间的 >85% 纯黑未就绪过渡帧。

---

## 一、全局系统、内核与墨水屏显示层优化（对所有程序均生效）

这些改动位于 Linux 宿主机内核参数、E-Ink 显示桥（`veradroid-epd`）、输入桥（`veradroid-input`）及 Android 容器底座，**所有运行在 VeraDroid 里的程序（桌面、阅读器、工具类 App）均直接受益**：

| 优化项目 | 作用范围 | 具体实现与对所有程序的效果 | 代码位置 |
| :--- | :---: | :--- | :--- |
| **1. ARM NEON Skia 字形加速 (`KFB_SKIA_OPT=1`) + E-Ink 文字笔锋加黑 (`KFB_FONT_GAMMA`)** | **所有 Android 应用**（均可在设置开关/调档） | 通过 `libkobo_madvise.so` 将 Android `libskia.so` 的 `_ZN6SkOpts16blit_mask_d32_a8E`（A8 抗锯齿字形混合）与 `_ZN6SkOpts16blit_row_color32E`（半透明纯色填充）替换为 ARM NEON 向量实现（文字渲染提速 3～4 倍）；并在 `blit_mask_d32_a8` 字形层提供 **4 档可调 E-Ink 文字边缘 Gamma 笔锋加黑**（`0=关`、`1=轻度 1.30`、`2=适中 1.55(默认)`、`3=浓郁 1.85`），翻页实时生效，**仅加黑文字抗锯齿边缘与宋体细横画，对书架封面、插图和灰色 UI 零影响**。 | `tools/kobo/libkobo_madvise.c`、`host/kobo/boot/lib/settings.sh`、`android/packages/VeraHome/src/com/veradroid/home/BlocksSettings.java`、`HostSettingsActivity.java` |
| **2. CPU `interactive` 调速器、触屏瞬时升频、25 ms 单指窗口、实体翻页键可定制长按与左右边缘滑动调光 / 色温** | **全局所有程序** | 启动容器时将 `interactive` 调速器设为 `hispeed_freq=1000000`、`go_hispeed_load=75`、`timer_rate=20000`、`min_sample_time=60000`（退出容器自动恢复）；手指触屏或按翻页键瞬间将 `scaling_min_freq` 拉满 1 GHz 保持 150ms；双指手势等待窗口 `--window` 收紧至 **`25 ms`**；支持为实体上一页/下一页键分别配置 **14 种长按快捷功能**（`关` / `全刷消残影` / `返回` / `快捷面板` / `回桌面` / `切换应用` / `夜间反色` / `开关前光` / `前光调亮` / `前光调暗` / `截屏` / `开关Wi-Fi` / `立即休眠` / `返回Kobo`，长按时长 `0.35s–1.0s` 可调，自动跟随旋转与互换设置，设为「关」时按下即翻页零释放延迟）；并新增 **左右边缘上下滑动无级调光 / 色温（`G_EDGE_LIGHT=1`，支持开关与 `G_EDGE_LIGHT_SWAP` 左右边功能互换）**：默认**靠近实体翻页键一侧的边缘（`0°` 为右边、`180°` 为左边）调节亮度**（直写 `mxc_msp430.0/brightness`），**另一侧调节色温**（直写 `lm3630a_led/color`），开启互换后两侧对调；每 50 ms 平滑更新、松手弹出单次墨水屏百分比角标，旋转后逻辑上滑始终调高、下滑始终调低，边缘轻点与横滑翻页透传给应用不受影响。 | `host/kobo/boot/lib/memory.sh`、`host/kobo/boot/lib/input.sh`、`host/kobo/boot/action.sh`、`host/kobo/boot/lib/settings.sh`、`host/kobo/models/libra2.conf`、`input/legacy/vinput.c`、`android/packages/VeraHome/src/com/veradroid/home/BlocksSettings.java`、`HostSettingsActivity.java`、`HomeActivity.java` |
| **3. eMMC / loop `deadline` I/O 调度器与分设备预读调优** | **全局所有程序** | 将 `mmcblk0` 与 `loop` 设备切换为 `deadline` 调度器（`read_expire=100ms, write_expire=1000ms, fifo_batch=4, front_merges=1`），并将 `mmcblk0` 预读设为 `128 KB`、`loop` 设为 `64 KB`，**降低所有程序的随机读延迟，避免小文件 I/O 放大**。 | `host/kobo/boot/lib/memory.sh` |
| **4. ZRAM 256 MB + VM 参数 + 开机 `vdsqueeze 64` 预挤压** | **全局所有程序** | 配置 256 MB ZRAM（`swappiness=100, page-cluster=0, dirty_ratio=15, dirty_background_ratio=5, vfs_cache_pressure=80, min_free_kbytes=6144`）；开机 `boot_completed` 后执行 `vdsqueeze 64` 将 Zygote 与 `system_server` 启动期冷匿名页提前压入 ZRAM，并配合 `VeraHome` 在 `onStop()` 退后台时主动调用 `VMRuntime.trimHeap()`，**为前台应用多腾出 35～50 MB 可用物理内存**。 | `tools/src/vdsqueeze.c`、`host/kobo/models/libra2.conf`、`host/kobo/boot/lib/memory.sh`、`android/packages/VeraHome/src/com/veradroid/home/HomeActivity.java` |
| **5. `kobo-sdcard` 零 FUSE 存储绑定挂载** | **全局所有程序** | 使用极简 C 辅助进程 `kobo-sdcard` 直接以内核 `MS_BIND` 挂载 `/data/media/0` 到 `/mnt/runtime/{default,read,write}/emulated`，替代 Android 原生 `sdcard` FUSE 守护进程，**所有程序读写 `/sdcard` 零 FUSE 上下文切换开销，且常驻节省 ~4 MB 内存**。 | `tools/kobo/kobo-sdcard.c`、`host/kobo/boot/lib/container.sh` |
| **6. 墨水屏硬件日蚀夜间模式、残影消除、黑场过滤、弹窗收起清理与状态栏微刷合并** | **全局所有程序** | • Kobo 硬件 `GLKW16`/`GCK16` 日蚀夜间模式波形 + 暗部压黑（`dark_crush`）+ 可选全刷消残影；<br>• 过滤 Activity 切换瞬间的 >85% 全黑未就绪过渡帧，消除切页面黑闪；<br>• **目录/工具栏/弹窗收起自动清理 (`kobo_is_overlay_dismiss`)**：4×4 网格检测 UI 蒙层/极简线条工具栏收起回到干净正文背景时，自动升级为无黑闪 `REAGL`/`GLKW16` 质量刷新，彻底消除边框残影；<br>• **翻页动画仅限阅读翻页生效 (`READER 0|1` + `DIR` 门控)**：`HostService` 实时识别前台是否为阅读页（内置阅读器、`KOReader`、`Legado` 等）并通知 `veradroid-epd`，同时要求进入阅读页后的新翻页输入（`DIR 0..3`）且排除居中呼出菜单、目录/弹窗收起与返回/回桌面等导航动作，彻底杜绝桌面、书架、设置、开/关书等非翻页界面误触发翻页动画；<br>• **加载转圈动画防抖抑制 (`n_spinner_skip`)**：连续命中同一 `<= 180×180 px` 区域的加载菊花圈高频重绘自动降频至每 `600 ms` 一次，把单核 CPU 留给前台阅读排版线程并避免中心残影；<br>• **插图智能局部抖动 (`KFB_IMG_DITHER=1`)**：全局关闭抖动保证文字锐利的同时，按 `32×32` 瓦片自动识别灰度插图与封面并做 4×4 Bayer 有序抖动，图文兼得；<br>• 活跃阅读期（距上次翻页 `< 180s`）自动合并顶/底 `56px` 状态栏内宽度 `<= 360px` 的时钟跳分/电量微刷新，随下一次翻页一并刷出。 | `display/legacy/epd.c`、`host/kobo/boot/lib/epd.sh` |
| **7. Wi-Fi 传输层上报 + 阅读静止期 15s 自动 LPS 省电 + TCP 缓冲调优** | **全局所有程序** | • `ethernet-service-wifi.jar` 让 Android `ConnectivityManager` 正常上报 `TYPE_WIFI` / `TRANSPORT_WIFI`；<br>• **阅读静止期精细化 LPS**：触屏/按键瞬间（`action.sh poke`）唤醒 RTL8723DS 至 `LPS=0` 保证低延迟网络响应；亮屏静止阅读超过 `15 秒` 且无大流量下载时由 `wifi_ps_tick()` 自动切回 **`LPS=2 / IPS=0`**（省电 ~70～80 mA 同时保持关联态，WebAdmin 网页传书与 SSH 随时可达），仅整机休眠或退出时启用 `IPS=1`；<br>• TCP `rmem_max`/`wmem_max` 提升至 1 MB。 | `tools/kobo/patch-ethernet-wifi.py`、`host/kobo/boot/lib/network.sh`、`host/kobo/boot/action.sh` |
| **8. 后台 `VeraHome` 低频轮询、闲置 `VeraIME` 内存回收与双顶栏自动抑制** | **全局所有程序** | • `HostService.fgPoll` 兜底轮询间隔从 `10s` 放宽至 `120s`（依赖事件驱动 `ITaskStackListener`），消除前台看书时后台每 10 秒跨进程 Binder 唤醒与周期 GC；<br>• `bgnice_tick()` 在阅读前台期间自动对隐身闲置的 `com.veradroid.ime` 发送 `trim-memory COMPLETE` 并回收缓存辅助进程（`defcontainer`/`statementservice`/`externalstorage`）；<br>• 前台为自带顶栏的全屏阅读应用时自动调用 `StatusBarService.setAppSuppressed(true)` 隐藏 `VeraHome` 悬浮顶栏并取消其 60s 时钟定时器，避免双顶栏重叠与每分钟重绘唤醒。 | `android/packages/VeraHome/src/com/veradroid/home/HostService.java`、`android/packages/VeraHome/src/com/veradroid/home/StatusBarService.java`、`host/kobo/boot/lib/bgnice.sh` |
| **9. Android 框架 `boot.oat` + `services.odex` 离线 `--non-debuggable` 重编译支持** | **全局所有程序** | 提供 `tools/kobo/compile-boot-nodebug.sh` 与容器自动 bind-mount 支持（注：当前 VeraDroid 镜像 `/system/framework/*.jar` 为 AOSP `dex-stripped` 裁剪版，需配合未裁剪 AOSP `javalib.jar` 或 ROM 编译期关闭 `--debuggable` 使用，脚本已内置保护检测）。 | `tools/kobo/compile-boot-nodebug.sh`、`host/kobo/boot/lib/container.sh` |
| **10. 全局 Skia 字形缓存上限与紧凑 ART 堆默认值** | **全局所有程序** | Skia 字形缓存统一限制为 **8 MB / 4,096 字形**（兼顾中文文字渲染加速与低内存占用）；ART 虚拟机堆默认采用 **`minfree=2m, maxfree=8m, growthlimit=64m`** 的紧凑配置，避免后台或工具类进程吃满 512 MB RAM。 | `tools/kobo/libkobo_madvise.c`、`host/kobo/models/libra2.conf` |
