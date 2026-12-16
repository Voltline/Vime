# 逐键对照

`cases.json` 包含人工设计的输入和可接受结果。`reference.json` 记录旧引擎对每条命令的预编辑、前五、上屏和首音节选项。分数按人工答案计算。旧版排名用于定位变化，新增的正确候选也能得分。

## 复现

在仓库根目录执行。生成旧版参考需要 macOS、Swift 工具链、含旧提交的 Git 历史及配套的 iOS 资源。比较现有结果只需要 Python 3。

```sh
ev=Native/evaluation
bash "$ev/capture.sh" ../Vime/Shared/Resources /tmp/legacy.json
python3 "$ev/compare.py" --capture /tmp/legacy.json --strict
python3 "$ev/compare.py" --native .build/native/vime-replay .build/native/demo.vdict --save /tmp/native.json
```

`capture.sh` 从固定提交导出临时包，增加取样入口，挂载宿主的资源目录。指定空目录 `VIME_PROBE_DIR` 可复用构建缓存。`--strict` 适用于同配置复测，任何一步出现差异都返回非零。跨引擎对比时看各布局分组的首选、前五、前五截断倒数排名均值及首个分歧。编辑类用例单独检查。无法执行的用例保留在分母中并计入 `missing`。日期类候选归一化为日期占位符，保留它们在列表中的位置。

## 基线来源

- 旧版为 Vime-Engine `0a20e47`，使用该提交的 `Package.resolved`、macOS SwiftPM Debug 构建。iOS 资源来自 Vime `c288d77` 的 `Shared/Resources`，Git 树 `88c424f0f52bf7808523fd5151954191e0aba5ed`。两次采集共用配置，48 组、每轮 289 个事件，逐步输出相同。
- 每组从新会话开始。关闭学习、神经排序、实时转换和联想，左侧上下文为空。日语同步查询，中文等待当前候选返回。这里测量文档编辑指令与首次就绪的候选，实际宿主渲染及模型耗时需在客户端测量。
- `platforms.json` 另存历史的两端候选样例。iOS 参考来自 Vime-Android `789de36` 的 `docs/ios-candidates.txt`，输入源为 iOS `a47e1fa`。Android 来自拆分试验在 arm64 模拟器上的仪器测试，按相同键串、模型开关和日期占位符对比，20 组前五顺序一致。该批使用异步候选与实时转换，和逐键基线分开统计。
- 设备验收仍需记录真机型号、系统、构建类型、资源版本、冷热启动与内存压力分组，比较同一台设备的旧版与新版。模拟器与桌面数据不能用于判定这些性能门槛。

## 全拼逐键输入体验

[typing.tsv](typing.tsv) 按目标短语分组，开发集 60 条、保留集 20 条。先固定分组，再生成输入。每条分别覆盖完整全拼、退格重输末键、简拼和首音节全拼加其余首字母。另在单个音节内遍历漏键、重键、相邻字母换位、同行邻键替换和跨行邻键替换。相同类型、相同按键序列只计一次。键盘坐标和 1.25 键距沿用 Swift 的 `PinyinSpellingCorrection.neighbours`。

用相同词典、两份 Release 构建运行 [typing_eval.py](typing_eval.py)。`before` 和 `after` 分别指向改动前后的 `vime-replay`，`pack` 指向完整词典。开发阶段先跑 dev，确定改动后再看 holdout。

```sh
for split in dev holdout; do
  python3 -B Native/evaluation/typing_eval.py "$before" "$pack" --split "$split" \
    --output "$split-before.json"
  python3 -B Native/evaluation/typing_eval.py "$after" "$pack" --split "$split" \
    --baseline "$split-before.json" --output "$split-after.json"
done
```

工具按宿主全拼默认选项启用简拼、中英混输、纠错和部分选词保留。每条路径使用新会话，按键逐个输入。目标必须完全匹配且消耗全部按键。报告保留目标在前 20 名内的排名，0 表示未命中。分组统计首选、前五、前二十的新增和丢失。比较时校验词典、语料、选项和路径集合。报告不输出候选正文。

当首选文字是目标文本的前缀时，下一步计入一次 `prefix_checks`。下一步首选为空或已偏离目标时，计入一次 `prefix_losses`。这项指标用于定位中途跳变，需结合分母判断。路径由人工目标扩展而来，长词会生成更多变体。命中率只描述这批回放，未计入真实输入频率、个人学习、异步模型或真机时延。

### 单独修正整词纠错边界（7b335a4）

基线为 `2f4da48`，词典 SHA-256 为 `ebfb204865b1ef6161ca4d56c25047bc0916ad09cf5d3d9b707ea3315f0144f6`。下表对比修正前后的 C++ 解码器。Swift 只参与边界判定测试。

| 分组 | 路径 | 输入操作 | 首选 | 前五 | 前二十 | 前缀丢失 / 检查 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 开发 | 3,485 | 33,496 | 2,211 → 2,217 | 2,818 → 2,921 | 2,826 → 2,929 | 4,331/8,595 → 4,332/8,600 |
| 保留 | 1,181 | 11,316 | 759 → 763 | 946 → 970 | 951 → 975 | 1,305/2,834 → 1,305/2,834 |

前五新增的 127 条中，邻键替换占 100 条，漏键 22 条，换位 4 条，重键 1 条。完整输入、简拼、混拼、退格重输的命中数均未变化。前二十范围内没有目标排名下降。开发集有一条跨行误触路径多了一次前缀丢失，保留集无新增丢失。保留集在早期邻键实验中也曾评估，后续大规模调参应另留未查看过的样本。

Swift 的 `PinyinSpellingCorrection.wantsCorrection` 在 4～14 个字母内，对已组成完整音节的组句最多允许 4 个音节，完整词条保持原样。C++ 移除了组句额外的 8 字母限制，按完整音节最少切分数判断。保留原有无中文路径兜底以及长句通道。未改变评分权重，也未向 Rime 原本只处理同行替换的音节层加入跨行替换。

[word_correction.tsv](word_correction.tsv) 由旧 Swift 判定测试与 C++ 独立回放共用。各列为输入切分、按音节拆开的字面结果、目标读音、目标词、是否允许整词纠错。用受控词典检查首选保留、纠错召回、按键消耗和选择上屏。执行 `swift test --filter WordCorrectionBoundaryTests` 和 `ctest --test-dir "$build" -R word-correction --output-on-failure`，其中 `build` 指向已构建的 Native CMake 目录。

### 正常输入误纠检查

[control.tsv](control.tsv) 单列 41 条正常表达，分别用全拼、退格重输、简拼和首音节全拼加首字母回放。每条路径分别打开和关闭 `VIME_SPELLING`，其余设置相同。关闭时目标首选正确、开启后失去首选，计为 `displaced`。相反方向计为 `rescued`。两项分开报告，收益无法抵消误纠。这个检查只能发现原本能首选命中的目标被挤掉，不覆盖原本已错的首选。

```sh
python3 -B Native/evaluation/typing_eval.py "$after" "$pack" --split control \
  --check-displacement --output control.json
```

在上述词典和修正前的 C++ 基线上，关闭纠错时 164 条路径有 87 条首选正确。开启后有 7 条混拼被误纠。比如 `dianyp` 已经匹配“电影票”，但原先只凭中间音节有缩写就将“点评”提到首位。

旧版 Swift 的 `collectCorrections` 只允许明确胜出的句级纠错接管首选。新引擎在没有句级模型证据时，对已匹配单个词条、首音节完整且后续每个音节都恰好输入一个首字母的情况，保留当前首选，仍可选中纠错项。按同一方法复测，87 条原本正确的首选全部保留，混拼首选从 5/41 回升到 12/41。检测命令在基线上失败，在修正后通过。

其中“手机壳”是在错误分析后新增的第 41 条回归样本。`shoujk` 同时是“手机”末字母误触和“手机壳”的混拼。实验中将 Swift 句级模型的 `partialLeadMargin = 4.0` 按词典对数代价折成 4000，仍把“手机”提到了“手机壳”前。词频无法反映当前上下文，因此没有采用这个换算。两种意图均保留在回放中，分别观察代价。

### 两项修正合并后的结果

相同词典、相同基线，常规 4,666 条路径与正常输入对照组分开统计。

| 分组 | 首选 | 前五 | 前缀丢失 / 检查 |
| --- | ---: | ---: | ---: |
| 开发 | 2,211 → 2,208 | 2,818 → 2,921 | 4,331/8,595 → 4,342/8,529 |
| 保留 | 759 → 762 | 946 → 970 | 1,305/2,834 → 1,305/2,815 |
| 正常输入对照 | 80 → 87 | 109 → 109 | 223/425 → 219/430 |

常规组首选新增和丢失各 21 条，丢失的目标均退至第二。前五新增 127 条，没有丢失。首选净值持平，输入中前缀丢失比例略升。对照组用于监测误纠，与常规组有按键重合，不能相加推断用户输入分布。

### 同键会话对照和模型覆盖

从仓库根目录运行以下测试。设置 `pack` 为全量词典路径，`resources` 为含 RimeData.bundle、中文 V2 Core ML 模型和分词器的资源目录。旧引擎使用当前仓库的 Swift 和 Rime，输出文件不含候选原文。

```sh
VIME_TEST_PACK="$pack" VIME_RIME_DATA="$resources/RimeData.bundle" \
  VIME_TYPING_REPORT=/tmp/vime-typing.json swift test --filter TypingParityTests
VIME_TEST_PACK="$pack" VIME_MODEL_BUNDLE="$resources" \
  VIME_COVERAGE_REPORT=/tmp/vime-coverage.json swift test --filter ModelCoverageTests
```

两次测试共用 121 条表达，每条生成全拼、简拼和首音节全拼的混拼。相同键串可能对应多种目标，统计单位是输入意图。以下结果使用上文同一词典，修改前基线为 `fd477f4`。

**逐键会话。** 两边关闭模型，每键等待候选就绪，末键再留 150 毫秒观察晚到的词级纠错。共比较 2,177 步。报告包含预编辑文本是否一致、分隔位置、音节栏是否一致、首选是否一致和前五内目标排名。排名 0 表示未进前五。旧版首选一致率与人工目标命中率分开解读。

| 末键结果 | 旧版首选命中 | 新版修改前 → 修改后 | 两端首选相同 | 新版前五命中 |
| --- | ---: | ---: | ---: | ---: |
| 全拼 | 113 | 111 → 111 | 119/121 | 119 |
| 简拼 | 27 | 26 → 26 | 116/121 | 56 |
| 混拼 | 68 | 63 → 65 | 95/121 | 86 |

最长音节可能吞掉下一个首字母，也可能把两个首字母连读。保留原切分，再查完整首音节加逐字首字母的词条，按已有词典读音、显式分隔和代价校验。恢复了 `huangdf` 的“换个地方”和 `zhuyaq` 的“注意安全”。常规组和正常输入对照组分别有一条目标排名提高，前二十内均未发现目标排名下降。

**模型批次。** 使用真实宿主每串末键的排序批次，最多 8 个候选。用中文 V2 在空上文下对候选打分，按宿主顺序回填，未送入模型的批次保留原首选。这里给离线推理 30 秒预算，排除键间取消和冷启动超时的影响。表中“进入批次”仅说明模型有机会选择目标。

| 输入方式 | 进入批次 | 新版关闭模型 | 新版开启模型（修改前 → 修改后） |
| --- | ---: | ---: | ---: |
| 全拼 | 118/121 | 111 | 116 → 116 |
| 简拼 | 66/121 | 26 | 34 → 34 |
| 混拼 | 91/121 | 65 | 61 → 69 |

当首选是已核实的混拼词条时，宿主用 `rankMixedCorrections` 标注排序批次中改键候选的下标。空上下文时，纠错项不能仅凭模型偏好越过该首选。有上下文时，纠错项须超过字面词条 4.0 个对数概率单位，等于阈值仍保留字面词条。该值沿用 Swift 的 `ChineseSentenceCorrection.partialLeadMargin`，只用于模型分数。其他候选继续按原有方式竞争。

以“手机壳 / 手机”“电影票 / 点评”“充电器 / 重庆”各设两种上文，六个预期首选均命中。便携模型另验证了“手机壳 / 手机”的无上文保护和强上文切换。这是针对性回归检查。普通上文中的误纠、异步到达后的候选跳动和真机延迟仍需独立评测。

## 中文与日语长短句对照

[quality.tsv](quality.tsv) 使用四列，依次为布局、样本分组、按键和可接受的文本。简繁两种目标用 `|` 分隔。每个中文布局输入 15 组，日语假名与罗马字各 15 组。中文四字起归为长组，日语按六个假名起归为长组。每条独立开会话，输入中间不主动选词。形码长组考察连续编码，未模拟逐字按空格。每组样本量仅 5 到 10，适合发现回归。

```sh
ev=Native/evaluation
python3 -B "$ev/quality.py" --native .build/native/vime-replay /path/to/all.vdict --check
```

工具按键回放，在最后一步分别统计各布局长短组的首选、前五命中数和前五截断平均倒数排名。`--check` 在任一组的首选或前五命中数低于旧版时失败。`rank_drops` 列出逐条排名下降，`review` 列出未命中首选的候选原文。工具随后重放可见目标的 `:pick=N`，按候选下标直接选词，核对只提交一次、预编辑清空且没有剩余候选。`selections.groups` 按布局和长度分别列出直接选中、前五缺失和选中失败的数量。`--check` 遇到错误上屏也会失败。未进入前五的词单列，未测量滚动、分页、分段选词或真机触控成本。

要复跑选词，给 `quality.py --native` 追加 `--selections` 并保存输出的 JSON。把它作为下方跨平台评测的 `--cases` 输入，iOS 脚本接收它作为第五个参数。该组使用关闭模型时的候选下标。回放工具只在最后一个事件尝试打分，因此选词组不衡量模型排序效果。

旧版与上方基线使用同一份 Swift 探针与资源。[quality-reference.json](quality-reference.json) 保留前五个候选与已上屏前缀拼接后的文本。五笔四码自动上屏且无剩余输入时，按已写入的文本计分。复核时先在临时目录重新取样。

```sh
tmp=$(mktemp -d)
python3 -B "$ev/quality.py" --cases > "$tmp/cases.json"
bash "$ev/capture.sh" /path/to/Shared/Resources "$tmp/legacy.json" "$tmp/cases.json"
python3 -B "$ev/quality.py" --compact "$tmp/legacy.json" > "$tmp/final.json"
diff -u "$ev/quality-reference.json" "$tmp/final.json"
```

初次对照使用 `b4df06b`、关闭模型和学习。旧版 150 条中首选 122、前五 130。原生版首选 133、前五 144。原生版仍有三条速成、两条粤拼和一条九宫格未进前五。原有 48 条逐键用例继续单独统计。

## 原生跨平台评测

这里直接运行由同一份 C++ 源码构建的回放程序。每个模式只映射一次词典，每条用例单独建会话。比较全部按键的预编辑、UTF-16 光标、提交、音节列表和每项候选的文字、读音、消费范围与代价。模型模式只在最后一步重排相同消费范围的前八项。报告单列评分数、耗时和跨平台浮点分差。

在 Apple Silicon 上从仓库根目录运行。准备 CMake、Ninja、Android NDK、adb、simlease、Python 3 及 msgpack。用环境变量 R 指向含 VimeML 权重的资源目录，ANDROID_SERIAL 指向测试模拟器。中文、日语各使用一份 model.vimeml 和一个 SentencePiece 分词器。两端用同一组文件。整个过程无需构建键盘客户端。

```sh
ev=Native/evaluation
dir="$PWD/.build/matrix"
mkdir -p "$dir"
cmake -S Native -B "$dir/host" -G Ninja -DCMAKE_BUILD_TYPE=Release -DVIME_MODEL=ON -DVIME_MODEL_RESOURCES="$R"
cmake --build "$dir/host" -j 4
ctest --test-dir "$dir/host" --output-on-failure
python3 -B Native/tools/language_pack.py "$dir/all.vdict" --cache "$dir/words" --fetch \
  --compiler "$dir/host/vime-dictc" --layouts zh nineKey shuangpin bopomofo cangjie quick wubi jyutping ja korean english
cmake -S Native -B "$dir/sim" -G Ninja -DCMAKE_BUILD_TYPE=Release -DVIME_HOST_TOOLS=OFF -DVIME_REPLAY=ON -DVIME_MODEL=ON \
  -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT=iphonesimulator -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=18.0
cmake --build "$dir/sim" -j 4
cmake -S Native -B "$dir/android" -G Ninja -DCMAKE_BUILD_TYPE=Release -DVIME_HOST_TOOLS=OFF -DVIME_REPLAY=ON -DVIME_MODEL=ON \
  -DCMAKE_TOOLCHAIN_FILE="$ANDROID_NDK_HOME/build/cmake/android.toolchain.cmake" -DANDROID_ABI=arm64-v8a -DANDROID_PLATFORM=android-28 -DANDROID_STL=c++_static
cmake --build "$dir/android" -j 4
python3 -B "$ev/capture_matrix.py" "$dir/host/vime-replay" "$dir/all.vdict" "$R" "$dir"
python3 -B "$ev/capture_matrix.py" "$dir/android/vime-replay" "$dir/all.vdict" "$R" "$dir" --android "$ANDROID_SERIAL"
bash "$ev/ios-matrix.sh" "$dir/sim/vime-replay.app/vime-replay" "$dir/all.vdict" "$R" "$dir"
python3 -B "$ev/matrix.py" --captures "$dir"
```

iOS 脚本用 `simlease run` 取得设备，仅使用租约中的 `SIMLEASE_UDID`，命令退出时归还。Android 脚本创建单独的临时目录，结束时清理本次传入的文件。离线重排按每项与最高对数概率之差的 256 倍增加词典代价，单项上限 50000。30 秒截止时间用于记录慢请求，宿主需要按自身首屏预算提前冻结。

### 2026-12-13 扩展语料复测

下面的命令使用上述构建目录，将原始样例和长短句样例合为一轮。部分短词在两组里都出现，所以 198 是回放次数。

```sh
out="$dir/extended"
mkdir -p "$out"
python3 -B "$ev/quality.py" --combined > "$out/suite.json"
python3 -B "$ev/capture_matrix.py" "$dir/host/vime-replay" "$dir/all.vdict" "$R" "$out" --cases "$out/suite.json"
python3 -B "$ev/capture_matrix.py" "$dir/android/vime-replay" "$dir/all.vdict" "$R" "$out" --android "$ANDROID_SERIAL" --cases "$out/suite.json"
bash "$ev/ios-matrix.sh" "$dir/sim/vime-replay.app/vime-replay" "$dir/all.vdict" "$R" "$out" "$out/suite.json"
python3 -B "$ev/matrix.py" --captures "$out" --cases "$out/suite.json"
```

资源指纹为 `6fea00095937d03f88cfe4a1952827bc3dc95b8a57d8c7647351691e64a2efe3`。调整形码词组、粤拼词频与时间短语后，长短句组首选 140/150，前五 150/150。三端每种模式的 1,592 步状态和有序候选一致，模型分数最大差值为 0.0001。

| 模式 | 评分批次 / 评分项 | 首选命中 | 前五命中 | 编辑通过 | 前五发生变化 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 词典 | 0 | 180/194 | 194/194 | 4/4 | 0 |
| 中文重排 | 83 / 664 | 180/194 | 194/194 | 4/4 | 71 |
| 日语重排 | 42 / 336 | 182/194 | 194/194 | 4/4 | 37 |

普通话模型仅用于全拼、九宫格、双拼和注音。试验中给粤拼启用普通话模型会将「我哋一齊去食飯」从第一位降至第三位。按 Swift 的布局规则排除粤拼和形码后，该词保留首选。日语重排改善了「行きたい」的假名和罗马字两例。这批样例用于定位和修复问题，仍需独立语料评估实际命中率。

在 `a5a0427` 上重跑相同输入，三端各模式的状态摘要与上次一致。另用同一词典验证 150 个可见目标的直接选词，包含 1,303 次输入和 150 次选择。三端均正确提交全部 150 个目标，结果摘要为 `b28bbd7933abf8966c9cb13dc0ae42fbc3a64a7f4dcf2257fcd0ab52a24cacd5`。

### 2026-12-13 首轮记录

这轮曾对所有中文布局评分。完整词典 SHA-256 为 `e4c8591821c192dec09ec177caa647da518e36a076045072d2047d3c99986114`。使用中文 V2、日语 V6 的 VML1 INT8 权重，空上下文，关闭学习。macOS、iOS 27.3 模拟器、Android arm64 模拟器各运行三种模式。每种模式的 48 条用例、289 步状态跨平台一致。

| 模式 | 批次 / 评分项 | 首选命中 | 前五命中 | 编辑通过 | 前五发生变化 | 最大对数分差 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 词典 | 0 | 40/44 | 44/44 | 4/4 | 0 | 0 |
| 中文重排 | 29 / 216 | 40/44 | 44/44 | 4/4 | 18 | 0.0001 |
| 日语重排 | 12 / 96 | 40/44 | 44/44 | 4/4 | 9 | 0.00001 |

| 评分耗时（毫秒） | 中文 p50 / p95 / p99 | 日语 p50 / p95 / p99 |
| --- | --- | --- |
| macOS | 9.64 / 14.26 / 15.48 | 14.04 / 18.26 / 18.26 |
| iOS 模拟器 | 12.07 / 20.66 / 22.12 | 24.34 / 39.09 / 39.09 |
| Android 模拟器 | 17.76 / 29.05 / 34.24 | 31.21 / 42.71 / 42.71 |

时间包含候选复制、分词、模型评分与提交新顺序，不含资源加载和宿主绘制。表中是一轮串行测量。另一轮 Android 模拟器日语 p95 达到 181 毫秒。样本小且受主机负载影响，真机预算仍需单独测量。当前语料的首选没有改善，默认保留词典模式。

### 模型参与候选搜索

在 macOS 上用同一份中文 V2 模型和分词器。沿用上面的 `pack` 和 `resources`。从根目录用 SwiftPM Debug 分三个进程顺序运行，避免模型队列互相争用。

```sh
out=$(mktemp -d)
for engine in old new search; do
  VIME_TEST_PACK="$pack" VIME_TEST_KEYBOARD_RESOURCES="$resources" \
    VIME_RIME_DATA="$resources/RimeData.bundle" VIME_LIVE_ENGINE="$engine" \
    VIME_LIVE_REPORT="$out/$engine.json" swift test --filter LiveModelTests || break
done
python3 Native/evaluation/live_compare.py "$out/old.json" "$out/new.json" "$out/search.json"
```

旧版走 Swift/Rime，新版走 NativeInputSession 和全量 vdict。各自使用临时用户目录，空上文，不选词。每键间隔 40 ms，末键后 60 和 400 ms 读取候选栏前五。按语料顺序配对，保留相同键串的不同目标。报告中的 `keyMS` 只计同步按键处理时间。

第三轮在新版旁路运行搜索。前两轮用于比较实际会话，第三轮同时保留本轮原始排名（shadow-base），用于隔离搜索带来的变化。搜索结果只在测试中合并，不写回会话。模型看不到评测目标。

- 沿用旧版 4～48 个字母、停顿 80 ms、预算 300 ms 的设置。只处理能在原生候选中定位到整串中文首选的输入。超时或前五变化时保留本轮原结果。
- 从 vdict 的 `chineseCharacterReadings` 建立读音约束，每步只扩展符合拼音的模型 token。用任务分数加 1.6 倍语言模型分数比较路径。全拼沿用 1.0 的领先门槛，用户短语、词典整词、纠错首选和无法按原键拼出的首选受保护。
- 用同一批分数比较三个候选集合。`fixed` 只允许原生前八个整串中文候选和首选，`single` 允许生成结果和首选，`joint` 取两者并集。三者共用一次推理，因此耗时只代表整次实验。新增命中与丢失分别统计。目标出现在生成结果且不在前八，只能说明搜索扩展了这个候选池。

2026-12-16 在 `b8f6380` 上做旁路实验，使用上文同一全量词典。表内为目标首选命中数 / 前五命中数，每列 121 组。第三轮合并前与第二轮逐条首选命中、前五命中状态一致。

| 末键后 400 ms | 全拼 | 简拼 | 混拼 | 合计 |
| --- | ---: | ---: | ---: | ---: |
| 旧版开模型 | 116 / 120 | 34 / 66 | 79 / 100 | 229 / 286 |
| 新版开模型 | 116 / 119 | 34 / 58 | 69 / 90 | 219 / 267 |
| 现有候选再评分 fixed | 117 / 119 | 34 / 58 | 70 / 90 | 221 / 267 |
| 搜索加首选 single | 116 / 120 | 39 / 69 | 75 / 97 | 230 / 286 |
| 联合搜索 joint | 116 / 120 | 39 / 69 | 75 / 97 | 230 / 286 |

联合搜索相对本轮原始结果，首选新增 12 条、损失 1 条，前五新增 19 条、损失 0 条。原生池外有 31 条目标被生成，其中 19 条进入前五，10 条成为首选。扩展候选来源贡献了主要收益。把更多已有候选放进生成池，这轮没有额外净收益。

相对旧版，联合搜索首选新增 7 条、损失 6 条，前五新增和损失各 8 条。开发组首选 124 对 123，留出组 38 对 38，正常输入对照组 68 对 68。对照组相对新版原始结果新增 7 条也损失了 1 条全拼首选。样本包含同一意图的三种写法，只有一次顺序回放，尚无稳定领先的证据。

末键后 60 ms 旧版和新版分别命中首选 220 和 219 条，到 400 ms 首选文本发生变化的有 45 和 12 条。联合搜索另改动 24 条首选，与新版原有 12 条变化无重叠。两次采样无法计数中间的所有跳动。287 次尝试中 266 次结果有效，其余回退，耗时 P95 为 91.06 ms，包含排队和评分，不含预建词表和停顿。该数值仅适用于本次 macOS 运行。

旧版独有的 6 条首选均为混拼。4 条搜索结果未采用，且两个观察点首选不同，搜索用时都小于 100 ms。另 2 条已生成目标但没有选到第一。下一步先记录异步纠错和搜索完成时的候选版本，验证同一输入下重新比较最新首选能否减少回退。保持原键和词典保护，另用独立错键语料验证误纠率。当前结果不用于调整默认阈值。
