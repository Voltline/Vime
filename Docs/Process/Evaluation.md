# 中文输入测评

改动中文候选生成、排序或纠错时，用 [eval.sh](../../Scripts/eval.sh) 的命名预设比较改动前后的结果。每个预设固定了题集、生成窗口、设备和对比方式，同名预设的两次运行可以逐题配对比较。

## 测评客户端

测评由测评客户端执行：它就是 Vime App，只是编译时加了 `VIME_EVAL` 条件，代码在 [ZhEvalRunner.swift](../../Vime/Testing/ZhEvalRunner.swift)。配置和题目都走内网：

1. `eval.sh` 编译客户端并装到手机（`--sim` 装到模拟器）。
2. [eval_client.py](../../Scripts/eval_client.py) 在 Mac 上起一个小 HTTP 服务（Wi-Fi 地址，端口 8765；可用 `VIME_EVAL_HOST`、`VIME_EVAL_PORT` 改），再用 `devicectl`（模拟器用 `simctl`）启动客户端，把服务地址、分片号和这次运行的随机口令传给它。
3. 客户端从 Mac 拉取自己的分片（题目、参数组、生成窗口），逐题通过真实的 `ChineseInputSession` 逐键输入，每做完一题就把结果发回 Mac，写进运行目录的 `out_<起点>.jsonl`。

`devicectl` 只负责安装和启动，题目和结果不再经过它。手机要和 Mac 在同一个网络里；每台手机第一次运行会弹出「本地网络」权限，点一次允许即可。正式版的 Info.plist 没有这项权限，只有测评编译才加。

- **实时进度。** 每 30 秒打印一行：已收到的结果数、预计剩余时间、各组参数当前的键盘首选率和生成首选率（只有比例，没有题目原文）。
- **出错立刻报告。** 客户端报错、4 分钟内没来拉取题目（多半是不在同一网络或没允许本地网络）、或 5 分钟没有发回结果时，马上打印 `SHARD FAILED`，整次运行以失败结束。
- **一次编译，多组参数。** `--variants` 让每道题在同一台手机上依次跑每组参数，各题之间轮换先后顺序，各组参数处在相同的发热和缓存条件下。
- **断点续跑。** `--resume` 接着同名运行继续：Mac 已收到的结果保留，客户端只跑缺的。
- **屏幕常亮。** 运行期间客户端关闭自动锁屏。

### 少编译：哪些东西不用重新编译就能改

客户端的初衷是尽量少编译、少安装。下面这些都由每次运行下发，换了不用重新编译：

| 类别 | 写法 | 内容 |
| --- | --- | --- |
| `generation` | `generation.leadMargin=3` | `ChineseSentenceGeneration.Tuning` 的全部字段 |
| `correction` | `correction.penalties.swap=0.8` | `ChineseSentenceCorrection.Tuning` 的全部字段 |
| `search` | `search.beam=24` | 约束生成的 beam、返回条数等（`ChineseConstrainedGeneration.Parameters`） |
| `spelling` | `spelling.sentenceInsertions=aeiou` | 纠错允许多打的字母 |
| `session` | `session.languageModel=false` | 生成窗口、模型排序、繁体、模糊音、拼写提示、部首查字 |
| `knobs` | `knobs.zh.newGate=1` | 新代码里用 `EvalKnobs` 读的命名开关和数值 |
| 题目 | `cases.json` | 每题可设 `layout`、`scheme`、`fuzzy`；带 `typed` 的题按原样输入（`pinyin` 给单独生成用），新题型只需改 Mac 端 |
| 记录 | `--record top=10,pool=false` | 每条结果保留几个键盘候选、几个生成结果、是否记录候选池 |

- 以后在上面这些结构体里加字段、或在新代码里加 `EvalKnobs`，下一次编译之后就能直接调，不用再改客户端。
- 每组参数都从线上默认值出发，组与组之间互不影响；字段名写错会在第一题之前直接报错，并列出可用的字段。
- 每次运行把所有字段的线上默认值和这次编译读到的全部 knobs 写进 `LABEL/knobs.json`，可以照着它写参数。
- 新代码先用 knob 包起来（`if EvalKnobs.isOn("zh.newGate") { … }`），编译安装一次，开关两种都能在同一次运行里对比。正式版里 `EvalKnobs` 只返回默认值，行为和没写一样。
- 只有不归上面任何一类管的代码改动，才需要重新编译。

**会覆盖手机上装的版本。** 测评客户端就是完整的 Vime 应用，bundle ID 相同，装上去会替换手机上原有的版本，打开应用只显示测评状态页。它和 `install_device.sh` 一样带 `VIME_DEVICE_BUILD`，键盘外观不变；测完用 `install_device.sh` 重新安装才能恢复正常应用。

**不会进正式包。** 客户端代码整体包在 `#if VIME_EVAL` 里，只有 `eval.sh` 在命令行上加这个条件；归档（`ACTION = install`）时 Validate Release Model 构建阶段遇到它就报错；`validate_app_resources.py`（CI 的资源检查）拒绝任何打开它的构建设置，并检查文件包裹和调用位置。

## 只认真机

测评结论只看真机结果。模拟器上生成的 p50 约 330 ms，超过 300 ms 的生成窗口，大量句子来不及生成，结论会被扭曲。`--sim` 只用来确认流程能跑通（编译、拷题、跑完、出报告），它的数字不写进任何结论。

## Mac 无头测评（`--mac`）

引擎输出类的问题（排序、纠错、准确率）先在 Mac 上跑，不占手机：`eval.sh PRESET LABEL --mac`。它默认用 `prepare_engine.sh` 取得固定版本的引擎，带 `VIME_EVAL` 编译引擎测试，放在引擎目录的 `.build/eval`，再起 `VIME_EVAL_MAC_SHARDS` 个（默认 4 个）测试进程，跑和手机上同一个测评入口，资源用应用的 `Shared/Resources`。要在改 pin 之前测引擎分支，用 `VIME_ENGINE_DIR` 指定那份引擎源码；和 pin 不一致或有未提交改动时会提示。

- 速度：holdout 820 题 8 个进程约 3 分钟。
- 和真机对照（2026-12-19，holdout 前 200 题，阈值 0.1）：首选 199/200 一致，误纠率相同。
- 时延、时间窗口和机型相关的问题仍然只看真机。

报告多一张「首选不合读音」表：首选能不能由实际打的键拼出来（每个字取某个读音或它的开头，所以缩写也算合读音）。干净输入（full、abbr）上的不合读音就是误纠；typo 题上合读音的正确首选不算纠错成功，不合读音的正确首选才是。读音表来自 `build_rime_dicts.py` 缓存在 `/private/tmp/vime-rime-sources` 的 pinyin-data，缺了就不出这张表。

## 预设

| 预设 | 题目 | 设备 | 生成窗口 | 预计耗时 | 用途 |
| --- | --- | --- | --- | --- | --- |
| `smoke` | 前 25 句 × 全拼/简拼 = 50 题 | 1 台手机 | 300 ms | 约 4 分钟 + 编译 | 改完先跑，确认流程和方向 |
| `ab-full` | 774 句 × 全拼/简拼 = 1548 题（batch1） | 2 台手机分片 | 300 ms | 约 23 分钟 + 编译 | 正式 A/B，合并前 |
| `holdout` | 410 句 × 全拼/简拼 = 820 题（batch2，未调参的新题） | 2 台手机分片 | 300 ms | 约 13 分钟 + 编译 | 确认改进不是在 batch1 上过拟合 |
| `typo` | 774 句 × 四类错字（多打、打错、相邻对调、漏打）= 3096 题 | 2 台手机分片 | 300 ms | 约 44 分钟 + 编译 | 改动纠错，需要看小幅差别时 |
| `typo-quick` | 每 5 句取 1 句 × 四类错字 = 616 题（与 `typo` 同 id） | 1 台手机 | 300 ms | 约 19 分钟 + 编译 | 改动纠错后的真机复核 |
| `bopomofo` | holdout 410 句用注音（大千、不打声调）+ 末字只打到声母的 303 句 = 713 题 | 1 台手机 | 300 ms | 约 20 分钟 + 编译 | 改动注音的整句生成或纠错后的真机复核 |
| `bopomofo-typo` | holdout 410 句用注音，每句一处错键（邻键）或相邻两键对调 = 820 题 | 1 台手机 | 300 ms | 约 23 分钟 + 编译 | 改动注音纠错后的真机复核 |
| `fuzzy` | 模糊音全开：holdout 305 句按平舌、前鼻音打（仍成音节才换）+ 205 句照常打 = 510 题 | 1 台手机 | 300 ms | 约 14 分钟 + 编译 | 改动模糊音下的生成或首选保护后的真机复核 |

300 ms 与线上的 `ChineseCandidateRanking.lateWindow` 一致。耗时按 2026-12 在 iPhone 16 Pro Max 和 13 Pro 上的实测估算：每台手机每题约 1.6 秒，另加安装和拷贝；首次 Release 编译另需几分钟。`bash Scripts/eval.sh --list` 打印各预设的题数和预计耗时。

## 用法

```sh
bash Scripts/eval.sh smoke dev-1204-base                    # 改动前，在 dev 上跑基线
bash Scripts/eval.sh smoke my-change --base dev-1204-base   # 改动后，与基线逐题比较
bash Scripts/eval.sh ab-full my-change --base dev-1204-ab   # 方向确认后再跑大预设
```

- `LABEL` 是这次运行的名字，结果写到 `~/Documents/new_benchmark/runs/LABEL`（在仓库之外）。同名目录已存在时脚本拒绝运行，加 `--yes` 才覆盖。
- `--base LABEL` 与同一预设的早先运行逐题比较。
- `--tuning "generation.rescoreWeight=1.1"` 只跑一组参数；旧的简写（`lambda`、`margin`、`c_swap` 等）仍可用。
- `--variants "base=;wide=generation.leadMargin=4,search.beam=24"` 一次编译跑多组（`;` 分隔组，`,` 分隔设置，组名在第一个 `=` 前，空即线上默认值）。`--variants-file FILE.json` 用 JSON 写同样的内容：`[{"name": "a", "generation": {...}, "knobs": {...}}]`。报告按组写到 `LABEL/variants/组名`，第一组之后的每组都与第一组逐题比较。
- `--record top=10,generated=5,pool=false` 调整每条结果记录的内容。
- `--resume` 接着中断的同名运行继续。
- `--limit N` 只取前 N 题，用作大预设前的小样本试跑。
- `--no-build` 复用上次的编译；换了代码就不要加。
- 手机由 `VIME_EVAL_DEVICES`（空格分隔的 UDID）按固定顺序指定，两次运行的同一分片落在同一台手机上。不设时取已连接的 iPhone，按名称排序。建议在 shell 配置里设好它。

## 流程

1. **先小后大。** 先在改动前的代码上跑 `smoke` 作基线，再在改动后跑 `smoke --base`。流程跑通、方向对了，再跑 `ab-full`（改纠错时加 `typo-quick`）。没跑过的组合先用 `--limit 50` 试跑，按实际耗时估算全量再铺开。
2. **基线和改动用同一预设、同一组手机。** 生成有少量随机性：同一配置跑两次，也会有个别题目结果不同。差几题不算结论，要看 p 值。
3. **看报告。** 每组给出键盘候选 top1/top3、生成 top1、生成耗时 p50/p95；有 `--base` 时按题配对，给出 +改善/−变差和精确 McNemar 检验的 p 值，并列出变差的题目 id（最多 40 个）。报告同时存为运行目录下的 `report.md` 和 `report.json`。
4. **错字题集按需跑。** 只有改到纠错、错键处理或首选替换的门控时才跑错字题集；只改排序参数、生成或界面时，`ab-full` 就够了。平时用 `typo-quick`：616 题只能检出较大的差别（全量 +105/−15 这一级），细的得失和调参放到离线复刻里做，`typo` 全量只在需要时跑。`typo-quick` 的题目 id 是 `typo` 的子集，同一台手机上跑过的 `typo` 可以直接作 `--base`。单台手机连续跑几十分钟会发热，长的测评不要在同一台手机上接连跑。
5. **下结论。** p < 0.05 且方向一致才算改进或退步。774 题、配对不一致率约 2.5% 时，能检出的最小差距约 1.6 个百分点；差距更小时，需要换更大的题集，或者认定"没有可测出的差别"。
6. **盯着后台任务。** 大预设要跑几十分钟。放到后台时看进度行和 `SHARD FAILED`；某个分片失败时报告也会标出"Incomplete"。中断了就用 `--resume` 接着跑。

## 本地工具与私有语料

题集在 `~/Documents/new_benchmark/`（可用 `VIME_EVAL_CORPUS` 改）。它是私有语料：不提交，不在文档、提交、PR 或聊天里引用原文，也不发给任何外部服务。报告只写数量、比例、p 值和题目 id。

`eval.sh` 只依赖一份不进 git 的本地文件 `Scripts/local_zh_eval.py`：它从语料生成 `cases.json`，只有它知道语料的文件布局。它在主 checkout 里，已写进 `.git/info/exclude`；在 worktree 里跑测评时先把它拷进来。

运行目录里的 `out_<起点>.jsonl` 含语料原文，只留在运行目录里。
