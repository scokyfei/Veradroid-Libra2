# 参与开发

欢迎提 issue 和 pull request。

## 提 issue

- 写清楚机型（Kobo Libra 2）、固件版本（Kobo 设置 → 设备信息）、VeraDroid 安装包和版本。
- 附上日志：`/mnt/onboard/.adds/Veradroid-Libra2/veradroid.log`（USB 连接后打开 `KOBOeReader` 分区，在 `.adds/Veradroid-Libra2/` 下）。
  **发出前请检查日志里有没有你的 Wi-Fi 名称、IP 地址、账号等个人信息。**
- 安全问题不要公开提 issue，见 `SECURITY.md`。

## 提交代码

- 一个 PR 只做一件事。说明改了什么、为什么、怎么验证的（真机 / 模拟器 / 静态测试）。
- 宿主脚本运行在 Kobo 自带的 BusyBox `ash` 上：只用 POSIX sh 语法，提交前跑 `sh -n`，并运行相关测试（GitHub Actions 也会跑）：
  ```
  FBINK_DIR=<path-to-fbink> REQUIRE_ALL=1 sh tests/kobo-libra2-test.sh
  sh tests/hwc-test.sh
  sh tests/ime-decoder-test.sh
  for t in tests/reader-*-test.sh; do sh "$t"; done
  ```
  `tests/hwc-test.sh` 需要 Linux 和 `gcc`；不满足时脚本会跳过。
- 不覆盖 Kobo 系统分区、不改启动分区、不刷内核；会删除用户数据的改动必须有备份和回退。
- 新文件请在开头加许可标识：shell 脚本放在 shebang 后面 `# SPDX-License-Identifier: GPL-3.0-or-later`，
  C / Java 放第一行 `// SPDX-License-Identifier: GPL-3.0-or-later`。AOSP 覆盖文件沿用原文件的许可。
- 引入新的第三方代码或二进制时，同时更新 `THIRD_PARTY.md`（来源、版本、许可、源码地址）。

## 许可

提交到本仓库的代码按 GPL-3.0-or-later 授权（AOSP 覆盖文件除外）。提交即表示你有权以这个许可提供这些代码。

不要提交任何闭源产品的代码、镜像、授权文件或从中提取的内容。
