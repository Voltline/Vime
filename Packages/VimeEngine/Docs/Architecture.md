# Vime-Engine 的输入流程

本文以 [418e1e6](https://github.com/Voltline/Vime-Engine/tree/418e1e6) 的代码为准。要接入客户端，先看[宿主接入与验证](Integration.md)。要了解移除 Rime 和 azooKey 的工作，另见[自研引擎计划](Rewrite.md)。

## 从一次选词看各层职责

全拼输入 `nihao`，用户点选只覆盖 `ni` 的“你”。这次操作同时改变了三处状态。

1. 宿主收到插入“你”的编辑指令，把它写入文档。
2. 会话保留未消费的 `hao`，宿主将其显示为新的预编辑文本。这个例子中的“你”占一个汉字，消费的输入却是两个字母。
3. 候选区开始展示后缀对应的词。即使新列表第一项和旧列表第一项位置相同，旧按钮也不能代替新按钮选词。

上述行为取决于词库提供相应的前缀候选。排查分段上屏问题时，分别观察提交的文本、输入消费范围和剩余预编辑，可以判断错误发生在哪一步。

```mermaid
flowchart TD
    A["键盘宿主 · 按键、光标、输入框策略"] --> B["KeyboardInputSession · 主执行器"]
    B --> C["ChineseInputSession"]
    B --> D["KeyboardSession"]
    B --> E["KoreanInputSession"]
    C --> F["Rime · 方案、查词、组句"]
    D --> G["azooKey · 假名汉字转换"]
    E --> H["组字器、韩语词库"]
    F --> I["各会话组合候选、生成展示快照"]
    G --> I
    H --> I
    I --> J["候选栏与展开面板"]
    J -->|"凭选择令牌选词"| B
    B -->|"有序编辑和当前预编辑"| K["宿主文档"]
```

中文、日语还可调用模型。英文直输、英文补全与滑行输入由会话模式、共享组件和宿主配合完成。它们没有单独的 `EnglishInputSession`。

## 会话交付给宿主的内容

[KeyboardInputSession.swift](../Sources/VimeCore/Input/KeyboardInputSession.swift) 是三种会话共用的主执行器协议。这里的“宿主”指接收按键并实际操作输入框的客户端。

| 问题 | 读取或调用 | 语义 |
| --- | --- | --- |
| 键盘应该显示什么 | `inputTraits` | 当前语言、切换能力、标点、空格和确认键标题。部分语言方法有默认实现 |
| 用户正在输入什么 | `raw`、`composition`、`markedText` | 分别表示会话记录的原始输入、组合结果和发往输入框的预编辑。实时转换时三者可能不同 |
| 当前能点什么 | `stripPresentations`、`candidatesAreCurrent` | 横栏可以展示组合候选、确认后联想或其他会话项。新结果未到时旧列表可能还在显示 |
| 展开后怎样取词 | `setExpandedCandidates(_:)`、`candidateCount`、`candidatePage(offset:limit:)` | 切换候选规模，按当前列表取页。确认前缀后应从新列表开头取页 |
| 怎样改变输入 | `type`、`backspace`、`space`、`enter`、`confirmAll`、`insertLiteral` | 由当前会话解释按键。空格、回车和确认有各自的语言语义 |
| 哪些内容已经上屏 | 返回的 `[KeyboardEdit]`、`onCommittedEdits` | 每次提交只经其中一条路径送达。按顺序执行所有编辑，包括同一批中的多个插入 |
| 哪些内容还会变 | `onCandidatesChange`、`markedText` | 通知到达后重读当前状态。一次按键即使返回空编辑，也可能改变预编辑和候选 |

### 三种容易混淆的标识

- **宿主代次**。异步的 `KeyboardCommitBatch.hostEpoch` 对应发起时的宿主上下文。切换输入框后，核对活动会话和代次再写入，避免把上一栏的文字写进下一栏。
- **候选选择令牌**。[CandidatePresentation](../Sources/VimeCore/Candidates/CandidatePresentation.swift) 把文字、注释、读音和 `selectionToken` 一起交给界面。令牌内部记录会话、列表代次、位置和类别。界面直接交回令牌，由会话定位原始候选。相同文字可能来自不同读音，消费的按键数也可能不同。
- **计算版本**。例如日语查询的 `revision`、中文收件箱的 `era` 和 `sequence`。它们管理后台结果的适用范围。取消过期查询只影响可替换的展示结果，已经产生的有序提交仍需逐条处理。

[KeyboardPreedit](../Sources/VimeCore/Host/KeyboardPreedit.swift) 使用 UTF-16 表达宿主选区。原生 UTF-8 偏移先校验字符边界再转换。候选的 `consumedInputCount` 指向输入消费量，不能据此构造宿主光标偏移。例如一个 emoji 可能对应多个 UTF-16 码元。

## 中文

### 从布局到查词

[ChineseInputSession](../Sources/VimeCore/Chinese/ChineseInputSession.swift) 管理当前输入、候选来源和上屏。输入布局决定按键如何进入 [RimeEngine](../Sources/VimeCore/Chinese/RimeEngine.swift)。

| 输入方式 | 解释按键的位置 | 维护重点 |
| --- | --- | --- |
| 全拼 | [PinyinLeadingSyllable](../Sources/VimeCore/Chinese/PinyinLeadingSyllable.swift)、[FuzzyPinyin](../Sources/VimeCore/Chinese/FuzzyPinyin.swift) | 音节边界、分隔符、模糊音方案与拼写纠错 |
| 九宫格 | [NineKeyPinyin](../Sources/VimeCore/Chinese/NineKeyPinyin.swift) | 数字可以对应多条读音路径。用户选定的字母段与剩余数字串一起保留 |
| 双拼、注音、粤拼 | [ChineseKeyedLayout](../Sources/VimeCore/Chinese/ChineseKeyedLayout.swift) 及各方案实现 | 物理键、方案编码和用户看见的读音各有表示 |
| 仓颉、速成、五笔 | 同一布局协议下的形码实现 | 键位到字根的映射、方案选择，以及按文字查找续词 |

全拼和九宫格展开候选时，`leadingSyllables` 将匹配项排在纠错项前，`correctedLeadingSyllables` 标明纠错项，`currentLeadingSyllable` 描述当前采用的读音。选择时调用 `chooseLeadingSyllable(_:)`。选择可能固定读音、改写当前拼写，或先提交已确定的前段。宿主需同时处理返回的编辑和刷新后的候选。可从 [ChineseInputSession 的实现](../Sources/VimeCore/Chinese/ChineseInputSession.swift) 搜索 `leadingColumn` 开始追踪。

### 命令顺序与候选排序

Rime 在进程内初始化，输入命令在串行队列执行。中文会话将输入回显和引擎结果分开处理，让按键可以先出现在预编辑里。

1. `enqueue` 给命令分配顺序号，结果写入收件箱。`run` 可以同步等待命令，`settle` 用于需要等前序命令完成的操作。
2. `receive` 按序消费当前代次的结果，收集每条 `commit`，最后将最新状态交给 `publish`。后台回调由 `deliver` 送出尚未同步取走的编辑。
3. `publish` 处理用户选定的音节与 Rime 原始顺序的对应关系。显示文字、简化前的词形、整串覆盖、用户词、组句标记等信息会影响后续排序和选词。
4. [ChineseCandidateRanking](../Sources/VimeCore/Chinese/ChineseCandidateRanking.swift) 对符合条件的完整候选做上下文重排。普通词的重排范围最多为前 8 项，用户学习词和部分转换受保护。组句采用单独的预算。另有[拼写纠错](../Sources/VimeCore/Chinese/PinyinSpellingCorrection.swift)、[整句纠错](../Sources/VimeCore/Chinese/ChineseSentenceCorrection.swift)和[受约束生成](../Sources/VimeCore/Chinese/ChineseConstrainedGeneration.swift)路径。
5. 模型结果有时限。中文首轮默认等待窗口为 60 ms。当前输入仍有效时可以进行一次迟到重排，`lateWindow` 为 300 ms。排查首选变化时，要区分首屏顺序和稍后顺序。选词再根据会话保留的位置映射执行。

提交后，`commitWord` 与 `commitCode` 可用于请求后续词。形码路径可按文字查找。续词和组合候选使用不同类别的选择令牌。简繁显示由方案和 OpenCC 参与处理，反查还涉及[中文再转换](../Sources/VimeCore/Chinese/ChineseReconversion.swift)与[拼音词表](../Sources/VimeCore/Chinese/ChinesePinyinLexicon.swift)。

## 日语

[KeyboardSession](../Sources/VimeCore/Input/KeyboardSession.swift) 保存原始按键、组合状态、转换范围和可撤回的提交。假名输入和罗马字输入最终交给候选转换流程。`adjustConversionRange(by:)` 影响本次转换的范围，确认前段后继续处理剩余读音。

- [JapaneseCandidateEngine](../Sources/VimeCore/Candidates/Engine/JapaneseCandidateEngine.swift) 调用 azooKey，处理转换会话和缓存。[来源处理](../Sources/VimeCore/Candidates/Engine/JapaneseCandidateEngine+Sources.swift)区分整段、预测与分句，再结合用户词、纠错和[补充候选](../Sources/VimeCore/Candidates/Engine/JapaneseCandidateEngine+Supplementary.swift)。[快照](../Sources/VimeCore/Candidates/CandidateSnapshot.swift)保留提交和学习所需的信息。
- 在异步模式中，[JapaneseCandidateWorker](../Sources/VimeCore/Candidates/Engine/JapaneseCandidateWorker.swift) 把转换器放在 `candidateQueue`，把分词器和共享模型放在 `modelQueue`。跨队列传递请求快照。`KeyboardSession()` 默认同步，宿主需要异步处理时显式设置 `asynchronousCandidates: true`。
- `CandidateRankingMode.engine` 包含词典与偏好排序。`.languageModel` 允许模型参与首轮重排。[CandidateCompetitionPolicy](../Sources/VimeCore/Candidates/Ranking/CandidateCompetitionPolicy.swift) 挑选可比较的完整读音，保护上下文匹配的个人首选。当前首轮最多考察 8 项，模型初始窗口为 60 ms。冷启动或超时时可以先交付词典结果。当前版本首屏发布后，模型不会为了迟到的分数再次改动该轮顺序。
- 确认后由[后续建议](../Sources/VimeCore/Candidates/Ranking/PostCompositionSuggestions.swift)等逻辑产生联想。开始新输入时，上一轮联想失效。遇到联想误插入，可核对 `suggestionGeneration`、`isComposing` 和当前输入模式。

## 韩语和英文

[KoreanInputSession](../Sources/VimeCore/Korean/KoreanInputSession.swift) 在主执行器同步发布候选。两套式直接向 [HangulComposer](../Sources/VimeCore/Korean/HangulComposer.swift) 输入字母。天地人先由 [CheonjiinComposer](../Sources/VimeCore/Korean/CheonjiinComposer.swift) 解释笔画和连按，再参与组字。退格按输入步骤撤销，例如 `ㅎㅏㄴㄱㅡㄹ` 得到 `한글`，退格一次变成 `한그`。

活动词保持预编辑，以便[韩语词库](../Sources/VimeCore/Korean/KoreanLexicon.swift)提供补全、词干和助词组合，并由[纠错器](../Sources/VimeCore/Korean/KoreanErrorCorrector.swift)处理字母级错误。空格、标点、回车或选词决定提交边界。切换语言时可以释放映射的词库。

英文需要按入口定位。直输和语言切换看各会话的 `activateEnglish` 与 `toggleEnglish`。缩写看 [EnglishContractions](../Sources/VimeCore/Input/EnglishContractions.swift)，滑行看 [GlideTypingClassifier](../Sources/VimeCore/Input/Glide/GlideTypingClassifier.swift)，韩语键位对应的英文词看 [KoreanEnglishWords](../Sources/VimeCore/Korean/KoreanEnglishWords.swift)。词表预热完成后再检查补全结果，单次冷启动空列表不足以判断词表缺词。

## 学习与数据

用户主动登记的词、输入后积累的学习记录、当前会话缓存有不同的生命周期。问题复现时分别记录这三项。

| 路径 | 写入与撤销 | 主要入口 |
| --- | --- | --- |
| 中文 | Rime 用户词典负责记词，个人排序记录上下文偏好。跳过首选、上屏后立即删词可以产生负反馈。iOS 键盘合并待导入或删除的词，App 与扩展分开使用数据库 | [ChineseLearnedWords](../Sources/VimeCore/Chinese/ChineseLearnedWords.swift)、[ChinesePersonalRankingCache](../Sources/VimeCore/Chinese/ChinesePersonalRankingCache.swift) |
| 日语 | azooKey 学习和 Vime 偏好分别维护。显式选词、确认转换、选择联想的反馈权重不同。文档标识、选区和光标两侧内容用于验证反馈 | [CandidateLearningFeedback](../Sources/VimeCore/Candidates/Learning/CandidateLearningFeedback.swift)、[CandidatePreferenceMemory](../Sources/VimeCore/Candidates/Learning/CandidatePreferenceMemory.swift) |
| 韩语 | 保存词频和相邻词，词被立即删掉时撤销本次学习 | [KoreanPersonalLearningStore](../Sources/VimeCore/Korean/KoreanPersonalLearningStore.swift) |

[学习排除策略](../Sources/VimeCore/Candidates/Learning/LearningExclusionPolicy.swift)和[预测屏蔽表](../Sources/VimeCore/Candidates/Learning/PredictionBlocklist.swift)分别参与学习与推荐控制。宿主还要依据输入框策略决定会话能否学习。Android 在隐私模式变化时重建会话，使队列中的旧请求沿用发起时的权限。

## 修改时从哪里开始

| 想改变的行为 | 先看 | 验证重点 |
| --- | --- | --- |
| 用户点选的词和上屏不同 | [会话协议](../Sources/VimeCore/Input/KeyboardInputSession.swift)、具体会话的 `chooseCandidate` | 列表刷新、过期令牌、同字不同读音、前缀消费 |
| 分段后多字或少字 | [KeyboardHostConnection](../Sources/VimeCore/Host/KeyboardHostConnection.swift)、[KeyboardPartialCommitReceipt](../Sources/VimeCore/Host/KeyboardPartialCommitReceipt.swift) | 旧标记替换顺序、剩余预编辑和异步批次 |
| 模型启用后排序不一致 | [模型实现](../Sources/VimeCore/Models)、[候选阶段记录](../Sources/VimeCore/Diagnostics/CandidatePipelineTrace.swift) | 初始词池、模型是否参与、个性化、首屏和迟到结果 |
| 自定义键位导入、按键命中、长按符号 | [键盘文件格式](../Sources/VimeCore/Preferences/KeyboardCustomKeyboard.swift)、[按键命中](../Sources/VimeCore/UI/Keys/KeyHitCorrection.swift)、[符号变体](../Sources/VimeCore/Input/SymbolVariants.swift) | 导入标识、按键输出和布局坐标。实际绘制与手势由客户端处理 |
