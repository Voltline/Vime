# 输入引擎独立试验

2026-12-12 在独立工作树中从 Vime `c288d77` 和 Vime-Android `789de36` 提取，现为 [Vime-Engine](https://github.com/Voltline/Vime-Engine) 仓库。iOS 工程保留同一源码树的[本地 Swift 包](../../Packages/VimeEngine/README.md)，可以单独检出本分支构建。2026-12-16 内嵌快照已更新至 `Vime-Engine` `feat/native-engine` 的 `306beab`（含 Stage 0–6 对齐修复、完整中文词汇来源、旧学习记录自动迁移、中文长句候选分层、跨层屏蔽词/隐私/异步接缝修复、日语正字法/片假名外来语 V6 重排/拼音查字固有名词降权/混输英文 preedit 与跨语言细节对齐）。正式仓库和发布版本尚未切换；日常同步与多分支纪律见[多仓库与分支规范](../Process/MultiRepoWorkflow.md)。

## 代码边界

| 位置 | 职责 |
| --- | --- |
| `Packages/VimeEngine/Sources/VimeCore` | 输入会话、拼音与日文转换、韩文组字、候选、学习、模型、设置格式、宿主编辑协议、可移植的布局与符号逻辑 |
| `VimeCore/Android` 与 `AndroidSupport` | JSON 会话、文件路径、Foundation 适配及 INT8 推理，平台条件由包管理 |
| `Packages/VimeEngine/Dependencies` | Rime 与 SentencePiece，包含从安卓移来的读音查询、Boost Linux 头和按平台选择的 LevelDB 配置 |
| `Shared`、`Keyboard`、`Vime` | UIKit、SwiftUI、剪贴板、字体、皮肤、系统交互、App 与扩展入口 |
| `Vime-Android/engine` | C 入口、JNI、动态库产品和引擎指纹。Kotlin 仍加载 `libVimeEngine.so` |

App 与键盘扩展均链接 `VimeCore`，其中包含 C++ 原生引擎（`Native/` 的 `VimeNative`）。只有扩展链接 `VimeDictionary`，带入 azooKey 默认词典。azooKey 的版本由包清单指定。会话之间仍有相互依赖，暂时共用一个 Swift 模块。宿主使用显式导入和 public 接口，只有测试目标能访问内部实现。

原来的安卓补丁已纳入源码。禁止学习的输入框在中日韩会话和异步工作队列中传递该策略，日语时间转换只在 Android 使用宿主时区。韩英词表异步加载完成后检查当前组合状态。迁移没有改动键位存档格式。

## 资源与工具

- 模型、词表、键音和本地化目录仍由宿主提供。iOS 保留 `Shared/Resources` 与 App Group 布局，大词库由 App 从内嵌扩展查找。Android 可独立指定 `VIME_RESOURCES` 和 `VIME_ENGINE_PATH`。安卓的 INT8 模型缓存或转换源仍需另备。
- 重新生成 Rime 依赖请使用 `Scripts/vendor_rime.py`。同步更新了词库、拼音生成和测试选择脚本。独立包内的 Rime 测试用 `VIME_RIME_DATA` 指向预编译的 RimeData.bundle。
- 中文测评由 App 处理设备连接、传输和状态显示，`ChineseEvaluation` 仅随 `VIME_EVAL` 构建。发布包沿用原有归档保护。
- 引擎可在没有 App 源码的目录执行 `swift test`。在 iOS 根目录执行 `Scripts/test.sh --module zh,ja,ko` 检查宿主集成。完整测试和模拟器租用遵循[测试流程](../Process/Testing.md)。安卓使用 `scripts/verify_engine.py` 核对源码，再做交叉编译、设备回归和候选顺序比对。

## 原生引擎接入

键盘可以改用原生引擎：每种语言一个 `NativeInputSession`，共用进程内的 `NativeEngine.bundled()`。

- 开关为 `vime.nativeEngine`，默认开启，只对本机生效，不进备份。用户可在设置的「引擎与日志」中关闭，改用原引擎；键盘不会自行降级。只有词库缺失或校验失败时才用原引擎，并在诊断日志中记为 `engine_fallback`。切换后键盘就地换用另一引擎，正在输入的内容先提交。
- 诊断日志（`KeyboardDiagnosticLog`，`vime.diagnosticLog`，默认开启）按进程写入 App Group 的 `Vime/Diagnostics`。内容包括设备与设置、内存和 CPU 采样、按键与候选耗时、原生命令的耗时和错误、候选位置、生命周期与内存事件、键盘显示中被系统结束的进程，以及 MetricKit 报告。不记录输入的文字，总量上限 64 MiB。用户在同一页面导出 zip 并手动分享。
- 词库 `native.vdict` 由 `Scripts/build_native_dictionary.sh` 生成，包含中日韩英全部布局及对齐老引擎的中文词汇来源（腾讯 AI Lab 前 40 万 2–6 字词、现代汉语常用词表、`cc_cedict`、`Unihan`、万象补充字/地名/名人/艺人、搭配与 Bangumi 词表、以及本仓库补充词表），采用 VDIC v4 零拷贝格式，约 133.7 MiB，只随键盘扩展打包（`mmap` 映射，真机脏内存约 41–55 MiB）。宿主读取的辅助表（外来语、联想屏蔽、学习排除、韩语词表等）沿用 `Shared/Resources` 中的文件，拆字表 `vime_radical.dict.yaml` 放在词库旁。两份生成文件暂不入库：缺少词库时设置不显示开关，键盘继续使用原引擎。
- 个人词库在扩展的 App Group 中（`Vime/Native/personal.vusr`），App 使用自己的副本，与 Rime 学习词库的划分相同。首次切到新引擎时，`LegacyLearningMigrator` 会在后台一次性自动将旧版中文（Rime）、日文（`CandidatePreferenceMemory`）与韩文（`KoreanPersonalLearningStore`）学习记录转为幂等的 `VIME-EVENTS` 流，经 `LearningExclusions.bin` 过滤后通过 `importEvents` 导入，并在 App Group `UserDefaults` 记录导入版本避免重复导入（若用户在设置中清空过学习数据或关闭学习则跳过；日志仅记录导入/跳过条数，不记录任何词文本）。
- 宿主代码不再按会话类型判断语言。`KeyboardView+Engines.swift` 提供主语言、天地人键盘和韩语纠错所需的组字状态。
- 中文长句候选分层与展示裁剪：原生引擎在整句位置保留完整 `beam = 8` 路径供 CoreML 语言模型重排；对 ≥6 字且 ≥3 词的中文长句在整句之后按首选词边界最多输出 1 条自然半句，其余更短前缀仅保留真实单词词条（`words == 1`），不再逐字堆叠多词拼接候选，同时过滤中间前缀残留的拼写纠错和半截 `zh/ch/sh` 简拼。iOS 客户端展示层（`KeyboardView.trimmedStripPresentations`）进一步对存在更短前缀词的中文 ≥4 字整句候选进行裁剪，横向候选条与纵向展开面板均最多保留 2 条整句，始终保留纠错标注候选和原始 `selectionToken` 映射。

## 依赖版本

azooKey 固定在 `d59a28e4`。本轮沿用两个宿主原有的 SwiftPM 解析结果。六个远程依赖中有五个提交完全相同，传递依赖 swift-collections 在 Xcode 工程为 1.7.1，在独立包和 Android 为 1.7.7。两端的源码指纹相同并不保证传递依赖版本相同。若统一该依赖，请在两个平台上重新验证。

## 评估与正式切换

1. 试验期间以一个引擎提交为准。使用 `git rev-parse HEAD:Packages/VimeEngine` 和独立仓库中的 `git rev-parse HEAD^{tree}` 比较文件树。安卓只在评审通过后更新 `engine/VimeEngine.sha256`。指纹不涵盖宿主资源或 SwiftPM 的远程依赖，需同时核对各自的 Package.resolved 和资源校验结果。
2. 正式迁移前合入两端并行修复，复核对外接口、资源兼容性、中文和日语候选及真机扩展内存。独立仓库目前为源码快照，需在正式拆库时保留原提交历史和第三方许可。
3. 发布引擎版本后可切换到固定提交的子模块或源码归档。当前包含本地路径依赖，直接改成远程 SwiftPM 地址之前还需整理嵌套依赖及构建标志。届时再移除 iOS 内嵌快照，并约定词典、模型、翻译和引擎的配套版本。
