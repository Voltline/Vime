# 输入后端接口

键盘 UI 只通过 `KeyboardInputSession` 与输入后端交互。现有三个实现：

| 语言 | 会话 | 引擎与线程 |
| --- | --- | --- |
| 日语（含英文直输） | `KeyboardSession` | AzooKey，候选和学习在串行 worker 上 |
| 中文 | `ChineseInputSession` | librime（`RimeEngine`），所有命令按顺序在一个串行队列上执行 |
| 韩语 | `KoreanInputSession` | 两套式组字（天地人的笔画先由 `CheonjiinComposer` 拼成字母）和内存映射词库，在主线程同步完成 |

`KeyboardView.session(for:)` 按输入语言创建会话，切换语言时更换；中文数据不可用时回退日语会话。`KeyboardView(frame:session:)` 可以注入实现，供测试使用。

| 接口 | 职责 |
| --- | --- |
| `KeyboardInputSession` | 主线程输入命令、preedit、候选及文档 edits |
| `KeyboardInputTraits` | 语言、标签、标点、确认文字和可用模式能力 |
| `CandidatePresentation` | 与具体引擎无关的展示、annotation 与选择 token |
| `KeyboardPreedit` | 文字与 UTF-16 选区 |
| `KeyboardCommitBatch` | 带 host epoch 的异步文档提交 |

只对部分语言有意义的命令（实时转换、模糊音、中文键盘布局、简繁等）在协议扩展里有默认空实现，后端只实现自己支持的部分。原生 payload、分页、消费范围、词典和资源生命周期留在具体后端，UI 不解释底层原生候选索引。

## 中文键盘布局

中文的各种键盘共用 `ChineseInputSession`。双拼、注音、五笔、仓颉、速成和粤拼实现 [ChineseKeyedLayout](../../Packages/VimeEngine/Sources/VimeCore/Chinese/ChineseKeyedLayout.swift)，把按键换成对应 Rime 方案的输入（五笔、仓颉、速成同为形码，共用 `ChineseShapeLayout`）；全拼和九宫格不经过这一层。切换布局即切换 Rime 方案。

## 接入约定

1. 输入、退格、选词、翻页、确认和 reset 必须按命令顺序执行。可以取消过期候选查询，不能取消已经产生提交的输入事务。
2. 候选 token 绑定 session、列表 generation 与类别。快照在后台完成后复制成稳定数据，不向 UI 暴露 C 指针或可失效的原生内存。
3. 原生选区按编码转换为 UTF-16，拒绝无效边界。原生消费计数不能用 surface 长度代替。
4. 每次提交同步返回 edits 或异步发送 batch，二者互斥；具体 worker 保证有序、恰好一次消费。接口本身不实现事务队列。
5. 字段、光标、外部正文和语言切换使旧 host epoch 失效。普通候选 refresh 与提交后的组合清空须区分。
6. 使用 `leftContextProvider` / `learningContextProvider` 读取真实宿主上下文。学习、设置和资源按语言隔离，离开某种语言时在 `releaseLanguageModels()` 中释放它的模型和词库。

纠错展示、排序模式等 metadata 的含义由后端决定；一种语言的词典分数、script 特征和模型不能直接用到另一种语言上。

接口定义：[KeyboardInputSession.swift](../../Packages/VimeEngine/Sources/VimeCore/Input/KeyboardInputSession.swift)、[CandidatePresentation.swift](../../Packages/VimeEngine/Sources/VimeCore/Candidates/CandidatePresentation.swift)、[KeyboardPreedit.swift](../../Packages/VimeEngine/Sources/VimeCore/Host/KeyboardPreedit.swift)。
