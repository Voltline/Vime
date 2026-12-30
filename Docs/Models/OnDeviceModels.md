# 端侧语言模型

## 资源契约

日语和中文各用一个 [VimeML](https://github.com/Voltline/VimeML) 的小型语言模型，随仓库和键盘扩展分发，只在本机运行。韩语和英文不使用语言模型。

| 资源 / 属性 | 日语 | 中文 |
| --- | --- | --- |
| 模型 | `vimeml-ja-v6-20m` | `vimeml-zh-v3-20m` |
| 编译模型 | `TinyJapaneseV6KVBatchV4FP32KVINT8.mlmodelc` | `TinyChineseV3KVBatchV5FP32KVINT8.mlmodelc` |
| 分词器 | `VimeJapaneseTokenizerV6.model` | `VimeChineseTokenizerV1.model` |
| Manifest | `VimeLMManifestJaKVBatchV4-fp32kv.json` | `VimeLMManifestZhV3KVBatchV5-fp32kv.json` |
| 附加索引 | `VimeJapaneseKanaIndexV6.json`（假名读音到 token） | 无 |
| 加载类 | [JapaneseLanguageModelV6](../../Packages/VimeEngine/Sources/VimeCore/Models/JapaneseLanguageModelV6.swift) | [ChineseLanguageModel](../../Packages/VimeEngine/Sources/VimeCore/Chinese/ChineseLanguageModel.swift) |

两个模型的共同约定：

- 词表 12,288，上下文 128 tokens；特殊 token 为 pad 0、unk 1、bos 2、eos 3，4–6 是任务标记 `<CTX>`、`<READ>`、`<OUT>`。
- 权重 INT8 量化，计算与 KV 缓存为 FP32（日语 kvbatch-v4 fp32kv 包，中文 kvbatch-v5 fp32kv MQA 包），只用 CPU。改变 compute units 需要先验证模型兼容性和整条输入路径。
- 一个包提供 `prefix`、`score`、`scored`、`logits` 四个函数，由 [VimeKVBatchLanguageModel](../../Packages/VimeEngine/Sources/VimeCore/Models/VimeKVBatchLanguageModel.swift) 按需分别加载。前文的 KV 缓存跨按键复用，前文变长时只计算新增部分。
- 单次批量大小按进程剩余内存决定。

模型文件进入键盘扩展和单元测试 bundle，主 App 不打包（见 [project.pbxproj](../../Vime.xcodeproj/project.pbxproj) 的排除项）。

## 加载与内存

键盘进程同时只持有一个语言模型，由 `JapaneseCandidateWorker.LanguageModelStorage` 管理：切换到另一种语言时先释放已加载的模型。加载和推理都在串行的模型队列上，冷启动不阻塞首批候选。加载失败时记录日志，继续使用词典候选；没有可回退的旧版模型。

收到内存警告后模型进入暂停状态，词典候选照常工作。键盘下一次出现时，如果距暂停已超过 30 秒且进程还有至少 96 MiB 余量，会自动恢复；也可以把排序切到词典再切回模型来重试。按键和宿主切换不会重新加载模型。

## 日语

模型使用光标左侧最近一个未结束的句子，最多 64 个字符。有两种评分方式：任务模式以「前文 + 读音」为提示评估候选（含 EOS），语言模型模式只看候选接在前文后面是否自然。排序分数为 `gen + 1.6 × lm`。

- **逐键重排**：对 AzooKey 消费完整输入的前 20 个候选评分。上一键的首选已经确定的前缀有保持加分（2.0），原顺序有很小的先验（每位 0.05），避免首选来回跳动。全部评分在首次发布的 60 ms 窗口内完成才使用，否则显示词典顺序。
- **停顿后生成**：停顿约 0.22 秒后，对 4–48 个假名的读音做受读音约束的 beam 搜索（beam 16，取 10 个）。最多插入两个生成候选，原有候选的相对顺序不变；只有两项分数都明显领先、且当前首选不受个人偏好保护时，才替换首位。

显式调整过转换范围时和片假名模式下不使用模型。哪些情况跳过模型见 [候选与联想](../Architecture/Candidates.md)。

- **确认后联想**：先发布 AzooKey 原生联想。模型随后在语言模型模式下补充最多 5 个最可能的下一词（整 token、不含标点；单字除助词外概率需 ≥ 8%），并为记住的联想评分；合并后的列表按「来源分 − 名次代价 + 用户分」重排，名次由接在前文后的对数概率决定。重排超过 250 ms 时保留合并顺序。代码在 [JapaneseLanguageModelV6+NextWords](../../Packages/VimeEngine/Sources/VimeCore/Models/JapaneseLanguageModelV6+NextWords.swift)。

## 中文

| 用途 | 内容 | 时限或触发 |
| --- | --- | --- |
| 候选重排 | Rime 的前 8 个整词候选和最多 16 个整句，整句显示最好的 3 个 | 等待 60 ms；300 ms 内到达的结果还可以更新一次 |
| 整句拼音纠错 | 找出首句里最不通顺的两个 token，比较改一处拼写后的结果 | 全拼，4–48 个字母，停顿约 0.08 秒 |
| 整句生成 | 受拼音约束的生成，与当前首选比较 | 九宫格和仓颉、速成除外，停顿约 0.08 秒 |
| 下一词联想 | 重排 Rime 给出的词组，并补充最多 4 个模型预测的词 | 等待 120 ms，超时按词典顺序 |

新消息开头没有前文时，整句生成会用同一输入框里刚发送的消息作为上下文，只保存在内存中。粤拼和仓颉、速成的候选不经过模型。参数定义在 [ChineseCandidateRanking](../../Packages/VimeEngine/Sources/VimeCore/Chinese/ChineseCandidateRanking.swift)、[ChineseSentenceCorrection](../../Packages/VimeEngine/Sources/VimeCore/Chinese/ChineseSentenceCorrection.swift)、[ChineseSentenceGeneration](../../Packages/VimeEngine/Sources/VimeCore/Chinese/ChineseSentenceGeneration.swift) 和 [ChineseModelSuggestions](../../Packages/VimeEngine/Sources/VimeCore/Chinese/ChineseModelSuggestions.swift)。

模型不做在线学习，用户偏好另行叠加，见 [学习与个性化](../Architecture/Personalization.md)。公开的准确率或延迟结论应注明模型、数据集、评分口径、构建配置与设备。

## 更换资源

模型、分词器、索引和 manifest 必须作为匹配的一套交付。替换时同时更新：

- `Shared/Resources` 中的文件，以及 pbxproj 的 target 排除项；
- [ModelResources.Release.xcfilelist](../../Configuration/ModelResources.Release.xcfilelist)；
- `VimeKVBatchLanguageModel.Variant` 与加载类中的资源名；
- [validate_model_resources.py](../../Scripts/validate_model_resources.py)，包括不得再打包的旧文件清单；
- 许可与训练数据署名 [vimeml.txt](../../Vime/Resources/Licenses/vimeml.txt) 和第三方声明；
- 参考数据 `Tests/UIKit/Resources/VimeMLGenerationFixtures*.json`。

然后校验资源：

```sh
python3 Scripts/validate_model_resources.py
# 也可校验构建产物中的实际资源目录：
python3 Scripts/validate_model_resources.py --resources '<BUNDLE_RESOURCE_DIRECTORY>'
```

模型一致性由 `JapaneseV6GenerationTests`、`ChineseV2GenerationTests` 和 `VimeKVBatchLanguageModelTests` 核对。模拟器结果不能代替真机的延迟与内存测量。
