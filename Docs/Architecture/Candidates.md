# 候选与联想

日语、中文和韩语各有自己的候选链路，只共用展示结构 `CandidatePresentation` 和选择 token。前面几节描述日语，[中文](#中文) 和 [韩语](#韩语) 在后面。

## 候选池

azooKey 是候选生成器，Vime 负责统一展示排序。原始转换和预测、读音边界备选、脚本变体、特殊转换、用户词典、表记变体与纠错进入同一候选池，规范化后去重。顺序不由固定来源拼接或固定片假名位置决定。

[CandidateSnapshot](../../Packages/VimeEngine/Sources/VimeCore/Candidates/CandidateSnapshot.swift) 保留 surface、ruby / reading、原生 Candidate、来源、消费计数、实际剩余输入、exact / full 标志、预测状态、引擎值、脚本类别、学习资格、纠错 metadata 和 revision。UI 使用独立的 `CandidatePresentation`，排序及确认不降成只有字符串的数组。

## 基础排序

[CandidateReranker](../../Packages/VimeEngine/Sources/VimeCore/Candidates/Ranking/CandidateReranker.swift) 集中管理权重和诊断特征：

| 特征 | 作用 |
| --- | --- |
| 引擎值与来源内顺序 | 保留原始词典证据，处理不同结果类型的分值尺度 |
| 完整读音与完整消费 | 输入完整时优先对应当前读音的合法词条 |
| 预测延伸惩罚 | 区分当前词与额外预测出的后续文字 |
| 脚本一致性与用户模式 | 修正同一假名词内不自然混用；允许正常汉字 / 假名混合 |
| 连续性 | 前一首选仍兼容新输入时给予有界加分，不冻结结果 |
| 用户学习与上下文 | 结合可信重复选择与实际左侧文本 |
| 纠错成本与词典收益 | 修改越多，进入候选池需要越强证据 |
| 分段、表记和来源 | 区分显式范围，加入有上限的语言资源和注册词证据 |

来源内顺序取自 azooKey，但需要校正两处：`mainResults` 中穿插的 autoMix 预测有自己的列表和分值尺度，转换候选的顺序只在非预测条目之间计算；`firstClauseResults` 按单个文节排序，消费整个输入的文节候选不能直接沿用其序号，取「文节序号」与「在主结果非预测条目中的位置」二者中较靠后者。否则单文节读法「リファクタリング市ます」（文节第 1、主结果第 5）会与整句最优「リファクタリングします」同为第 0 位，在模型窗口错过时被冻结为首选。不同段的 lattice value（整句、文节、单词）尺度不同，不直接跨段比较。回归用例为 `KeyboardLexicalEvidenceTests/testSuruVerbOutranksFirstClauseNounReading`。

普通候选栏里的部分文节（只转换输入的前一段、其余留在 preedit）带分段惩罚，但选择记忆按文节自身的读音记录：用户单独确认过「で」后，输入 deha 时「で…」会拿到学习加分并压过「では」。因此排序后若首位是部分文节，而列表中存在消费整个输入、读音完全一致的 lexical 候选，就把后者移到首位；部分文节仍在其后，可以一键选择。显式调整的转换范围不受影响。智能模式下部分文节不参与模型比较、保留原槽位，首位换成完整候选后同样成立。回归用例为 `KeyboardPersonalizationTests/testLearnedStandaloneClauseDoesNotSplitALongerReading`，覆盖情况见 [候选质量基准](../Models/CandidateBenchmark.md) 的 everyday-learned 组。

预测（读音比输入更长的候选，多为学过的词句）也不能太早排到首位，参照 Mozc 对学习记录的处理：由多个词组成的预测，要等输入的读音进入最后一个词才可能排第一（わたしのな → 私の名前，わたしの 时不行）；单个词至少要输入两个假名，并且达到其读音的一半。不满足时，候选栏第一个换成输入本身的转换，预测仍在列表中，可以一键选择。规则在 `CandidatePredictionPolicy`，回归用例为 `KeyboardIntelligentCandidateTests/testLearnedPredictionLeadsOnlyOnceTheInputReachesItsLastWord`。

平假名、片假名变体作为候选来源参与排序；与词典相同表记去重，保留有价值的原生 payload。词典已经提供标准片假名词时，通用脚本候选不会靠固定位置挤占它。

完整候选菜单按需补充半角片假名和全角英数字，通过 azooKey 原生选项的独立会话生成，共享已有词典。半角候选使用当前假名读音，全角英数字使用原始 Roman / 数字输入，避免把已转换的假名当成英文字母。格式候选以 scriptVariant 来源和 widthVariant metadata 进入统一排序、去重和诊断，不作为 lexical 候选或反馈原生词条学习；用户确认前不改变 preedit，显式前段范围只消费该段。普通候选查询不启用这两个格式选项

表记偏好与补充词库来自 [语言资源来源清单](../../Shared/Resources/LanguageResourceSources.json)。偏好是弱证据，不禁止另一表记，也不覆盖明确模式、上下文或长期用户选择。

## 神经重排

智能模式对消费完整输入的候选前 20 个评分，模型见 [端侧语言模型](../Models/OnDeviceModels.md)。分数为 `gen + 1.6 × lm`：前者按「前文 + 读音」评估候选，后者只看候选接在前文后面是否自然；上一键首选已经确定的前缀另有保持加分。用户词典、记住的转换和受个人偏好保护的首选保持首位。上下文匹配的个人首选直接保留，不调用模型。片假名模式和显式调整过转换范围时不使用模型。

首次发布窗口从按键请求开始计时，上限 60 ms，包含排队、词典转换和模型评分。全部评分在窗口内完成才采用，否则显示词典排序，不用晚到的结果覆盖屏幕上的候选。模型冷启动时不等待。

停顿约 0.22 秒后，模型按读音做受约束的整句生成。生成结果最多插入两个，原有候选的相对顺序不变；只有明显领先、且当前首选不受保护时才替换首位。这是首次发布之后唯一会改动首选的模型结果。

同一 revision 内，补充查询按「表记 + 实际消费输入数」更新已有候选的 payload 和标注，保持已有位置，新增候选追加到末尾。只改变分数或顺序时不触发 UI 重建；补充候选保持已有选择 token 和候选栏滚动位置。继续输入、删除、切换转换范围等产生新 revision 后重新排序；已有显式选择仍冻结完整列表。规则用于输入中的转换候选，确认后下一词联想仍使用其独立流程。

## 纠错

纠错在首次发布窗口内（正在等待模型，或读音中夹着多余字母时）或首次发布之后补充查询：一处邻键替换、漏字、多字、转置、近音，以及最多两处音近组合。规则基于键位与音组，使用词典索引和真实转换结果筛选，不维护整词示例替换表，也不以 Levenshtein 距离独立决定结果。

变体上限为 768，另有最多 32 个配对音假设，转换查询最多 24 次。额外错误承担额外成本，短合法输入需要更强收益。classic typo 仅作受限补充，experimental LM typo 与 Zenzai 当前未启用。

60 ms 搜索预算包含准备与查询，是软预算：不可中断的原生调用可能超时，准备阶段也可能耗尽预算而没有执行查询。纠错覆盖与实机耗时仍需按 corpus 验证，不能保证所有误音都产生建议。

纠错候选保留原输入、建议 Roman 输入、建议读音、修改范围与成本。候选 UI 显示建议读音；只有用户选择后才接受修正，不自动改 marked text。

晚到的纠错候选追加到已显示列表之后，不抢占首选位置；可在展开菜单中继续翻页选择。补充纠错不再对整个候选池重复执行神经重排。

## 确认后联想

后台请求 `requestPostCompositionPredictionCandidates` 并发布 azooKey 原生建议，词典模式和模型不可用时行为相同。

模型生成、历史词召回和末轮重排的代码仍在（[PostCompositionSuggestions.swift](../../Packages/VimeEngine/Sources/VimeCore/Candidates/Ranking/PostCompositionSuggestions.swift)），但指向已退役的旧模型类型 `VimeLanguageModel`，目前不会运行。

联想保留追加、替换、原生 base Candidate、prediction 对象及终止标志。原生替换的 `text` 可能只是新增后缀，展示与提交须使用完整替换词；例如替换「東京」为「東京都」时，不能删掉「東京」后只写「都」。

发布和选择均校验候选身份、实际左右正文、字段身份及选区；正文不匹配时不执行删除或插入。终止候选确认后停止继续联想，可信保留后才反馈原生学习。

## 特殊候选

Calendar、TimeExpression、CommaSeparatedNumber、Unicode、EmailAddress provider 提供年号、时间、数字格式、Unicode 和邮箱候选。普通文本框日文模式的数字可进入 composition；专用数字字段与英文模式直接输入。Unicode / 邮箱使用独立 ASCII 查询，不重写字面草稿。[JapaneseNumberForms](../../Packages/VimeEngine/Sources/VimeCore/Candidates/Engine/JapaneseNumberForms.swift) 为纯数字读音生成汉数字、逐位汉数字和大字，为单位读音生成符号；与日期候选一样以低 engine rank 进入候选池，数字页另在快捷候选栏中列出汉数字。

词语相关 emoji 来自依赖的 TextReplacer 数据，与 lexical 分源；其覆盖范围不同于 Vime 的完整 Emoji 面板。动态格式与 emoji 不冒充可学习的普通词条。

入口代码：[引擎](../../Packages/VimeEngine/Sources/VimeCore/Candidates/Engine/JapaneseCandidateEngine.swift)、[worker](../../Packages/VimeEngine/Sources/VimeCore/Candidates/Engine/JapaneseCandidateWorker.swift)、[联想模型](../../Packages/VimeEngine/Sources/VimeCore/Candidates/Ranking/PostCompositionSuggestions.swift)。

## 中文

Rime 生成候选。[ChineseCandidateList](../../Packages/VimeEngine/Sources/VimeCore/Chinese/ChineseCandidateList.swift) 决定各来源的位置：Rime 候选、拼音纠错、模型生成的整句、用户词典、中英混输、日期时间等特殊转换和通讯录姓名。同一组来源总是排出同样的顺序，与结果到达先后无关。

模型只在 Rime 的前 8 个整词候选和整句之间换位置，部分匹配、学过的词和不允许建议的内容保持原位（有过明确否定反馈的学过的词除外）。Rime 的原顺序作为先验，上一键首句已经确定的部分有保持加分，并叠加本机的个人搭配偏好。60 ms 内没有结果就先显示 Rime 顺序，300 ms 内到达的结果可以更新一次。停顿后另有整句纠错和整句生成。下一词联想来自 Rime 词典中以刚确认的词开头的词组，模型就绪时重排并补充。

## 韩语

[KoreanInputSession](../../Packages/VimeEngine/Sources/VimeCore/Korean/KoreanInputSession.swift) 不使用语言模型。组字中的候选依次来自：学过的词、当前词本身、字母级纠错、词库补全、词干加助词；只用过一次的词库外词语排在最后。确认后的下一词联想先取学过的相邻词，再取词库的二元数据。
