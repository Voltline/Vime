# 接入、资源和验证

这份指南面向维护 iOS 键盘、Android 输入法或新宿主的开发者。独立包已经可以单独编译。下文将仓库内的接口与客户端拆分分支中的接法分开说明。客户端正式切换时应记录各自采用的引擎提交和资源版本。

## 验证原生宿主

现有客户端使用根目录的 Swift 包。测试新引擎时，从 [Native](../Native/README.md) 单独构建 `VimeNative` 或 `libVimeEngine.so`，使用同一份 `native.vdict`。记录引擎和客户端的提交、词典哈希、布局与学习状态。两端的测试脚本使用指定提交导出的源码，不会改写客户端工作区。

1. 每个输入框先开始独立会话，确认允许学习后再连接个人词库。Swift 使用 `startInput(allowLearning:)`。Android 在 `startInput` 之前发送一次 `privateInput(0)` 表示允许，未授权的输入框保持私密。不要把上一个输入框的确认、候选或选区回调交给新会话。
2. 设置语言与布局，传入[输入偏好](../Native/README.md#输入偏好)。读取 `keyInfo` 更新字母上滑、长按、字根、双拼提示、注音或韩语键位。切换语言、布局或地址栏状态时重新读取。
3. 按返回顺序执行 `edits`，再更新组合文字与光标。选词时校验候选版本。只有确认文档已接受写入后，才用 `learningRevision` 和唯一事件编号调用 `acknowledge`。输入框拒绝写入、切换或失去焦点时丢弃待确认事件。
4. 分别运行 [iOS 测试](../Native/README.md#ios-标记文本测试)和 [Android 测试](../Native/README.md#android-键盘控制器仪器测试)。iOS 模拟器由 `simlease run` 租用，脚本使用租约内的 `SIMLEASE_UDID`。完成后通过 `simlease history --agent vime-native-host --limit 2` 检查归还记录。

UIKit 测试覆盖同进程 `UITextView` 和键盘连接层。Android 测试使用独立包名、真实键盘控制器和 `EditText`。正式切换还要验证跨进程输入框、扩展内存压力、后台恢复、升级与[数据回退](../Native/README.md#整组迁移与回退演练)。

原生宿主已提供 [Android 触点纠偏](../Native/README.md#android-触点纠偏)、[用户词典](../Native/README.md#android-用户词典)、[学习记录](../Native/README.md#android-学习记录)和[设置备份](../Native/README.md#设置备份)。导入旧词典或保存登记词典后会保留已有词条的 UUID，新建词条才按内容生成标识，客户端应重新读取列表。登记词与学习记录分开迁移。Android 日语导入同时接受旧 Shift_JIS 文本和 macOS 导出的 XML、二进制属性列表。导入后核对新增和跳过数量。

数字栏读取日语会话的 `convertsNumbers` 和 `numberForms`。中文逐键输入可进入[金额与混输](../Native/README.md#中文金额与字母数字混输)，在金额输入期间按 `compositionSymbols` 判断小数点能否继续组字。

选词操作从触摸开始就保存当前帧的 `revision`。Swift 调用 `freezeRanking(_:)` 后用同一帧调用 `select(_:in:)`。Android 可以将 [NativeTransactions.kt](../Native/android/NativeTransactions.kt) 与现有的 `NativeEngine.kt` 一起编译，调用 `freeze(revision)` 后使用 `select(index, revision, expanded)`。过期的触摸会返回 `false` 或 `null`。两端都应取消本次操作，避免拿旧下标选择新列表的词。

编辑器完成整批操作后，Swift 调用 `didApply(_:accepted:eventID:)`，Android 调用 `NativeTransactions.didApply(json, accepted) { eventID }`。传入产生编辑的原始帧。写入失败时传 `false`，引擎会废弃该次学习。没有学习记录的帧不会分配事件编号。确认出错时只处理学习状态，文本编辑只执行一次。

两端通过[宿主资源工具](../Native/README.md#两端共用的宿主资源)准备词库及辅助表。候选列表的读取保留版本号，客户端用显示帧的 `revision` 选词。用户更改拆字等影响候选的偏好后，先替换显示帧，再接受新的选词操作。

Swift 在主线程会话上调用 `rerank` 并提供评分闭包。评分闭包使用 `NativeRanking.candidates`，直接调用 JSON 接口时使用 `rankBegin` 返回的 `rankCandidates`。外来语和同形词解释可能占用显示位置，评分下标始终按解码器顺序计算。Android 启用模型构建并安装对应语言的权重与分词器后，JNI 默认自动评分。先展示词典结果，再接收 `onUpdate`。如需自定预算，先关闭对应语言的自动评分，再在主线程发送 `rankAsync`。同一版本重复请求会返回 `VIME_STALE`。触摸候选时调用 `freezeRanking` 或发送 `rankFreeze`，保持当前顺序。切换输入框后旧任务失效。接入步骤见[宿主接口](../Native/README.md#持续输入的宿主接口)。

## 准备开发环境

[包清单](../Package.swift) 声明 Swift tools 6.0、iOS 18 和 macOS 15，`VimeCore` 使用 Swift 5 语言模式。下列命令在 macOS 上使用 Swift 6.4 工具链验证过。首次运行时 SwiftPM 需要下载 [Package.resolved](../Package.resolved) 锁定的外部依赖。

```sh
git clone https://github.com/Voltline/Vime-Engine.git
cd Vime-Engine
swift --version
swift test --disable-automatic-resolution -j 4
```

想单独验证某类功能，可在根目录运行 `swift test --filter CompositionTests` 或 `swift test --filter HostAPITests`。日常开发使用 `dev`，稳定版本使用 `main`。复现实验时记录 `git rev-parse HEAD`，分支名会随开发推进。

### 模块与依赖

| 名称 | 作用 | 在宿主中的位置 |
| --- | --- | --- |
| `VimeCore` | 会话、候选、学习、模型、设置、编辑协议、可复用的按键与符号逻辑 | 键盘与需要访问这些能力的 App 目标 |
| [VimeDictionary](../Sources/VimeDictionary/Dictionary.swift) | 引入 azooKey 默认词典资源 | iOS 由键盘扩展链接一份 |
| [VimeRime](../Dependencies/VimeRime/Package.swift) | 通过 `CRime` 暴露 Rime、OpenCC 等原生能力。子包还提供 `vime-rime-build` | 中文转换和读音查询 |
| [VimeSentencePiece](../Dependencies/VimeSentencePiece/Package.swift) | C++ 分词运行时与 C 接口 | 模型输入的分词与词元编号 |
| [AndroidSupport](../AndroidSupport/Package.swift) | 平台兼容模块和 `VimeMLRuntime` | Android 条件依赖。范围详见[兼容层说明](../AndroidSupport/Sources/AndroidShims/README.md) |

目前采用**本地路径包**。先将引擎检出到指定目录，再交给 Xcode 或 SwiftPM。包内部还引用三个相对路径依赖，接入时要保留完整目录结构。在相邻的 Swift 包中，将下面两行分别放入包和宿主目标的依赖数组。

```swift
// Package.swift 的 dependencies 数组
.package(name: "VimeEngine", path: "../Vime-Engine")

// 宿主 target 的 dependencies 数组
.product(name: "VimeCore", package: "VimeEngine")
```

## 运行第一个会话

下面用韩语演示一次输入和退格。示例只收集预编辑变化，省略了真实输入框和候选界面。把它放到链接 `VimeCore` 的 Swift 目标，在主执行器调用 `replayHangul()`，预期依次得到 `["한글", "한그"]`。

```swift
import VimeCore

@MainActor
func replayHangul() -> [String] {
    let session: any KeyboardInputSession = KoreanInputSession()
    var frames: [String] = []
    let host = KeyboardHostConnection(
        setMarkedText: { text, _ in frames.append(text) },
        unmarkText: {},
        insertText: { _ in },
        deleteBackward: {}
    )

    func apply(_ edits: [KeyboardEdit]) {
        host.apply(edits, preedit: session.markedText)
        if !edits.isEmpty { session.didApplyEdits(edits) }
    }

    apply(session.type("ㅎㅏㄴㄱㅡㄹ"))
    apply(session.backspace())
    return frames
}
```

这两个按键操作均可返回空编辑。`host.apply(_:preedit:)` 仍然会更新标记文本。实际宿主需将四个闭包连接到输入框，按需要提供移动光标、行删除和撤销锚点。示例中的空闭包只适用于这段未上屏的输入。

### 扩展到真实键盘

1. **创建会话**。中文使用 `ChineseInputSession.bundled()`，返回 `nil` 时先检查 `RimeData.bundle`。日语可用 `KeyboardSession(asynchronousCandidates: true, memoryDirectoryURL: directory, permitsLearning: allowed)`。韩语使用 `KoreanInputSession()`。不同会话的公开初始化参数不同。
2. **绑定文档**。在主执行器设置 `leftContextProvider`，需要验证学习反馈时提供 `learningContextProvider`。按用户偏好配置语言、布局、排序与联想，再调用 `prepareForInput()`。输入框拒绝提供上下文时保留未知状态，避免把未知的上下文当作确认上屏的证据。
3. **处理两条输出路径**。按键方法返回的编辑立即按序执行。`onCommittedEdits` 接收后到的批次，核对会话身份和 `hostEpoch` 后走同一个执行函数。应用非空编辑后调用 `didApplyEdits(_:)`。应用前缀提交时，将剩余 `markedText` 和编辑一起交给 [KeyboardHostConnection](../Sources/VimeCore/Host/KeyboardHostConnection.swift)，避免一次延迟到达的取消标记操作把新后缀提交两遍。
4. **刷新候选**。每次操作后读取预编辑和候选。`onCandidatesChange` 也会通知异步更新。`publishesCandidatesSynchronously` 为真时，同一轮按键内可能已经回调，可合并界面刷新。点选时只把按钮所持有的 `selectionToken` 交给 `chooseCandidate(_:)`。列表过期或令牌缺失时等待新结果。
5. **更换上下文**。切换会话时解除旧回调。新输入框开始时使用 `reset(preservingContext: false)` 隔离上下文。外部光标或文档变更可通过 `didApplyEdits([])` 通知会话。离开某语言时调用 `releaseLanguageModels()`，资源空闲时用 `releaseInactiveResources()`，内存警告走 `handleMemoryPressure()`。

## 未上屏文字里的光标

本节是 [Native C ABI](../Native/include/vime/vime.h) 的宿主接入约定。八种中文布局支持中间编辑。其他语言的 `vime_set_caret` 返回 `VIME_UNSUPPORTED`，保持原有输入状态。C++ 独立实现偏移映射，行为用 Swift 的 `ChinesePreeditCaretTests` 对照。

`vime_set_caret(session, offset)` 接收相对当前 `vime_preedit(session)` 起点的 UTF-16 偏移。越界或点进已选前缀会夹到最近的合法位置。调用成功后重新读取 `vime_preedit` 和 `vime_caret`，一起刷新文本、光标和候选版本。默认光标位于显示文本末尾，偏移等于其 UTF-16 长度。光标位置只通过 `vime_caret` 读取，移动光标不会更改 `vime_preedit` 的内容。双拼、九宫格默认保留按键串，显示读音需要在空会话单独设置 `VIME_DISPLAY_READING`。全拼和九宫格在字母之间停靠。双拼、注音、粤拼、仓颉、速成和五笔吸附到最近的音节或编码边界，等距时取靠前的位置。双拼 `ni hao` 中的偏移 5 会吸附到 6。

需要与 Swift 一样在末尾分段选词时，创建空会话后用 `vime_set_options` 启用 `VIME_HOLD_PREFIX`，需要读音显示时按位或上 `VIME_DISPLAY_READING`。未开启前缀保留时，末尾选词沿用立即提交的行为。`vime_chinese_keys` 可读取包含已选前缀的原始按键串。

光标在中间时仅用左侧按键查词，暂停整串纠错、联想与附加组句。宿主也应丢弃旧版本的异步结果。每次选词后光标回到末尾，即使候选只覆盖了左侧的一部分。`vime_set_range` 用可编辑部分的按键数限制范围，和光标同时生效时取较短区间。中间选词返回空的 `commit`，已选汉字仍在预编辑里，只更新组合文本。后缀选完时才一次插入完整结果。删除最后一个可编辑键后若还保留已选前缀，可选择该前缀确认上屏。宿主要避免把这段文字重复插入。

### Android

1. 在 `onUpdateSelection` 中先匹配并忽略本次输入法自己下发的回调。只处理当前编辑器仍有效、`candidatesStart >= 0`、`candidatesStart <= newSelStart <= candidatesEnd` 且 `newSelStart == newSelEnd` 的情况。选中了文字或光标离开组合区时，交给宿主现有的选区处理流程。
2. 把 `newSelStart - candidatesStart` 传给 `vime_set_caret`。组合区起点和显示偏移都以 UTF-16 计。光标变化可能改变候选范围，应重新读取候选，不沿用上次的令牌。
3. 下发时在同一批编辑里先 `setComposingText(preedit, 1)`，再 `setSelection(start + caret, start + caret)`。`start` 是更新后组合区的绝对起点，`caret` 取自 `vime_caret()`。组合区清空时结束组合。
4. 发起写入前记录编辑器代次、预期组合区与选区。系统可能分别回报组合文本写入后的末尾位置和最终位置，也可能只回报最终位置。只忽略本次写入匹配的回调，确认最终位置、切换编辑器或收到其他选区时清理记录，避免把用户下一次点击当作回写。

### iOS

实际测试中，键盘扩展拿不到用户点击未上屏文字后的光标偏移，`documentContext` 也可能为空。由拖动空格的手势产生移动量，以 `vime_caret()` 为起点计算目标偏移，向左移动先夹到零，再调用 `vime_set_caret`。用实际返回的位置设置 `setMarkedText(preedit, selectedRange: NSRange(location: Int(vime_caret(session)), length: 0))`。组合期间只移动标记内的光标，结束后恢复普通文档光标操作。

## 资源放置

启动顺序会影响资源定位。[KeyboardResourceBundle](../Sources/VimeCore/Input/KeyboardResourceBundle.swift) 将 `keyboardResources` 缓存在静态属性中。Android 应先配置路径，再访问词库或创建会话。iOS 主包含 `KoreanLexicon.bin` 时直接使用主包，否则尝试寻找内嵌的 `VimeKeyboard.appex`，最后回到主包。

| 能力 | 关键资源或配置 | 缺失时先查 |
| --- | --- | --- |
| 中文方案、读音与简繁转换 | `RimeData.bundle`，含配套的已编译方案、词典和转换数据 | `RimeEngine.bundledData` 是否能定位目录。若全拼可用而某个布局异常，检查该布局的方案有没有随包发布 |
| 日语转换 | `AzooKeyKanaKanjiConverter_KanaKanjiConverterModuleWithDefaultDictionary.bundle` 中的 `Dictionary` 与 `EmojiDictionary` | [AzooKeyResources](../Sources/VimeCore/Candidates/Dictionary/AzooKeyResources.swift) 查找的包名、大小写和实际嵌入目标 |
| 韩语、滑行与英文补全 | `KoreanLexicon.bin`、`EnglishGlideLexicon.txt` | 资源目录、词库映射和异步预热是否完成 |
| 智能排序 | 中文 `VimeChineseTokenizerV1.model`、日语 `VimeJapaneseTokenizerV6.model` 及对应的模型和索引 | 模型与分词器的配套版本、内存压力状态和首轮预算 |
| 个性化与过滤 | 可写的用户目录、`LearningExclusions.bin`、各语言的预测屏蔽表 | 输入框是否允许学习、当前区域策略、用户目录与共享容器是否可写 |

### iOS

在 Xcode 添加本地包。App 和键盘扩展分别链接 `VimeCore`，扩展另链接 `VimeDictionary`。预编译词库和模型由扩展携带。小型资源通过 `Bundle.sharedResources` 从各目标主包读取。App Group 的权限、数据目录和系统文本代理由宿主配置。

中文 App 与扩展各自使用自己的 Rime 用户目录。App 发起的用户词典变更通过待处理文件交给键盘合并。排查导词后未出现候选时，分别检查导入记录、合并时点、当前方案和个人排序数据。

### Android

[EngineHost](../Sources/VimeCore/Android/EngineHost.swift) 在 `os(Android)` 下编译。客户端负责 C 入口、JNI、动态库打包、资源解包和主线程调度。拆分分支里的 Android 宿主通过 `VIME_ENGINE_PATH` 读取本地引擎包。以下命令从两个仓库的共同父目录执行，适用于含 `scripts/verify_engine.py` 的接入分支。

```sh
export VIME_ENGINE_PATH="$PWD/Vime-Engine"
cd Vime-Android
python3 scripts/verify_engine.py
python3 -B -m unittest discover -s scripts
```

指纹覆盖引擎构建文件。接入分支已排除根目录 `.github`、文档、测试、构建缓存和 SwiftPM 锁文件等。复现两端差异还需对比各宿主的依赖解析结果与资源清单。更新锁定值前先审阅实际差异。

**调用顺序**

1. 解包资源后调用 `EngineHost.configure(data:resources:cache:)`。三个参数分别指向持久数据、资源包和缓存目录。Android 模型在各自的 `.mlmodelc` 目录下读取 `model.vimeml`。
2. 在主执行器创建 `EngineHost`，绑定 `onUpdate`。按输入框设置 `setPrivateInput(_:)`，再设置语言与布局。`startInput()` 清空上一输入框的左侧上下文，重置会话并预热。随后根据当前光标更新 `setLeftContext(_:)`。
3. `setMode(language:layout:)` 的语言编码为中文 0、日语 1、韩语 2。中文布局 0 至 7 依次为全拼、九宫格、双拼、注音、仓颉、速成、五笔、粤拼。日语和韩语传入布局 0。
4. 同步返回值和 `onUpdate` 都可能携带编辑。按到达顺序将编辑交给输入框，并刷新预编辑。只合并纯展示更新。外部光标变化用 `hostChanged()` 通知。

**常用 JSON 字段**

| 字段 | 解释 |
| --- | --- |
| `edits` | 有序数组。`{"insert":"你"}` 插入文本，`{"delete":1}` 删除，`{"return":true}` 执行回车，`{"move":-1}` 水平移动。成对插入拆成插入与回移。当前编码器省略垂直移动分量和整行删除、撤销指令 |
| `composing`、`preedit` | 是否正在组词，以及要显示的标记文本。即使编辑数组为空也要更新 |
| `candidates` | 横栏经过过滤后最多取 60 项。每项包含 `text`，可附带 `note`、`ruby`、`correction`、`suggestion`、`late` |
| `stale` | 为真时列表仍属于前一轮输入，暂停点击直到收到最新结果 |
| `syllables`、`syllable`、`correctedSyllables` | 中文音节列表、当前项和纠错项。用 `chooseSyllable(_:)` 选择，刷新时同步更新选中背景与文字 |
| `language`、`mode`、`traditional`、`space`、`enter` | 当前会话和按键展示状态，部分字段仅在特定模式存在 |

横栏使用 `select(_:)`。展开后调用 [setExpanded(true) 与 expandedCandidates(limit:)](../Sources/VimeCore/Android/EngineHost+Keyboard.swift)，再用 `selectExpanded(_:)` 选择。两处分别缓存令牌。展开查询每次从位置 0 取指定上限，客户端增加上限时应替换已显示的结果。异步刷新发生后不要把旧格子的下标套到新列表上。

## 验证与定位

| 层级 | 运行方式 | 可验证内容 |
| --- | --- | --- |
| 独立包 | 根目录 `swift test` | [组字与词表](../Tests/VimeCoreTests/CompositionTests.swift)、[公开接口](../Tests/VimeCoreTests/HostAPITests.swift)。覆盖注音映射、韩语退格、英文预热、自定义键盘文件、符号和计算 |
| 原生中文 | 下方的 `VimeRime` 子包测试 | 真实词库、方案、容错和原生接口。导出与计时测试分别通过 `VIME_DUMP` 与 `VIME_TIME` 启用 |
| 宿主 | 客户端的模拟器和设备测试 | 标记文本、选区、资源交付、按键到显示的耗时、后台切换、内存与学习持久化 |

从引擎仓库根目录执行以下命令。示例假定相邻的 iOS 检出已包含预编译词库。

```sh
export VIME_RIME_DATA="$PWD/../Vime/Shared/Resources/RimeData.bundle"
test -d "$VIME_RIME_DATA" && swift test --package-path Dependencies/VimeRime
```

[Swift tests](../.github/workflows/tests.yml) 在推送到 `dev`、面向 `dev` 或 `main` 的拉取请求和手动触发时运行独立包测试。原生子包与客户端测试需要另行运行。需要更新原生依赖时，先看 [Rime 来源与补丁](../Dependencies/VimeRime/UPSTREAM.md)和 [SentencePiece 来源](../Dependencies/VimeSentencePiece/UPSTREAM.md)。目前 `Scripts/vendor_rime.py` 等资源工具位于 iOS 仓库。

### 同一串按键在两端结果不同

先找**第一个发生差异的按键**，保留这一轮和上一轮的状态。用构造的样例文本复现，可以避免收集真实输入框内容。

1. 固定引擎提交、依赖锁、方案和词库版本。记录布局、简繁、模糊音、左右文、模型开关、学习状态、时区与区域。先用空学习目录，再用相同的人工学习样例复测。
2. 对比每次按键后的 `raw`、`composition`、`markedText` 和已提交编辑。若此处已经不同，先查按键映射、组合边界和宿主回写。
3. 关闭模型并对比词典原始候选、消费范围和过滤后的集合。缺词优先查词库和方案。同字不同范围要分开记录。
4. 打开模型，分别采集首屏和稳定列表。记录首选、前五集合、前五顺序、模型是否实际参与、候选被取消的时间点。区分冷启动、预热后和内存压力恢复三种状态。
5. 选中相同来源和消费范围的候选，比较编辑序列、后缀、下一轮联想及重启后的偏好。若只有显示不同，检查宿主分页、过滤与异步覆盖顺序。

[KeyboardPerformance](../Sources/VimeCore/Diagnostics/KeyboardPerformance.swift) 定义了候选排队、计算、发布和界面可交互等阶段。统计时分开报告取消请求与成功发布的请求。[ChineseEvaluation](../Sources/VimeCore/Diagnostics/ChineseEvaluation.swift) 仅在 iOS 且启用 `VIME_EVAL` 的构建中提供，测评传输和界面由客户端负责。
