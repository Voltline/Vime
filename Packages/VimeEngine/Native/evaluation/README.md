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
