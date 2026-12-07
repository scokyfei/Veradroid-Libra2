# 第三方组件

本文列出 VeraDroid 的 Kobo Libra 2 安装包和本仓库里带有、链接或分发的第三方组件，以及它们的许可和源码获取方式。
VeraDroid 自己的代码是 GPL-3.0-or-later（见 `LICENSE`）。
本仓库只含源码：预编译二进制、APK、字体和系统镜像不入库，下表“在哪里”一栏指 Kobo Libra 2 安装包里的位置。

发现错误请提 issue。

## 一览

| 组件 | 版本 | 许可 | 在哪里 | 形式 |
|---|---|---|---|---|
| FBInk | v1.25.0（未修改上游） | GPL-3.0-or-later | `bin/fbink`、`bin/fbdepth`、`bin/fbink-img`；静态编入 `veradroid-epd` | `veradroid-epd` 由 `tools/kobo/build-kobo-bin.sh` 编入；CLI 工具由上游 Kobo 构建经 `EXTRA_BIN_DIR` 打入安装包 |
| e2fsprogs（e2fsck、mke2fs、resize2fs） | 1.47.1 | GPL-2.0-only（库部分 LGPL-2.1 / BSD / MIT） | `bin/e2fsck`、`bin/mke2fs`、`bin/resize2fs`（系统镜像创建与扩容） | 官方源码 tarball 静态编译，未修改；可用 `tools/kobo/build-kobo-bin.sh`（`E2FSPROGS_TAR`）重编，未设时回退 `LEGACY_DIR/bin/` 预编译版 |
| uMTP-Responder（umtprd） | v1.10.2 | GPL-3.0-or-later | `bin/umtprd`（USB MTP 传书模式） | 未修改上游预编译静态二进制，由 `LEGACY_DIR/bin/` 打入安装包 |
| AOSP | android-7.1.1_r61 | 主要是 Apache-2.0，另有多种许可 | `rootfs.tar.gz`、`libandroid_runtime.so` | 编译产物（带本项目补丁） |
| Linux 内核模块 | 4.1.15（Kobo Libra 2 GPL 内核源码） | GPL-2.0-only | 安装包的 `kmod/`（`.ko` 不入库） | binder、ashmem、fuse、zram、tun、uinput 等内置或树外模块 |
| musl libc | Zig 0.13.0 构建时版本 | MIT | 静态链接进自编 Kobo 宿主程序 | `arm-linux-musleabihf` 静态链接 |
| glibc / GCC 运行库（libgcc） | 基础二进制构建时版本 | LGPL-2.1-or-later / GPL-3.0-or-later + GCC 运行库例外 | 预编译基础二进制 | 动态或静态链接 |
| Mozilla 根证书 | 构建时版本 | MPL-2.0 | 补进 rootfs 的 `/system/etc/security/cacerts` | 数据文件 |
| 霞鹜文楷 LXGW WenKai | 1.510 | SIL OFL 1.1 | `fonts/LXGWWenKai-Regular.ttf`（安装包；许可文本 `fonts/OFL.txt`） | 字体文件，未修改 |
| pinyin-data、phrase-pinyin-data、jieba 词频 | 上游数据；当前字典由 libime / fcitx5 数据生成 | MIT（上游）/ LGPL-2.1-or-later（当前字典，见 `android/packages/VeraIME/assets/NOTICE-pinyin.txt`） | VeraIME 的 `assets/pinyin.dat` | 提取后的数据 |
| BusyBox | Kobo 固件自带 | GPL-2.0-only | Kobo 系统的 `ash` | 系统工具 |

不随安装包分发、只在开发时使用的：eink-emulator（QEMU，测试用）、CI 里的 Zig / JDK / FBInk 检出（以各自的许可为准）。

## 详细说明

### FBInk（GPL-3.0-or-later）

- 上游：https://github.com/NiLuJe/FBInk ，基准版本 `v1.25.0`；本项目不修改上游源码。
- 构建与来源：
  - `veradroid-epd`：由 `tools/kobo/build-kobo-bin.sh` 用 Zig `arm-linux-musleabihf` 将 `display/legacy/epd.c` 与上游 `fbink.c`（`-DFBINK_FOR_KOBO`）一起静态编译。
  - `bin/fbink`、`bin/fbdepth`、`bin/fbink-img`：未修改的上游 Kobo 构建 CLI 工具，打包时由 `tools/kobo/build-release.sh` 从 `EXTRA_BIN_DIR` 复制进安装包。
- 因此 `veradroid-epd` 与上述 CLI 工具均按 GPL-3.0-or-later 分发；FBInk 自带的图像解码/字体等第三方代码许可见上游仓库说明。
- 对应源码：上游 `NiLuJe/FBInk` `v1.25.0` + 本仓库的 `display/legacy/epd.c` 与构建脚本。

### e2fsprogs（GPL-2.0-only）

- 上游：https://e2fsprogs.sourceforge.net/ ，版本 1.47.1，未打补丁。
- 构建与回退：`tools/kobo/build-kobo-bin.sh` 在设置 `E2FSPROGS_TAR` 时解压官方 tarball，用 Zig 交叉编译出静态的 `mke2fs`、`e2fsck`、`resize2fs`；未设置时 `tools/kobo/build-release.sh` 回退使用 `LEGACY_DIR/bin/` 中同版本未修改的静态预编译二进制。
- 对应源码 = 官方 1.47.1 tarball + 本仓库的构建脚本。

### uMTP-Responder / umtprd（GPL-3.0-or-later）

- 上游：https://github.com/viveris/uMTP-Responder ，版本 `v1.10.2`，未修改。
- 用途：安装包 `bin/umtprd`（由 `tools/kobo/build-release.sh` 从 `LEGACY_DIR/bin/` 打入），用于 Android 运行时的 USB MTP 文件传输。
- 对应源码：上游 `v1.10.2` 源码发布包。

### AOSP 7.1.1（Apache-2.0 等）

- 基础：`android-7.1.1_r61`，https://android.googlesource.com/ （`repo init -b android-7.1.1_r61`）。
- 本项目的改动全部在 `android/`：设备配置 `android/device/veradroid/`、整文件覆盖 `android/overlay/`（沿用被覆盖文件原来的许可，例如
  `android/overlay/hardware/libhardware/modules/gralloc/framebuffer.cpp` 是 Apache-2.0）、精确字符串替换的小补丁 `android/small-patches.py`。
- 系统镜像（安装包里的 `rootfs.tar.gz`）和 `libandroid_runtime.so` 是由上述源码编译出的。AOSP 由许多项目组成，许可各不相同，
  其中有 GPL / LGPL 的组件（例如 iptables 等用户态工具，以构建产物里的 `NOTICE` 文件为准）。
  分发系统镜像时，源码提供方式是：AOSP 上游标签 + 本仓库 `android/` 下的全部补丁。
- 镜像使用 AOSP 自带的测试签名密钥（`build/target/product/security/`），见 `SECURITY.md`。
- `android/mk-rootfs.sh` 会把 Mozilla 根证书补进 rootfs 的 `/system/etc/security/cacerts`（MPL-2.0）。

### Kobo Libra 2 内核模块（GPL-2.0-only）

- Kobo Libra 2 的 stock 内核是 4.1.15，带 `CONFIG_MODVERSIONS=y`。binder、ashmem、fuse、zram、tun、uinput 等按内核配置内置，
  或由树外模块提供；树外模块以 Kobo 发布的 4.1.15 GPL 内核源码为基准编译。
- 模块加载与设备节点处理见 `host/kobo/boot/lib/kmod.sh`；编出的 `.ko` 未入库，也不包含任何 Kobo 或 Amazon 的专有二进制。
- 内核模块受 GPL-2.0-only 约束；对应源码是 Kobo 发布的 4.1.15 GPL 内核源码加本仓库的模块源码/配置。

### musl libc、glibc 与 GCC 运行库

- Kobo 宿主程序（`veradroid-epd`、`veradroid-input`、`pivot_init`、`vdlmk`、`vdloopdio`、`vdmkswap`、`vdsqueeze`、`vdnocap`、
  `vdwdhold`、`vdwifiscan`、`vdbtkeys` 等）由 Zig 0.13.0 以 `arm-linux-musleabihf` 静态链接 musl libc；musl 是 MIT 许可，
  源码：https://musl.libc.org/ 。
- 预编译的基础二进制可能动态或静态链接 glibc / libgcc：glibc 是 LGPL-2.1-or-later，libgcc 是 GPL-3.0-or-later 加 GCC 运行库例外。
  对应源码可从所用工具链的发行版源码包获取，或见 https://www.gnu.org/software/libc/ 与 https://gcc.gnu.org/ 。

### 霞鹜文楷（SIL OFL 1.1）

- 上游：https://github.com/lxgw/LxgwWenKai ，字体内名称表写明版本 1.510（2025-01-16）。它基于 Klee One（同为 OFL 1.1）。
- 许可文本：`fonts/OFL.txt`（安装包里在 `fonts/OFL.txt`）。字体未修改，按 OFL 要求和许可文本一起分发；本仓库不带字体文件本身，构建时从上游下载。

### VeraIME 拼音数据

- `tools/ime/gen_pinyin_dict.py` 生成 VeraIME 的 `assets/pinyin.dat`；当前数据来自 libime / fcitx5 的 dict 与语言模型，
  完整来源、版本、SHA-256 和 LGPL-2.1-or-later 许可写在 `android/packages/VeraIME/assets/NOTICE-pinyin.txt`。
- 早期的 pinyin-data、phrase-pinyin-data、jieba 词频来源（MIT）保留为上游出处说明。
- 发布 APK 时应按 `android/packages/VeraIME/assets/NOTICE-pinyin.txt` 保留完整许可文本。

### Kobo BusyBox（GPL-2.0-only）

- 宿主脚本运行在 Kobo 固件自带的 BusyBox `ash` 上；本项目不打包 busybox，也不修改 Kobo 系统分区里的 busybox。
- Android 一侧使用 AOSP 自带的 toybox 和 mksh。

### Mozilla 根证书（MPL-2.0）

- 来源：https://curl.se/docs/caextract.html （构建时版本）。
- 用途：补进 Android 系统镜像的 `/system/etc/security/cacerts`，因为 2016 年的根证书已过期或缺失。许可文本按 MPL-2.0 随镜像分发。

### 自编的 hwcomposer 和系统库

- 安装包里的 `bin/hwcomposer.kindle.so` 由 `android/hwcomposer/hwc_kindle.c` 编出（本项目自己的代码）；
  `libandroid_runtime.so` 是 AOSP 7.1.1 的 `libandroid_runtime` 加本项目补丁（`android/overlay/`、`android/small-patches.py`）。
- 不包含 Kobo 或 Amazon 的任何专有文件：仓库里没有其固件、内核镜像、内核模块（`.ko`）或从固件里提取的库。

## GPL 组件的源码提供方式

本项目分发的 GPL 二进制有 FBInk、显示桥 `veradroid-epd`、e2fsprogs、`umtprd`，以及 Kobo Libra 2 的内核模块；系统镜像里另有 AOSP 自带的 GPL 用户态组件。
做法：

1. 每个发布的安装包都对应一个公开的 git 标签，本仓库包含全部自有源码、构建脚本和补丁。
2. 上游源码地址和精确版本写在本文里；发布页面同时给出这些链接。
3. 如果上游地址失效，维护者需要在发布页面附上对应源码的归档（GPL-3.0 第 6 条、GPL-2.0 第 3 条）。

## 其他资源

- `host/kobo/boot/poems.txt`：开机画面显示的古诗文名句，作者均为古代人物，属公有领域。
- 界面图标由 `VeraHome` 的 `Icons.java` 用代码绘制，不含第三方图标。
