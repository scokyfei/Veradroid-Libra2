# Kobo Libra 2 墨水屏真机回归

在 VeraDroid 开发版目录运行。准备一本至少有两个可达章节、每章有足够页面的微信读书书籍。测试会推进该书的阅读进度。唤醒设备并等待回到首页，确保测试期间其他人不操作设备。记录设备方向、刷新模式和微信读书版本，便于对比两次结果。

| 场景 | 操作 | 通过条件 |
| --- | --- | --- |
| 普通翻页 | 在正文连续向前翻三页，每次等画面稳定 | 每次翻到新页，面板刷新完成，正文无缺行 |
| 跳章和全刷 | 从目录选择另一章，确认新章正文后，从快捷面板执行清残影 | 日志先记录跳章画面的刷新，再记录一次全屏闪刷及其完成；对刷前后的正文内容一致 |
| 快翻末帧 | 间隔约 0.55 秒快速翻三页，停下来等最后一刷 | 最后一次输入后有刷新提交及完成，画面稳定在新页；可用同一页起点按正常速度复核 |
| 返回首页和按键响应 | 退出阅读并回到 VeraDroid 首页，打开设置，再送入返回按键 | 退出阅读和按返回键后的刷新均完成，安卓窗口焦点回到首页 |

用相机或肉眼检查漏刷、残影和实物按键。自动化用软件注入按键、读页面指纹，并检查显示驱动的完成标记。

手工测试时，可在 Kobo 的 SSH 会话中临时打开显示耗时日志。结束后按 Ctrl+C 退出监听。

```sh
(
  flag=/tmp/veradroid/kfb/ctl/timing
  if [ ! -e "$flag" ]; then
    : > "$flag" || exit 1
    trap 'rm -f "$flag"' EXIT
    trap 'exit 130' INT
  fi
  tail -n 0 -f /tmp/veradroid/epd.log
)
```

## 自动执行

有本机的微信读书测试驱动 `weread_reproduce.py` 及其 ARM 监控程序时，可以用下面的回归入口。测试驱动负责连接设备、检查微信读书在前台、注入输入以及收集 Android 和 EPD 日志。输出路径须是该驱动目录下尚未存在的子目录。

```sh
python3 tests/bench/kobo-epd-live.py \
  --driver build/weread_bench/weread_reproduce.py \
  --monitor build/weread_bench/kobo_mon_io \
  --book '国富论（彩绘精读本）' \
  --chapter '第九章 论资本利润' --chapter '引言' \
  build/weread_bench/epd_regression
```

已有的测试目录可以在常规检出上离线复核，无需驱动和 Kobo。

```sh
python3 tests/bench/kobo-epd-live.py build/weread_bench/epd_regression
```

每组动作的时间戳和刷新完成情况位于 `ops.jsonl`，页面指纹和焦点检查位于 `events.jsonl`。面板全刷的判定要求 `epd_slice.log` 在操作窗口内出现 `1264x1680+0+0`、`full=1 flash=1`，并成功等待面板完成。跳章和显式全刷是两个分别计时的操作。
