# 中文输入测评

改动中文候选生成、排序或纠错时，用 [eval.sh](../../Scripts/eval.sh) 的命名预设比较改动前后的结果。每个预设固定了题集、生成窗口、设备和对比方式，同名预设的两次运行可以逐题配对比较。

## 只认真机

测评结论只看真机结果。模拟器上生成的 p50 约 330 ms，超过 300 ms 的生成窗口，大量句子来不及生成，结论会被扭曲。`--sim` 只用来确认流程能跑通（编译、拷题、跑完、出报告），它的数字不写进任何结论。

## 预设

| 预设 | 题目 | 设备 | 生成窗口 | 预计耗时 | 用途 |
| --- | --- | --- | --- | --- | --- |
| `smoke` | 前 25 句 × 全拼/简拼 = 50 题 | 1 台手机 | 300 ms | 约 4 分钟 + 编译 | 改完先跑，确认流程和方向 |
| `ab-full` | 774 句 × 全拼/简拼 = 1548 题（batch1） | 2 台手机分片 | 300 ms | 约 23 分钟 + 编译 | 正式 A/B，合并前 |
| `holdout` | 410 句 × 全拼/简拼 = 820 题（batch2，未调参的新题） | 2 台手机分片 | 300 ms | 约 13 分钟 + 编译 | 确认改进不是在 batch1 上过拟合 |
| `typo` | 774 句 × 四类错字（多打、打错、相邻对调、漏打）= 3096 题 | 2 台手机分片 | 300 ms | 约 44 分钟 + 编译 | 改动纠错时 |

300 ms 与线上的 `ChineseCandidateRanking.lateWindow` 一致。耗时按 2026-12 在 iPhone 16 Pro Max 和 13 Pro 上的实测估算：每台手机每题约 1.6 秒，另加安装和拷贝；首次 Release 编译另需几分钟。`bash Scripts/eval.sh --list` 打印各预设的题数和预计耗时。

## 用法

```sh
bash Scripts/eval.sh smoke dev-1204-base                    # 改动前，在 dev 上跑基线
bash Scripts/eval.sh smoke my-change --base dev-1204-base   # 改动后，与基线逐题比较
bash Scripts/eval.sh ab-full my-change --base dev-1204-ab   # 方向确认后再跑大预设
```

- `LABEL` 是这次运行的名字，结果写到 `~/Documents/new_benchmark/runs/LABEL`（在仓库之外）。同名目录已存在时脚本拒绝运行，加 `--yes` 才覆盖。
- `--base LABEL` 与同一预设的早先运行逐题比较。
- `--tuning "lambda=1.1,margin=3"` 把参数传给测试（`ZHEVAL_TUNING`），用于不改代码的调参。
- `--limit N` 只取前 N 题，用作大预设前的小样本试跑。
- `--no-build` 复用上次的编译；换了代码就不要加。
- 手机由 `VIME_EVAL_DEVICES`（空格分隔的 UDID）按固定顺序指定，两次运行的同一分片落在同一台手机上。不设时取已连接的 iPhone，按名称排序。建议在 shell 配置里设好它。

## 流程

1. **先小后大。** 先在改动前的代码上跑 `smoke` 作基线，再在改动后跑 `smoke --base`。流程跑通、方向对了，再跑 `ab-full`（改纠错时加 `typo`）。没跑过的组合先用 `--limit 50` 试跑，按实际耗时估算全量再铺开。
2. **基线和改动用同一预设、同一组手机。** 生成有少量随机性：同一配置跑两次，也会有个别题目结果不同。差几题不算结论，要看 p 值。
3. **看报告。** 每组给出键盘候选 top1/top3、生成 top1、生成耗时 p50/p95；有 `--base` 时按题配对，给出 +改善/−变差和精确 McNemar 检验的 p 值，并列出变差的题目 id（最多 40 个）。报告同时存为运行目录下的 `report.md` 和 `report.json`。
4. **下结论。** p < 0.05 且方向一致才算改进或退步。774 题、配对不一致率约 2.5% 时，能检出的最小差距约 1.6 个百分点；差距更小时，需要换更大的题集，或者认定"没有可测出的差别"。
5. **盯着后台任务。** 大预设要跑几十分钟，放到后台时定期看 `log_*.txt` 是否还在推进。某个分片失败时报告会标出"Incomplete"。

## 本地工具与私有语料

题集在 `~/Documents/new_benchmark/`（可用 `VIME_EVAL_CORPUS` 改）。它是私有语料：不提交，不在文档、提交、PR 或聊天里引用原文，也不发给任何外部服务。报告只写数量、比例、p 值和题目 id。

`eval.sh` 依赖两份不进 git 的本地文件，它们在主 checkout 里，已经写进 `.git/info/exclude`：

- `Tests/UIKit/Chinese/LocalZhGenerationEvalTests.swift`：测评用例。它通过真实键盘会话逐题输入，并写出 `out_<起点>.jsonl`。
- `Scripts/local_zh_eval.py`：从语料生成 `cases.json`，只有它知道语料的文件布局。

在 worktree 里跑测评时，先把这两个文件从主 checkout 拷进来。它们同样被排除，不会被提交。

旧的 `Scripts/local_zh_eval.sh` 只跑模拟器，现在只用来调试流程；正式测评一律用 `eval.sh`。
