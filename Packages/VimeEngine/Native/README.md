# Vime Native

C++20 输入引擎原型。可把整个 `Native/` 目录单独检出构建。核心只依赖 C++ 标准库。当前覆盖八种中文布局、日语假名与罗马字、韩语两套式与天地人、英文直输与滑行识别。现有 Swift 引擎继续服务客户端。

## 独立构建检查

仓库根目录执行 `bash Native/evaluation/standalone.sh "$dir/isolated"`。输出目录需为新路径。脚本按当前 `HEAD` 导出 `Native/`，从零构建工具和测试。只在 `VIME_MODEL=ON` 时另取分词器及 VimeML 的便携源码，可指定 `VIME_MODEL_RESOURCES` 运行真实评分用例。

检查结果保存在 `evidence.json`。`targets.dot`、`build.log` 和 `build/*.map` 记录 CMake 依赖图、编译命令与链接清单。macOS 另检查 SwiftPM 依赖并运行 Swift 会话测试。该检查覆盖新目标，正式客户端与根目录旧包的迁移进度见[重写计划](../Docs/Rewrite.md)。

## 构建和回放

以下命令在仓库根目录运行，需要 CMake 3.22 以上和支持 C++20 的编译器。

```sh
cmake -S Native -B .build/native -DCMAKE_BUILD_TYPE=Release
cmake --build .build/native -j 4
ctest --test-dir .build/native --output-on-failure

cd .build/native
./vime-replay demo.vdict zh n i h a o :range=2 :pick=0 :pick=0
./vime-replay demo.vdict zh xian :reset "xi'an"
./vime-replay demo.vdict ja かな へんかん :range=2 :pick=0 :pick=0
./vime-bench demo.vdict
```

每个参数是一条操作。普通文字追加输入，`:back` 退格，`:reset` 清空会话，`:range=N` 只看指定长度的前缀，`:range=0` 恢复全部范围，`:syllable=ni` 固定首音节，`:pick=N` 选择从零开始的第 N 项。输出中 `commit` 是本步插入的文本，`preedit` 是剩余输入，`keys` 表示将消费的原始输入单元数。

- `nihao` 选择长度 2 的首项，提交“你”，留下 `hao`。再选首项提交“好”。
- `xian` 可以查出“先”和“西安”。`xi'an` 只允许在指定位置断音，仍能匹配词典里的 `xi an`。
- `かなへんかん` 限定前两个假名后选“仮名”，余下的 `へんかん` 可以继续选“変換”。

## 编辑未上屏文字

`:caret=N` 把光标移到 `vime_preedit()` 第 N 个 UTF-16 代码单元之后，0 表示开头。每步输出的 `caret=` 是引擎夹取后的实际位置。支持八种中文布局。其他语言返回 `VIME_UNSUPPORTED`。`:choose=文字` 按候选内容选择，`:raw` 显示包含已选前缀的原始按键。以下命令从仓库根目录执行。

```sh
.build/native/vime-replay .build/native/demo.vdict zh nihaoshijie :caret=5 :back i :pick=0 :caret=0 :caret=8 :pick=0
.build/native/vime-replay .build/native/demo.vdict shuangpin :options=1024 n i h c :caret=5 :back c
.build/native/vime-replay .build/native/demo.vdict nineKey :options=1024 64426 :caret=4 :back 4
.build/native/vime-replay .build/native/demo.vdict jyutping :options=1024 nei x x hou 2 :caret=4 :raw
```

| 操作 | 可见结果 |
| --- | --- |
| `nihaoshijie :caret=2` | 光标在 `h` 前，候选只来自 `ni`。此处退格删除前面的 `i` |
| `:caret=5 :back i` | 把 `hao` 的 `o` 换成 `i`，光标停在 `nihai` 后，首选“你还” |
| `:pick=0` | 预编辑为 `你还shijie`，光标在末尾，`commit` 为空 |
| `:caret=0` | 已选前缀受保护，实际偏移为 2 |
| `:caret=8 :pick=0` | 一次提交“你还世界”，清空预编辑，偏移归零 |

光标默认在末尾，`vime_caret()` 等于当前显示文本的 UTF-16 长度。移动光标不改变 `vime_preedit()` 的任何字节。双拼和九宫格默认保留原始键串。需要显示读音时，在空会话中单独启用 `VIME_DISPLAY_READING`（`:options=1024`）。以 `ni hao` 为例，间隔两侧对应同一按键边界。全拼和九宫格可以在字母之间移动。双拼、注音、粤拼和形码只允许停在音节或编码边界，等距时取较早的位置。例如双拼 `hc` 显示为 `hao`，点击 `ha` 后方会吸附到 `hao` 末尾，退格一次删除 `c`。

光标和 `:range=N` 同时存在时，在光标前的按键数与 N 中取较小值。中间选词仅查询左侧输入，暂停整串纠错和附加候选。每次选择后保留所有未消费按键，光标回到末尾。启用 `VIME_HOLD_PREFIX`（`:options=16384`）可在末尾选词时也保留已选前缀，默认沿用立即提交前缀的行为。锁定后在原地退格会先撤销最后一个音节锁。移到锁内修改时，从受影响的音节起解除约束。客户端回写顺序见[宿主接入](../Docs/Integration.md#未上屏文字里的光标)。

粤拼可以不输声调，也可在音节后输入数字 1 至 6，或依次用 `v`、`x`、`q`、`vv`、`xx`、`qq`。指定声调时，只保留该音节读音匹配的候选。宿主开启 `VIME_DISPLAY_READING` 后，`neixxhou2` 显示为 `nei5 hou2`。光标只停在音节边界。退格按原始按键计数，`xx` 删除一个键后变为 `x`，显示声调从 5 变为 2。

CTest 的 `caret` 用例逐键复现 Swift `ChinesePreeditCaretTests` 的五个场景，覆盖全拼改字后选词、末尾追加、双拼吸附、已选汉字保护和其他语言拒绝移动。也可以用包含小鹤双拼的完整词库运行 `python3 -B Native/tests/caret.py .build/native/vime-replay /path/to/all.vdict`。

## 编译词典

```sh
.build/native/vime-dictc Native/data/demo.tsv .build/native/custom.vdict
```

[示例词表](data/demo.tsv) 使用 UTF-8，按 Tab 分成语言、读音、表记、整数代价四列。`zh` 读音使用小写拼音，空格标记音节边界。`ja` 读音使用假名。输入与词表按原始码点精确匹配。代价取 0 至 1,000,000，越小越优先。相同语言、读音与表记的重复记录保留最小代价。编译器规范排序后输出，输入行顺序不影响二进制结果。

`.vdict` v3 使用小端序。文件头为 `VDIC`、版本、词条数、正文 FNV-1a 32 位校验值。正文由按布局和按键排序的记录偏移表、按布局和表记排序的反查编号表、变长词条组成。偏移和编号均为 32 位无符号整数。记录头包含布局编号和三个 UTF-8 字节长度（各 1 字节）、代价（4 字节）、从词尾开始计的输入边界位图（8 字节），后接按键、读音、表记。加载时检查所有偏移、反查排列、排序、编码和长度。日语词条把 8 字节边界位图替换为左、右连接类别（各 4 字节）。若含连接表，文件末尾追加类别总数（4 字节）与行优先的方阵（每格 2 字节，上一词右类别为行，当前词左类别为列）。v1 和 v2 的词表需要重新编译。

### 中文语言包

从仓库根目录构建。首次加上 `--fetch`，通过已登录的 GitHub CLI 下载并校验原始数据。已有缓存时可离线运行。默认打包全拼、九宫格、双拼、注音、仓颉、速成、五笔、粤拼。用 `--layouts zh nineKey` 等参数可以仅构建所需布局。`--scheme` 指定双拼默认方案，未指定时使用小鹤。同时编入 `zh` 和 `shuangpin` 会额外写入六套音节编码表，运行时可在同一份词库上切换方案。

```sh
python3 Native/tools/language_pack.py .build/native/zh.vdict --cache .build/wordlists --compiler .build/native/vime-dictc --fetch
.build/native/vime-replay .build/native/zh.vdict nineKey 64426 :syllable=ni :back
python3 Native/evaluation/compare.py --native .build/native/vime-replay .build/native/zh.vdict
```

[数据清单](data/sources.json) 固定版本、来源、校验值与许可。原始表包括 mozillazg 的单字与词组读音、简繁词频、形码与粤拼文本表。语言包工具直接读取文本，使用自有编译器生成索引。随包输出的 JSON 清单记录来源、输入条数、超长过滤数和最终校验值。分发语言包时应携带实际使用的数据声明与许可。双拼键表取自项目原有的六种方案，注音按大千键盘表示。

全拼布局附带英文单词，中文包包含 OpenCC 简繁、台湾用词及香港字形文本表。转换按最长短语匹配，遇到多种写法取原始表第一项。仓颉和速成根据繁体词频表为常用词组拼接字根码，保留每个字的边界。粤拼以粤语语料为主，参考书面语词频。普通话按两份语料中日期、时段及其后续词的共现情况补充时间短语。

新版四语包约 205 MiB。新增的 150 组[长短句测试](evaluation/README.md#中文与日语长短句对照)按布局分别统计首选与前五命中数。模拟器耗时与真机预算分开记录。

```sh
.build/native/vime-replay .build/native/zh.vdict zh :script=3 ruanjian
.build/native/vime-replay .build/native/zh.vdict zh :reconvert=中國
.build/native/vime-replay .build/native/zh.vdict zh :options=2 nihaohello
.build/native/vime-replay .build/native/zh.vdict zh :options=1 nihap
```

- `vime_set_script` 支持原文、简体、繁体、台湾用词及香港字形。改变显示会使旧候选令牌过期。`vime_reconvert` 对选区按表记反查并寻找代价最低的按键组合。中文查不到时再尝试简繁归一。
- 全拼空会话可以用 `vime_set_options` 组合开启纠错（1）、英文混输（2）、多音节首字母简拼（4）和模糊音（8）。纠错在最多 14 个字母内尝试一次增删、相邻交换或键盘同排邻键替换。混输在组句过程中匹配英文单词。简拼使用独立索引，例如 `nh`。模糊音允许词内一次声母或韵尾替换，例如 `sijie`。`vime_candidate_flags` 标记实际使用的路径。
- 开启 `VIME_INITIALS` 后，一个词可以混用完整音节和首字母，例如 `nhao` 和 `nih` 都能找到“你好”，`mingtianj` 能找到“明天见”。引擎按最长合法音节切分，尊重手动输入的分隔符，并按完整读音核对已拼出的音节。单次混拼查找最多处理 24 个字母、6 个音节和同组前 128 条词典记录。更长的输入由多个词组连接。补全音节后，引擎会隐藏只消费该音节首字母的旧候选。
- 全拼和九宫格可用 `:syllable=ni :next=hao` 连续限定 `ni hao`。`vime_syllables` 列出下一个音节，`vime_lock_next` 追加约束。选词后保留后缀上的约束，退格按输入顺序逆向解除。
- 宿主的 `syllable` 是当前音节列高亮项，`lockedSyllables` 是已锁定的读音，多个音节用空格分隔。九宫格连续发送 `chooseSyllable` 会逐段锁定下一组数字，退格按相反顺序撤销。全拼可在同一列反复改选，改选后立即退格会恢复原拼写。
- 宿主核实文档锚点和已插入文本后，可用选词时的版本和插入文本调用 `vime_restore`，撤销最近一次选择。宿主负责同步删除文档中的插入，核心还原输入、读音约束和转换范围。继续输入、切换会话或重复使用旧凭据都会使撤销失效。

### 日语语言包

```sh
python3 Native/tools/language_pack.py .build/native/ja.vdict --layouts ja --cache .build/wordlists --compiler .build/native/vime-dictc --fetch
.build/native/vime-replay .build/native/ja.vdict romaji k o n n i c h i h a
.build/native/vime-replay .build/native/ja.vdict romaji watashihagakkouniikimasu
.build/native/vime-replay .build/native/ja.vdict ja かなへんかん :range=2 :pick=2
.build/native/vime-bench .build/native/ja.vdict romaji
```

工具从固定版本的 Mozc 文本词典、后缀表、类别定义和连接代价表编译。输入为 1,286,725 条假名读音记录，连同辅助索引，语言包约 104 MiB。词形来自词表，活用形式和助词各自保留连接类别。解码按词条代价与连接代价累加，每个位置保留最多 24 条含右类别的路径，再取最多 8 个不同表记。微型词表省略连接数据，代价默认为零。

`ja` 接受假名。`romaji` 支持假名、罗马字、撥音、促音、拗音和长音。每次修改按键后复用未改变读音的路径。`n` 在末尾先显示原字母，搜索时按“ん”查询。`kyo` 的“きょ”只能整体选取，`:range=3` 消费三个字母。退格删除原始按键，选词后保留剩余按键供继续输入。

桌面 Release 回放中，8 组罗马字首选命中 7 组，4 组假名首选命中 1 组，12 组全部在前五。`kanji` 首选“感じ”，“漢字”排第二。`かなへんかん` 首选“かな変換”，“仮名変換”排第四。结果与[旧版同分组](evaluation/README.md)的命中数一致。

### 日语补充候选与搜索

```sh
.build/native/vime-replay .build/native/ja.vdict romaji :options=16 tushuguan
.build/native/vime-replay .build/native/ja.vdict romaji :options=2 Swiftnihongo
.build/native/vime-replay .build/native/ja.vdict romaji :date=20240229 ashita
.build/native/vime-replay .build/native/ja.vdict emoji neko
.build/native/vime-replay .build/native/ja.vdict jaNext 日本
```

- 日语用 `vime_set_range` 调整文节时，日期、单位和全半角转换按当前文节生成。输入 `kyouha` 后设为 `:range=4`，选中日期只替换 `kyou`，后面的“は”留在组字中。直接输入假名“きょうは”时，同一文节对应 `:range=3`。撤销选词可恢复原来的文节范围。
- `vime_live_preedit` 返回实时转换预览。`vime_preedit` 保留原始组字显示，宿主只在确认选择后写入。
- `VIME_PINYIN_KANJI` 允许用普通话拼音查日语汉字。工具把日语词条的新字体映射到汉语读音，再将拼音和日语读音存入独立索引。整词日语命中时优先日语。遇到 `zh`、`uang` 等特征或中间有未转换的字母时优先拼音。同时支持拼音汉字前缀与罗马字送假名/助词后缀组合（如 `tushuguanno` →「図書館の」、`xuexisuru` →「学習する」）。
- 日语数字栏通过 `convertsNumbers` 和 `numberForms` 读取整数写法。最多 20 位，接受全角、半角和混排。`123` 依次提供「百二十三」「一二三」「壱百弐拾参」，`007` 只提供「〇〇七」。普通候选保留原文、宽度变体和逐位写法的顺序。假名和罗马字输入可转换单位，`５きろ` 提供 `５km` 与 `５kg`，保留数字宽度。Android 关闭数字转汉字时直接插入数字。
- `VIME_MIXED_ENGLISH` 在日语路径中保留英文原始大小写。宿主用 `vime_set_date` 传入本地年月日，今天、昨天和明天均从这一日期计算，便于离线重放。
- `vime_emoji_search` 使用 Unicode CLDR 关键词、日语读音和英文名，在中文包内也支持简繁与拼音。结果先看精确命中，再按前缀补全。可用性及肤色由宿主处理。
- `vime_japanese_next` 反查前文末词的右连接类别，再按连接代价和词形代价对常用后续词排序。`vime_lookup` 的前缀续词查询另行返回同一词的剩余文字。

### 韩语语言包

韩语宿主把「选词」与「确认原文」分开处理。点候选提交所选词并加半角空格。按空格保留当前组字并加空格。按回车先提交组字再换行。切换语言或确认原文时不追加空格。两套式按键没有韩语匹配时，最多追加两个同键英文前缀补全。天地人不提供同键英文，英文候选不写入韩语学习记录。

启用 `VIME_PREF_SUGGESTIONS` 且输入框允许学习时，韩语按空格或选词后从 Vime 的 `KoreanLexicon.bin` 读取下一词，过滤重复项及地区屏蔽词。联想候选使用独立版本号。切换输入框、关闭联想或开始组字会清除旧列表。没有这份表时，韩语组字和词典候选仍可使用。

韩语工具使用 `msgpack` 解包 wordfreq 3.1.1，另从 python-mecab-ko-dic 2.1.1.post2 提取名词与词干。工具只读取这两份包的数据文件，构建端需要先安装 `msgpack`。离线缓存可复用，两份 wheel 均校验 SHA-256。韩语和英文合并约 8.6 MiB，本次编入 61,157 条韩语词和 46,906 条名词索引。

```sh
python3 -m pip install msgpack==1.1.2
python3 Native/tools/language_pack.py .build/native/ko.vdict --layouts korean english --cache .build/wordlists --compiler .build/native/vime-dictc --fetch
.build/native/vime-replay .build/native/ko.vdict korean ㅎㅏㄴㄱㅡㄹ :back
.build/native/vime-replay .build/native/ko.vdict cheonjiin ㅅㅅㅣㆍㄴㄱㅡㄴㄴ
```

两套式支持兼容字母与现代分解字母，依次合成初声、中声与终声。后续元音会拆开复合终声。退格逐步撤销当前音节，之前已完成的音节整字删除。天地人使用 `vime_tap` 和相邻按键间隔，连续同键小于一秒时循环，`vime_type` 按 100 毫秒处理。退格撤销一个笔画或一组连按。

首项保留原组字。后续候选分别来自字母前缀补全、按有无收音选择的助词、同排近键纠错和两套式键位对应的英文。`vime_candidate_flags` 可区分这些来源。

### 英文直输和滑行

英文使用 `--layouts english` 生成的词表，也可使用上述韩英合并包。`vime_type` 直输原文，预编辑为空。键入、退格、选词或撤销成功后，在下一条命令前调用一次 `vime_take_edit`。核对插入点前的 `replace_before`，把它替换为 `insert`。重复读取同一条编辑返回 `VIME_STALE`。在英文路径中这条编辑已包含 `vime_select` 的提交内容。邮箱、URL 和普通标点按原样写入。

`vime_touch` 使用触点到键心的距离和词表前缀推断按键。`vime_glide` 接收 2 到 2,048 个轨迹点，按起点、终点、路径长度筛选词条，再将路径按弧长采样至 32 个点并结合词频排序。它只产生候选，宿主选择后才写入。`vime_glide_needs_space` 根据前文判断是否需要前导空格。两种输入可传入按 a 到 z 排列的 26 个键心，坐标单位为键宽。传空指针使用 QWERTY，Q 键中心为原点。

```sh
.build/native/vime-replay .build/native/ko.vdict english H e l l o
.build/native/vime-replay .build/native/ko.vdict english dont :pick=0
.build/native/vime-glide-tests .build/native/ko.vdict .build/wordlists/EnglishGlideLexicon.txt
```

扩展测试含 34 条常见词轨迹和 1 条镜像键盘轨迹，从前 5,000 个高频词中按频率加权抽样 400 次。键心偏移标准差为 0.22 个键宽，沿曲线加入采样噪声。测试要求首选至少 85%，前三至少 95%。这些是合成手势，设备上的真实轨迹另测。

## 可选模型评分

词典解码可单独运行。启用重排时，宿主按以下顺序把评分交给本地模型。

1. 在会话的串行队列调用 `vime_rank_begin`，指定 2 至 32 的候选上限和微秒预算。返回的 `count` 只覆盖第一组消费相同按键数的候选。中间编辑时会返回 `VIME_UNSUPPORTED`。
2. 用 `vime_candidate_at` 读取这组候选，把文本和读音复制到评分任务。任务只使用副本。预算从批次建立时开始，包含复制、排队和计算。宿主负责取消超时计算和释放模型。
3. 在原队列调用 `vime_rank_finish`，传回批次版本和按原顺序排列的有符号代价增量。代价相加后限制到无符号 32 位范围，代价较低的在前，相同时保持顺序。成功时重新读取候选版本。旧版本、超时和重复提交返回 `VIME_STALE`。
4. 首屏固定或触摸开始时调用 `vime_rank_freeze`，迟到的分数会被丢弃。输入变化后可为新版本建立批次。内存压力下调用 `vime_trim` 取消待处理批次，释放未使用的会话缓冲。已有候选、撤销记录和未领取的直输编辑仍然有效。

Swift 主线程宿主可调用 `try await session.rerank(frame, budgetMicroseconds: budget, score: score)`。闭包收到 `NativeRanking`，包含语言、日语读音、候选副本和版本号，按原顺序返回各项的 `Int32` 代价增量。入口在后台任务执行评分，回到主线程核验版本和时限。返回 `nil` 时保留原列表。可变模型应使用独立的串行执行器。其他宿主可以分开调用 `beginRanking` 与 `finishRanking`。触摸候选时调用 `freezeRanking`，展开面板、查看候选操作和内存回收也会冻结排序。

通过 JSON 接入时，调用 `rankBegin`，`value` 传正数微秒预算。按顺序复制返回帧的 `rankCandidates`、`rankReading` 和 `revision`。评分数组长度必须等于 `rankCount`。显示列表 `candidates` 会插入外来语、表情或翻译，也会过滤部分联想，不能用它的下标回填分数。评分后调用 `rankFinish`，文本为十进制版本号、冒号和逗号分隔的有符号代价，例如 `42:100,0`。调用 `rankFreeze` 固定当前顺序。私密输入、光标中间、形码和粤拼不提交模型。切换输入框、继续输入或超时后的旧批次无法改写候选。

可选目标 `vime-model` 使用仓库内的 VimeML INT8 推理库和 SentencePiece。默认构建只含词典引擎。开启 `-DVIME_MODEL=ON` 时需要保留仓库的 `AndroidSupport/Sources/VimeMLRuntime` 和 `Dependencies/VimeSentencePiece`。权重和分词器由宿主提供。`vime_scorer_open` 接收通过资源清单校验的 VML1 权重路径和对应分词器。中文使用 zh-v2，日语使用 ja-v6。接口见 [scorer.h](model/include/vime/scorer.h)。

`vime_scorer_score` 每批接受 2 至 16 项。中文按左侧上下文与候选联合分词，从所有序列共有的边界累计对数概率。日语按上下文、平假名读音、输出标记、候选与结束标记评分。每次只缓存一个相同前缀的 KV。切换输入框调用 `vime_scorer_reset`，离开对应语言或内存不足时调用 `vime_scorer_close` 释放模型和工作线程。资源加载失败、输入无法精确分词、超过令牌预算时沿用词典顺序。

[评分和增量测试](tests/ranking.cpp) 用确定的代价增量检验过期处理、消费范围和顺序，并在逐键输入和退格后与新建会话的全量结果对照。可用 `.build/native/vime-rank-tests /path/to/all.vdict` 在完整语言包上复测。见[跨平台模型评测](evaluation/README.md#原生跨平台评测)。

## 个人词库与迁移

新会话默认不访问个人词库。在允许学习的输入框中，用 `vime_store_open` 打开用户文件或传入 `NULL` 建立内存库，再用 `vime_session_set_store` 关联会话。一个库和关联的会话由同一串行队列操作。隐私输入框使用独立的未关联会话。切换输入框时清空旧会话，并按新输入框策略重新关联。

- 宿主成功写入选词结果后，调用 `vime_acknowledge(session, revision, event_id)`。传选词时的版本和持久唯一的非零事件编号，宿主事件使用低 63 位，迁移事件使用高位。空提交、快捷短语和登记词不产生学习记录。撤销时 `vime_restore` 同步撤回本次仍可识别的增量。
- 分段选词时，留在预编辑中的汉字不会产生学习事件。例如先选「你」留下 `你hao`，再选「好」，只在「你好」实际写入后确认一次。引擎合并各段按键、读音与词形。切换个人词库、经过私密会话，或某一段来自登记词与快捷短语时，不把整串作为新词学习。
- `vime_store_apply` 按顺序接收学习、登记和快捷短语事件。负数删除同语言、同按键、同读音、同文字和同来源的条目。`vime_store_clear_learning` 只清除学习数据。已显示的候选保留到下一次会话变更。中间编辑时暂停个人候选。
- 文件采用带校验值的 `VUSR1` 格式，最大 32 MiB。写入时持有旁路锁，重新读取当前快照，写入同目录临时文件，落盘并读回校验后原子替换。内容包含明文词条，放在应用私有目录，确认写入和导入应在宿主串行工作队列执行。

从旧版本导出文件迁移时，先对一份固定快照执行预检。`--dry-run` 读取现有个人库并验证合并后的数据和容量，报告 `would_apply` 与 `replayed`，不创建文件或写锁。去掉该参数后会按输入顺序批量导入。相同快照重复导入会跳过已执行的事件。

```sh
python3 -B Native/tools/migrate.py --tool .build/native/vime-user --dry-run \
  --input learned learned.tsv --input zh registered.json \
  --input ja japanese.json --input ko korean.json user.vusr
```

`learned` 接受文字、拼音和次数组成的制表符分隔行。先传导出表，再按旧版文件顺序追加多个 `--input learned`。同词同读音的正数取最大值，负数删除该读音下的词，删除后再次登记从新次数开始。`vime_store_apply` 和无模式参数的 `vime-user` 仍然接受增量。其余三类输入为版本 1 的 JSON。中文多音节登记词同时建立简拼索引，日语区分登记词与完整读音才出现的快捷项，韩语同词取最高次数。旧韩语上下文哈希无法还原，报告单列 `unmapped_context_hashes`。工具只输出统计数字，保留原导出文件供回退。

### 整组迁移与回退演练

`transition.py` 面向导出的旧版快照，在新的私有目录准备切换或生成回退文件。源文件、新库与回退文件分别保留。宿主在切换前停止旧库写入，确认完成标记后再打开新库。回退前同样先停止写入。以下命令使用已经编译好的 `vime-user`，两个输出目录在首次运行前均不存在。

```sh
tool=.build/native/vime-user
python3 -B Native/tools/transition.py --tool "$tool" "$private/upgrade" \
  --input learned learned.tsv --input learned pending.tsv \
  --input zh registered.json --input ja japanese.json --input ko korean.json
python3 -B Native/tools/transition.py --tool "$tool" "$private/upgrade" \
  --rollback "$private/rollback"
```

- 迁移在同一文件系统的私有暂存目录中复制源快照、导入、读回，并记录来源摘要和 `ready.json`。最后一次改名公布整个目录。相同输入重试只校验已发布目录，保留之后的学习和忘词。进程在公布前遭强制终止可能留下未发布的 `.vime-transition-*` 暂存目录，宿主只使用指定的正式目录。
- 回退在写锁内核对源快照和当前库。`zh.json` 与 `ja.json` 保留已有登记项的 UUID。`ko.json` 保留重置标记，删除韩语词后不能确认旧哈希的前词，会移除旧搭配并报告数量。`native_only` 统计旧格式无法表达的记录，这些记录仍保留在新库。
- `learned.tsv` 是中文学习词全量替换表。如果恢复的是原快照连同当时的待处理文件，则按顺序执行 `pending-00000.tsv` 的删除和 `pending-00001.tsv` 的新增或调整。两种恢复方式选其一。回退工具不会改写正在使用的客户端目录。

## 解码与会话

[公共 C 头文件](include/vime/vime.h) 定义 ABI 版本 1。`vime_dictionary_map` 只读映射文件。`vime_dictionary_open` 复制传入的数据，调用方可释放文件缓冲。`vime_lookup` 可按表记反查读音或查询续词。每个输入框创建单独的会话，多个会话共享只读词典。每个会话的调用由宿主串行执行。

1. `vime_type` 校验整段输入，在光标处插入，默认逐个追加。每个新位置向前查找能在这里结束的词条，与其起点处保留的路径组合。输入上限为 128 个 Unicode 标量，分隔符也占一个位置。
2. 路径代价为各词条代价之和。每个终点按代价、表记、读音升序保留前 8 条，同表记同读音只保留代价最低的路径。展示时先给出覆盖最长的候选，再按消费长度递减列出前缀。
3. 默认在末尾退格时，`vime_backspace` 可丢弃最后一帧，恢复上一步结果。`vime_set_range` 按原始输入位置限定前缀。选择前缀会一并消费紧随其后的拼音分隔符。
4. `vime_candidate_at` 返回的 `revision` 与 `index` 必须配对传回 `vime_select`。更新输入、改变范围、选词或重置都会使旧选择失效。过期选择返回 `VIME_STALE`，不会产生第二次提交。
5. 选词成功后插入一次返回的文字，用 `vime_preedit` 替换标记。提交后只重建剩余输入。所有返回字符串均由会话持有，宿主要在下一次修改前复制所需内容。

## 两端共用的宿主资源

[host_resources.py](tools/host_resources.py) 将完整词库、辅助表和可选模型整理到一个空目录。移动端在这个目录下打开 `native.vdict`。词库旁的表优先，其次读取 `--tables`，最后读取 `--models`。不传模型目录也能使用拆字和日语查询。

```sh
python3 Native/tools/host_resources.py "$dir/all.vdict" "$dir/engine" \
    --tables "$VIME_TABLES" --radical-cache "$dir/wordlists" --fetch
```

- `--tables` 只收集宿主读取的文件。`KatakanaEnglish.tsv` 支持 `computer` 转「コンピュータ」，`PinyinFalseFriends.tsv` 为「手紙」补「信件」注释。`LearningExclusions.bin` 和三份 `PredictionBlocklist*.bin` 分别控制学习排除和中日韩联想过滤。
- `--radical-cache` 按 [数据来源](data/sources.json) 锁定拆字表的提交和 SHA-256。首次下载需要 `--fetch` 和 `gh`，之后可离线复用。已有 `vime_radical.dict.yaml` 或 `radical_pinyin.dict.yaml` 时可直接放在词库或表目录，省略这两个参数。打包后的名称统一为 `vime_radical.dict.yaml`，由 C++ 直接读取。例如全拼输入 `urener` 可以选「你」。
- `--models` 追加中日两套权重和分词器。`VERSION` 由所有选中文件的名称和摘要计算。只有词库时保持原来的词库 SHA-256。
- 下方两端隔离测试的词库参数都可以改为 `"$dir/engine/native.vdict"`。两端按资源是否存在追加拆字、外来语和同形词注释用例。Android 带模型测试仍需把模型目录作为最后一个参数传给构建脚本。

## 安装后复用词库校验

`vime_dictionary_map` 每次检查完整的词库。对安装在本机、只通过原子替换更新的只读文件，宿主可以在安装完成后调用 `vime_dictionary_map_cached(path, cacheDirectory, &dictionary)` 预先校验。校验成功后可以关闭句柄。键盘再次打开时给出相同的词库和应用私有缓存目录。Swift 可以使用 `NativeSession(dictionary: url, privateCache: cacheURL)`。JNI 使用 `start` 的第三个参数。

缓存目录内的 `vime-native.validation` 只记录上次通过校验的词库格式、设备号、inode、长度、修改和状态变化时间、记录数与头部校验值。缓存命中时从映射文件读取索引边界和矩阵维度，逐条检查命中的词条。替换文件、缓存丢失或损坏时重新全量校验。无法写缓存时仍可使用有效的词库。外部导入文件、无法保证纳秒级时间戳和稳定文件标识的文件系统仍用全量校验。不要原地修改活动词库。

```sh
cache=$(mktemp -d)
.build/native/vime-bench "$dir/all.vdict" --startup "$cache"
.build/native/vime-replay --cache-dir "$cache" "$dir/all.vdict" zh n i h a o
```

2026-12-13 使用 194 MiB 完整词库测量了一轮宿主打开耗时。iOS 模拟器首开 1019 毫秒，再开 0.30 毫秒。Android 模拟器首开 653 毫秒，再开 3.39 毫秒。首开包含宿主初始化，再开复用了系统文件缓存。安装或升级后应在应用的资源准备阶段完成首次校验。

## 持续输入的宿主接口

[宿主接口](host/include/vime/host.h) 每个实例持有一份映射词库和一个活动会话。`startInput` 用于新输入框。`setMode` 的两个参数沿用 Android 语言编号（中文 0、日语 1、韩语 2）和中文布局编号（全拼 0 至粤拼 7）。切换语言时先提交当前组合。`toggleEnglish` 进入直输模式，再次调用返回原语言。`setLeftContext` 用于核对英文替换的目标词，外部移动光标后需先更新上下文。

Swift 客户端可在测试构建引用此目录的本地包 `VimeNative`。将同一 `NativeSession` 的所有调用放在一个串行执行器上。先按顺序应用 `edits`，再通过 `preedit` 和 `selectedRange` 更新标记文本。选词时传入用户实际触摸的那一帧。上一输入框或上一次输入的候选会得到 `Failure.stale`。

```swift
import VimeNative

let session = try NativeSession(dictionary: dictionaryURL)
_ = try session.send("startInput")
let original = try session.send("type", text: "nihaoshijie")
let moved = try session.moveCaret(toPreeditOffset: 5)
_ = try session.send("backspace")
let corrected = try session.send("type", text: "i")
let chosen = try session.select(0, in: corrected)
```

Swift 的 `NativeFrame` 提供布局、简繁、候选栏、键帽提示、组字标点和候选纠错/联想标记。日期格式调用 `session.setCalendarFormat(date: .slash, time: .chinese, offsetSeconds: nil)`。日期支持 `.chinese`、`.hyphen`、`.slash`，时间支持 `.colon`、`.chinese`。省略时区偏移时跟随设备时区。Android 继续通过 `setPreferences` 的 `vime.chineseDateFormat`、`vime.chineseTimeFormat` 和可选 `offsetSeconds` 传递相同配置。切换格式后用新帧更新候选，之前的触摸版本失效。

Android 使用 `-DVIME_JNI=ON -DANDROID_STL=c++_shared` 构建 `VimeEngine`。将完整词库以 `native.vdict` 放入 `NativeEngine.start` 指定的资源目录。返回的 JSON 延用 `edits`、`composing`、`preedit`、`candidates` 和 `syllables` 等字段，并携带 `status`、`revision`、`caret`。JNI 兼容现有同步索引选词。宿主通过 `call("setCaret", offset, "")` 移动光标，使用引擎返回的 UTF-16 位置。接口尚未接入正式键盘。现阶段覆盖核心键入、候选选择、布局切换、假名操作和英文直输。宿主可传入输入偏好，未实现的命令返回 `VIME_UNSUPPORTED`。

Android 同时启用 `VIME_JNI` 和 `VIME_MODEL` 后，启动时分别检查中文和日语的权重与分词器。默认自动评分。非私密输入更新后，JNI 先返回词典结果，再经主线程 `NativeEngine.onUpdate` 发送排序结果，`edits` 为空。自动评分预算为 500,000 微秒。没有安装对应语言的模型或无法投递主线程回调时，仍可使用同步的 `rankBegin` 和 `rankFinish`。

宿主需要指定预算或上下文时，通过 `setPreferences` 把中文的 `bool["vime.chineseLanguageModel"]` 设为 `false`，或把日语的 `string["vime.candidateRanking"]` 设为 `"engine"`。再在主线程调用 `NativeEngine.call("rankAsync", budget, revision.toString())`。`budget` 是正整数微秒，版本号后可追加冒号和最长 1024 字节的 UTF-8 上下文。状态 0 表示已排队。同一版本只接受一个批次，自动评分已排队时重复请求返回 `VIME_STALE`。后台只保留最新快照，最多取八个消费范围相同的候选。切换输入框、修改上下文、冻结排序或过期时丢弃结果。私密输入框不排队。

按[跨平台评测](evaluation/README.md#原生跨平台评测)准备完整语言包与两个构建目录。Android 构建目录需额外启用 JNI 和共享 C++ 运行时。测试读取实际客户端的 Kotlin 声明，使用 JDK 17 以上、Kotlin 2.2、Android SDK 36 与构建工具 36.1.0。

```sh
VIME_TEST_PACK="$dir/all.vdict" swift test --package-path Native
bash Native/tests/ios-host.sh "$dir/sim" "$dir/all.vdict"
bash Native/tests/android-host.sh "$dir/android" "$dir/all.vdict" "$ANDROID_NATIVE_ENGINE_KT"
```

iOS 测试通过 `simlease run` 租用设备并自动归还。Android 测试只在指定设备的临时目录运行，结束后清除本次测试文件。

### 中文候选栏与联想

中文候选栏保留前三项文字。首选完整匹配多字词时，最多一个对应表情排到第四位，例如输入 `nihao` 时的 👋。单字、简拼、纠错、模糊音和其他同音词的表情排在八个文字候选之后。文字不足八项时接在已有候选后。光标在组字中间时不插入表情。

开启 `VIME_PREF_SUGGESTIONS` 后，中文上屏会用最近八个字符内的连续汉字查词。先查刚选的词，再连同前文从长到短查找词典中的短语。两次查询都命中的第一个续词会排到首位。例如先选“我”，再选“想”，“要”就会排在“到”之前。如果没有共同续词，长词最多补一个空位。选择联想只插入新增文字。

宿主用 `setLeftContext` 或 Android 的 `observeDocument` 更新光标左侧文字。连续选词时，引擎会记住刚上屏的部分，无需等待宿主回传文本。遇到标点或换行时停止向前匹配。切换输入框、外部移动光标并调用 `hostChanged`、关闭联想和进入私密输入都会清理这段记录。

### 输入偏好

Swift 可调用 `try session.configure([.traditionalLayouts, .fuzzyRetroflex, .pinyinLookup, .katakanaEnglish])`。C 宿主将 `host.h` 的 `VIME_PREF_*` 组合后传给 `configure` 的 `value`。Android 继续传 `setPreferences`，读取 `engineJSON()` 中的 `bool`。每次传完整配置。

- 全拼支持独立开关平翘舌、前后鼻音及 l/n、f/h 混淆。底层 `VIME_FUZZY` 仍启用全部三组，逐组设置用 `VIME_FUZZY_RETROFLEX`、`VIME_FUZZY_NASAL` 和 `VIME_FUZZY_INITIALS`。候选沿用 `VIME_FUZZY` 来源标志。
- 全拼纠错、模糊音、日语拼音查字和片假名英语从下一段输入生效。当前输入、光标、音节锁定和未确认的选词保留。繁简、台湾字形、日语实时转换与空格宽度可以立即切换。注音、仓颉、速成和粤拼共用独立繁简开关。
- 这里的设置只控制原生宿主支持的上述选项。模型重排和时区仍需调用方单独接入。

### 键位与标点

`keyInfo` 返回当前布局的 `keys`、上滑符号 `swipes`、长按字符 `holds`、逗号和句号。Swift 调用 `try session.send("keyInfo")`，地址栏传 `value: 1`。Android 传入 `{"address":false,"swipes":{"q":"","w":"@"}}`，空串关闭该键的上滑符号，未指定的键使用默认值。地址栏采用英文标点映射。

全拼提供声调，英文提供重音字符。韩语两套式每键返回普通和 Shift 两个字母。注音按大千键位返回四行，仓颉、速成和五笔返回字根。双拼从当前词典的单音节记录生成声韵提示，按宿主缓存。分号键仅在词典使用该键时出现。微型词库的提示覆盖范围取决于单音节样本。

#### 双拼方案切换

使用新版工具同时构建全拼与双拼后，`vime_set_shuangpin` 可在双拼会话空闲时切换到小鹤 `flypy`、自然码 `ziranma`、微软 `mspy`、搜狗 `sogou`、智能 ABC `abc` 或拼音加加 `pyjj`。传空串恢复构建时的默认方案。缺少编码表返回 `VIME_UNSUPPORTED`，原方案保留。旧包可继续用原有默认索引，使用运行时切换前需要更新词库。

Swift 调用 `try session.setShuangpin(.mspy)`。Android 通过 `setPreferences` 的 `string` 对象传入 `vime.shuangpinScheme`。键帽提示和分号键按新方案刷新。已有输入按原方案完成，下一段使用新方案。重新转换从汉字反查拼音，再按当前方案生成按键。学习记录的读音与新键位不匹配时不参与候选。

```sh
.build/native/vime-replay .build/native/demo.vdict shuangpin :scheme=mspy :options=1024 n i h k :caret=4
python3 -B Native/evaluation/shuangpin.py .build/native /path/to/words /path/to/all.vdict
```

第二条命令使用构建完整词库的同一份数据缓存，逐个生成固定方案索引，逐键比较预编辑、光标、候选顺序、消费范围和代价。样本包含全部单音节编码、按固定间隔抽取的词条和七字以上词条。

Android 设置中的 `vime.chinesePunctuation` 与 `vime.japaneseFullWidthSymbols` 控制上滑符号的本地化。`vime.japanesePunctuation` 可选「、。」「，．」「、．」「，。」并同步到假名标点按键。

### 符号面板

Android 使用 `NativeEngine.call("catalogs", 0, "")`，Swift 读取 `try session.send("catalogs").catalogs`。切换语言后重新读取第一组「常用」。每种语言提供 33 个常用键，其余符号、颜文字、八组表情、长按符号和肤色变体共享。`tones` 的每个数组从原始表情开始，比较肤色时忽略显示选择符。Android 读取 `setPreferences` 的 `region`，Swift 可以配置 `.regionCN`，使面板和表情搜索遵循同一地区设置。分类标题采用中文，字体对组合表情的支持仍需客户端检查。

[符号表](data/symbols.json)整理自 Vime 的键盘符号和长按变体。表情采用与词典生成一致的 [Unicode 数据版本](data/sources.json)，分发时保留 [Unicode 许可](data/Unicode-LICENSE.txt)。常规构建使用生成好的 `host/catalog_data.hpp`。更新数据后在 `Native/` 中运行下列命令，`cache` 指向语言包的原始数据目录。

```sh
python3 tools/catalog.py "$cache" --fetch
python3 tools/catalog.py "$cache" --check
```

### 中文金额与字母数字混输

在 Swift 或 JNI 宿主中逐键发送 `type`。全拼先输入 `v` 再输入数字进入人民币金额模式，整数最多 16 位，小数最多 2 位，`。` 与 `.` 都可输入小数点。`v1234.56` 的首选为「壹仟贰佰叁拾肆元伍角陆分」，第二项为 `1234.56`。空格选首项，回车提交数字。切换繁体后同步更新大写用字和候选版本。

其他中文拼写后输入数字可继续追加 ASCII 字母和数字，保留按键大小写。`ni1xy` 只提供原文，删完 `1xy` 恢复 `ni` 的候选。九宫格数字继续拼读，粤拼的 1 到 6 优先表示声调。金额和字母数字后缀由宿主管理，光标停在末尾，支持退格和滑动删除恢复。该状态不请求后台排序，也不写入学习记录。

### 行尾算式

`calculation` 接收光标前文本，返回原始算式 `expression`、结果 `result` 和完整等式 `equation`。Android 无建议时得到空对象，Swift 的三个字段为空。计算过程不改动会话。支持全角数字和运算符、括号、正负号、四则运算和百分号。末尾已有等号时保留其原始形式。日期、电话号码、紧跟英文字母的数字、除以零和未写完的算式不出建议。

最多解析连续 128 个字符，每个数最多 28 位，括号与一元运算最多嵌套 16 层。中间计算使用十进制整数分子和分母，最后一步才舍入。整数位完整显示，小数按十位有效数字舍入。结果超过 80 个字符时不出建议。

### 滑动退格与反向恢复

手势开始时调用 `deleteStepsBegin`，随后用 `deleteStep` 传有符号的步数。负值删除，正值恢复，`deleteTaken` 表示当前已经取走的部分。超出可删除或可恢复的范围时停在边界。

未上屏时保留一份手势起点的组合状态。滑动删除沿用单次退格的规则，撤销音节锁定单独占一步。向回滑动时从起点重放仍要保留的删除步骤，因此可以恢复拼音中间的光标、候选消费范围、日语罗马字与韩语组字。清空组合后继续向左滑动不会删到文档正文。

Android 在已上屏的文字中通过 `observeDocument` 提供光标前后片段与输入框标识。JNI 在手势开始时使用系统 ICU 的字符边界，旗帜、带肤色的表情和组合附标按一个显示字符处理。文档变化、切换输入框和开始新输入时清除旧手势。私密输入框不缓存文档正文。

### Android 触点纠偏

`resolveLetterTap` 接收当前键帽的矩形、按下位置、原始键、输入间隔和布局。返回实际字母、原始字母、命中矩形，以及是否经过空间校准或语言纠偏。距键中心的横纵距离都在键宽和键高的 35% 以内时保留原键。边缘触点先比较校准后的位置，再根据输入前缀检查邻键。私密输入直接返回空对象。九宫格和假名等面板只使用位置校准。

按键生效后通过 `letterTapDone` 登记，单次退格最多追溯三个键，1.8 秒内改按相邻键可更新偏移。批量退格发送 `calibrationBackspace(1)` 清除未完成的样本。连续输入在收到非单个英文字母的写入时汇总，自动改判的键不作为正常命中样本。

`flushCalibration` 把每键的样本数和归一化偏移写入应用数据目录的 `native.vusr.touch`，按横竖屏、单手左右、长音键行、数字面板和韩语分开。文件不记录按键顺序或文档内容，损坏时退回默认键位。私密输入期间不加载或更新此文件。当前回归使用构造的中心和边缘触点，实际误触率仍要在真机测量。

### 输入框隔离与学习确认

每次 `startInput` 都清空前一输入框的会话并断开个人词库。默认不读写个人文件。确认输入框允许学习后，Swift 调用 `startInput(allowLearning: true)`，Android 在 `startInput()` 之后调用 `call("privateInput", 0, "")`。切换为私密模式用 `privateInput(1)`。进入下一个普通输入框时会重新读取文件，损坏的文件返回 `VIME_CORRUPT_STORE` 并保持私密模式。

Swift 初始化 `NativeSession` 时可指定 `personalStore`。Android 使用 `NativeEngine.start` 第一个参数所指应用数据目录中的 `native.vusr`。未配置文件路径时使用随宿主销毁的内存词库。正式应用需为该文件准备独立、可写的私有目录。

Android 的 [NativeTransactions](android/NativeTransactions.kt) 使用现有的 `NativeEngine.call`，无需增加 JNI 声明。在触摸开始时调用 `freeze(revision)`，触摸结束时把同一版本传给 `select(index, revision, expanded)`。返回空值时丢弃该次触摸。协议的 `rankFreeze`、`select`、`selectExpanded` 通过文本参数传十进制版本号，旧版空文本调用仍然有效。

Swift 的 `didApply(_:accepted:eventID:)` 和 Android 的 `didApply(json, accepted) { eventID }` 只接受实际编辑帧的反馈。编辑器拒绝写入时，传 `false` 发送 `rejectLearning`，该次学习请求随后不能再被确认。输入框变更会使未确认的学习失效。私密会话没有反馈请求。

选词结果中有 `learningRevision` 且输入框写入成功时，Swift 传入该帧调用 `acknowledge(_:eventID:)`。Android 用 `call("acknowledge", 0, "$learningRevision:$eventID")`。每次确认分配一个持久唯一的非零 UInt64 编号，重试沿用原编号。确认前不落盘，旧输入框、过期版本和重复确认都不会重复写入。`restore` 撤销此次选词时也撤销对应的学习增量。`candidateActions` 对学习过的候选返回 `forget`，`forgetCandidate` 接收同一索引与面板来源，只移除此读音下的学习记录，保留登记词和基础词库。

### 设置备份

`settingsArchive` 使用与 Swift `KeyboardSettingsBackup.Archive` 一致的版本 1 外层 JSON，`settings` 是 Base64 编码的二进制属性列表。通过 [共享字段清单](host/backup_keys.hpp) 筛选设置。`vime.keyLayout` 按 JSON 数据块存储。学习记录、触点统计和剪贴板不随备份转移。Android 独有的应用语言和键盘顶角由客户端在外层写入。Apple 自定义键盘定义的二进制数据不在 Android 还原。

| 指令值 | 行为 |
| --- | --- |
| 0 | 把设置和两份登记词典写成备份，省略空词典 |
| 1 | 解析共享设置与应恢复默认值的键，校验词典，不改写个人库 |
| 2 | 在一次加锁事务内合并中日词典，保留原有词条和学习记录 |

文件上限 8 MiB。回归覆盖 Foundation 写出的备份、非 BMP 字符、默认值与显式值冲突、损坏的第二份词典、循环引用和重复合并。Android 的 `PortableSettings` 负责检查设置值范围并应用本地偏好。

### Android 用户词典

设置页使用 `dictionary`，`lang` 为 `zh` 或 `ja`。`list` 返回版本 1 的 JSON 词典，`save` 用完整 `archive` 字符串替换该语言的登记词。中文拼音拆成至多 16 个音节，生成全拼与首字母索引。日语读音接受罗马字、平假名和片假名，支持 `word` 与 `shortcut`。每种语言最多 1,024 项、1 MiB。已有词条的 UUID 随登记词保存，缺少标识的文本条目才按内容生成 UUID。个人库读取 VUSR1 和 VUSR2，存在显式标识时写入 VUSR2，回退导出也会保留这些标识。

`import` 合并 Vime JSON 或制表符文本。支持 UTF-8 和带字节序标记的 UTF-16。`export` 输出 JSON、中文文本或 Mozc 文本。`importScel` 将细胞词库写入中文学习记录，最多读取 32 MiB、五万条。只接受客户端缓存目录内约定前缀的临时文件。文件解析完整后再加锁合并，失败时保留原库。日语文本没有字节序标记且无法按 UTF-8 解码时尝试 Shift_JIS。macOS 文本替换词典支持二进制和 XML 属性列表，读取数组各项中的 `shortcut` 作为读音、`phrase` 作为表记。缺失字段或非法读音计入跳过数。XML 使用 Android 的流式解析器，禁用文档类型处理，不加载外部资源。词典导入上限为 4 MiB。

### Android 学习记录

应用设置页调用 `NativeEngine.call("learned", 0, request)`。`request` 是含 `op`、`lang` 的 JSON 字符串。`summary/all` 只返回数量与模型状态，不含词条正文。当前原生宿主默认关闭在线重排，离线评分器的测试状态不计入这里的模型就绪状态。

- `list`、`export` 和 `forget` 支持 `zh`、`ja`、`ko`。同一词与读音按语言聚合，删除时传回列表中的 `text` 和 `reading`。移除已经不存在的词会返回错误。
- `import/zh` 的 `data` 是 Base64 编码的 UTF-8 制表符文件，解码后上限 4 MiB。列依次为词、拼音、次数。用当前全拼词库拆分连写拼音，次数取已有值与导入值的较大者。重复导入不会叠加频率。
- `clear` 可指定语言，`all` 同时清除触点校准。登记词、快捷短语和已经处理过的确认编号保留。打开私密输入框期间拒绝学习记录管理请求。

### 候选面板和日语文节

- `expandedCandidates` 接收请求条数（1 至 512），返回 `candidates`、`revision` 和 `range`。`selectExpanded` 只能选择上次返回的列表内的项。关闭时发送 `setExpanded(0)`。输入变化或列表已关闭时，旧索引返回 `VIME_STALE`，不会产生编辑。
- 中文长按候选时调用 `candidateActions`，传候选索引和来源（普通候选传空串，展开面板传 `expanded`）。当候选覆盖全部输入且包含 2 至 8 个汉字时，`characters` 列出可单独上屏的字。`chooseCharacter` 传同一候选索引，文本参数用从零开始的字序号，例如 `1` 或 `expanded:1`。支持版本号的调用方同时传原帧的 `revision`。
- 日语 `adjustRange(-1)` 首次优先定位首个词，再次按可切分的假名边界缩短。`+1` 延长，`0` 恢复整句。`range` 用 `｜` 标出转换边界，例如 `かな｜へんかん`。预览只替换前段，未转换部分仍保留在输入中。
- `emojiSearch` 接收最多 64 个字符，返回 `reading` 和 `results`。查询不会改变组合、光标或候选版本。

### 选区再转换和滑行操作

在允许读取选区的普通输入框中，`selectionReading` 的参数 0 只查读音。用户确认且选区仍相同后传 1 开始再转换。Swift 直接传选中文字。Android 传入包含 `text` 的 JSON，`hanReading` 和 `kanaReading` 保持现有纯文本返回格式。私密输入、组合期间或无法解析的选区不启动转换。`restoreSelection` 仅接受本次转换保存的原文，键入或退格后过期。日语读音反查保留词尾类别，计算相邻词及句子边界的连接代价。

日语刚上屏的词可通过 `reconvertCommit` 重新打开。先用 `setLeftContext` 或 Android `observeDocument` 更新光标左侧文本，末尾与最近上屏文字匹配才允许撤回。`observeDocument` 目前只校验左侧上下文。Android `glide` 读取 `keys`、`size` 和 `points`，以 Q 键中心为原点分别按键宽和键高归一化，最多返回五个英文词。滑行查询不会改变当前输入。

### 韩语天地人与英文单词

`cheonjiin` 接收韩语按键的第一个辅音或元音笔画。宿主用单调时钟判断连续点击是否在一秒内。`cheonjiinNext` 结束连按，在空闲时返回右移一格。`cheonjiinPunctuation` 首次提交当前输入并插入句点，连续点击依次用逗号、问号、感叹号、句点替换。输入框或光标上下文变化时应通知宿主，避免替换无关字符。

`englishWord` 查询独立于当前输入，返回最多三个按词频排序的前缀补全、两个完整英文关键词对应的表情，以及可选的 `contraction`。`Dont` 和 `DONT` 分别修正为 `Don't` 和 `DON'T`，`cant` 保留原样。Swift 可直接读帧中的 `contraction`。Android 的 `NativeEngine.call("contraction", 0, word)` 直接返回替换字符串，无需替换时返回空串。

### iOS 标记文本测试

[UIKit 测试应用](tests/ios/HostProbe.swift) 使用指定 Vime 提交中的 `KeyboardHostConnection`、`KeyboardPreedit` 和编辑类型。将新引擎返回的编辑与选区应用到 `UITextView`，逐步核对文字、标记状态与 UTF-16 选区。构建使用 arm64 模拟器库和临时签名，在新目录保留客户端版本及链接清单。

```sh
revision=f68fa7c19c156e57dcbf23a365acacce2059fe9a
bash Native/tests/ios/build.sh "$VIME_IOS" "$revision" "$dir/sim" "$dir/all.vdict" "$dir/uikit"
bash Native/tests/ios/run.sh "$dir/uikit"
simlease history --agent vime-native-host --limit 2
```

运行脚本通过 `simlease` 租用模拟器。仅安装本次随机包名的应用，分别在首次启动和重启后验证中文中间编辑、双拼、九宫格、日语分段上屏、韩语退格、英文直输及多次切换输入框。退出时卸载应用并归还设备。输入框与引擎在同一进程，键盘扩展与其他应用之间的远程代理时序仍需单独验证。

### iOS 键盘会话

`VimeCore` 在 Apple 平台链接 `VimeNative`，用 [NativeInputSession](../Sources/VimeCore/Native/NativeInputSession.swift) 实现键盘的 `KeyboardInputSession`。一个键盘进程建一个 [NativeEngine](../Sources/VimeCore/Native/NativeEngine.swift)，持有词库、个人库和宿主；每种输入语言各建一个会话，轮流使用这个宿主，切到哪个会话就由它重新设定语言、布局和偏好。

- 每条命令返回一帧，会话保存最新一帧并据此回答预编辑、候选、键帽和标点，候选随命令同步发布。候选令牌带列表代次，展开面板另有代次，旧列表的触摸不产生编辑。
- 选词帧带 `learningRevision` 时，键盘应用编辑后调用 `finishLearningFeedback`：输入框左侧以上屏文字结尾才确认学习，否则发送拒绝。确认编号默认存在 App Group 的 `vime.native.learningEventID`。私密输入框把 `allowsLearning` 设为 `false`，宿主既不学习也不给联想。没有个人库时只是不确认学习，联想照常。
- 模型重排沿用键盘自带的中文、日语模型：中文由 `setChineseLanguageModel` 开关，日语跟随 `updateIntelligence` 的排序模式，形码和粤拼不重排。每次按键后在模型队列打分，300 毫秒内返回且期间没有新按键才重排。顺序按旧会话的规则定：词典顺序作先验，每下移一位扣 `placePenalty` 对数概率（中文 1.0，日语 0.05）。结果以整级代价调整交给宿主，避开词典代价与 256 倍模型分的量纲差。重排前列表上的点击按文字映射到新位置。
- 天地人用 `typeCheonjiin`、`endCheonjiinCycle` 和 `typeCheonjiinPunctuation`。日语 `togglePrimaryVariant` 切换片假名模式：预编辑、首选和回车都是片假名。假名键盘的连按、浊音和小写经 `replaceLastKana` 交给宿主的 `replaceLastKana` 命令重建读音。
- 系统文本替换与联系人沿用键盘已经填好的 `ChineseSystemLexicon` 和 `JapaneseSystemShortcuts`：它们变化后，下一条命令前由 `NativeEngine` 以 `systemLexicon` 交给宿主，只存内存。中文全拼和双拼按整段拼音匹配，替换排最前，联系人排在前两个词之后；日语按整段假名匹配。
- 与旧会话一致的几处行为：全拼预编辑在音节间显示 U+2006 间隔，由 `vime_syllable_breaks` 按首选读音对齐按键，宿主帧的 `preedit` 与 `caret` 计入间隔，`moveCaret` 的偏移同样计入；`vime_preedit()` 仍只含字母。罗马字退格删掉最后一个显示的假名（きょ→き、って→っ），未成假名的字母逐个删；转换中退格先回到读音。中文拼写纠错常开，`correctionSpellingHints` 只决定是否在候选上显示纠正后的拼音。至少 4 个字母、首选读不通或只能靠简拼读通时才纠错，纠错默认排在首选之后；首选需要在句中截短音节（`beiwozhaodoa` 里把 `d` 读作“到”）时，最好的纠错排第一。整句纠错把差一处的完整音节拼法整句解码，最多 8 个。组合中的阿拉伯数字接在拼音后。
- 同样对齐旧会话的还有：全拼里大写字母开头的词原样留在句中（`woyongGPT` → 我用GPT），回车按键入的大小写上屏；九宫格回车上屏显示的拼音；日语缩短转换范围后回车只上屏该段，实时转换时首次空格选该段首选；分段选词后，剩余输入的日期、系统词典、表情和以词定字照常出现，选中后保留已选部分，注册词和快捷词同样保留；重新转换后编辑读音，“原文”在组字结束前一直可用；全拼重新转换在 a/e/o 开头的音节前补隔音符（西安 → `xi'an`）；假名键盘 ↶ 之后同键继续轮换，无轮换且未组字时 → 右移光标。
- 选区再转换需要设置 `selectedTextProvider`。宿主按表记反查读音，任何中文布局都不必切回全拼；未设置时日语和全拼改为键入读音。
- 中文开启模型时，上屏后由 `ChineseModelSuggestions` 重排词典联想并补上模型自己的下一词，0.12 秒内返回且期间没有新命令才以 `setSuggestions` 替换列表。

```sh
VIME_TEST_PACK=/path/to/all.vdict swift test --disable-automatic-resolution --filter NativeInputSessionTests
```

[NativeParityTests](../Tests/VimeCoreTests/NativeParityTests.swift) 把同一串按键分别交给旧会话和原生会话，逐步比较上屏文字、预编辑与首选。另需 `VIME_RIME_DATA` 指向客户端的 `RimeData.bundle`，`VIME_AZOOKEY_BUNDLE` 指向构建出的 azooKey 词典包。设 `VIME_MODEL_BUNDLE` 为构建出的 `VimeKeyboard.appex` 时，两边同时开启模型重排再比一轮。`VIME_PARITY_REPORT` 指定报告路径前缀，`VIME_PARITY_STRICT=1` 时有差异即失败。

### Android 键盘控制器仪器测试

[构建脚本](tests/android/build.sh) 从指定的 Vime-Android 提交导出应用源码到全新临时目录，使用该版本的 `KeyboardController`、`NativeEngine`、`EngineData` 和 Android `EditText`。不改客户端工作区。默认包名为 `com.voltline.vime.nativeprobe`，只能在指定的空闲 Android 模拟器测试。脚本要求 Gradle 离线缓存、arm64-v8a、`ANDROID_HOME`、`ANDROID_NDK_HOME`、`adb` 和 `aapt`。使用上一节启用 JNI 与共享 C++ 运行时的构建目录。

```sh
revision=d6b860401106053c368961e8a413146a09b1fd4b
bash Native/tests/android/build.sh "$VIME_ANDROID" "$revision" "$dir/android" "$dir/all.vdict" "$dir/probe"
ANDROID_SERIAL=emulator-5556 bash Native/tests/android/run.sh "$dir/probe"
```

要运行原版 Android 回归套件，在 `build.sh` 和 `run.sh` 的第一个参数位置都加上 `--parity`。构建脚本从同一提交导出完整的 `app/src/androidTest`，使用客户端的 `-PparityDevice=true` 和 `com.voltline.vime.parity` 包名。只有设备上没有同名包时才会安装。首次运行失败时保留日志并直接退出。该套件会重置测试包内的数据。

测试后台排序时，使用启用 `VIME_MODEL` 的构建目录，并在 `build.sh` 的第五个参数后追加模型目录。脚本从词库所在目录和模型目录依次寻找外来语表、日语同形词注释、学习排除表、中日韩联想过滤表和拆字表。这些文件和模型一起参与版本计算。测试覆盖自动与手动评分两种模式，检查同一版本重复请求、密码框取消、主线程回调与 JNI 重入。手动测试的五秒预算包含模型首次载入时间。

构建后核对 APK 内词库 SHA-256、资源版本、JNI 导出和引擎动态库依赖。测试包使用调试签名，仅用于仪器回归。运行时保留当前系统输入法，分别在首次安装和重启进程后测试。退出时卸载本次安装的两个测试包。用例包括前置补充平面字符的中文光标编辑、分段选词、九宫格、双拼、日语、韩语、英文、密码输入和连续切换输入框。JNI 也兼容控制器在 `startInput` 前声明下一输入框隐私状态的顺序。隔离测试另用真实输入连接验证带版本的选词与学习反馈。原版控制器仍需在正式接入时调用这些接口。仪器测试不覆盖正式包升级与回退。

## 平台验证

以下示例从仓库根目录运行，使用相同的小词表。Swift 和 Kotlin 两个程序均校验中文和日语选词，预期输出为 `你 hao` 与 `仮名 へんかん`。

### Swift / Apple

```sh
xcrun swiftc -I Native/include Native/examples/swift/main.swift .build/native/libvime.a -lc++ -o .build/native/swift-demo
.build/native/swift-demo .build/native/demo.vdict

cmake -S Native -B .build/native-ios -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT=iphoneos -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=18.0 -DVIME_HOST_TOOLS=OFF
cmake --build .build/native-ios
```

### Kotlin / JNI

桌面示例需要 JDK、`JAVA_HOME` 和 Kotlin 编译器。[示例桥接](examples/kotlin/bridge.cpp) 通过 UTF-8 字节数组传递输入和结果，每次调用创建临时会话。真实客户端应在输入框生命周期内复用会话。

```sh
cmake -S Native -B .build/native -DVIME_JNI=ON
cmake --build .build/native
kotlinc Native/examples/kotlin/Demo.kt -include-runtime -d .build/native/demo.jar
java -Xcheck:jni -Djava.library.path=.build/native -cp .build/native/demo.jar vime.Demo .build/native/demo.vdict
```

Android 使用 NDK 交叉编译，词典由主机工具事先生成。

```sh
cmake -S Native -B .build/native-android -DCMAKE_TOOLCHAIN_FILE="$ANDROID_NDK_HOME/build/cmake/android.toolchain.cmake" -DANDROID_ABI=arm64-v8a -DANDROID_PLATFORM=android-28 -DVIME_JNI=ON -DVIME_HOST_TOOLS=OFF
cmake --build .build/native-android
```

## 验证范围

[会话测试](tests/session.cpp) 按每一步输入和退格与小词表穷举结果比对，另测分段选择、失效令牌、词典截断、位翻转和非法编码。[编译器测试](tests/compiler.cmake) 核对确定性、去重和错误输入。[基准程序](tools/bench.cpp) 预热 100 轮，再统计 1,000 轮逐键追加、候选计数与首次候选读取的 p50、p95、p99。单位为微秒，不含装载、跨语言调用、宿主绘制或模型耗时。

[增量对照](tests/incremental.cpp) 在每次按键和退格后建立新会话，对照预编辑、实时预览、光标、原始键、音节列表、候选次序、读音、代价、标志和消费范围。韩语退格可能删除一组连按或保留已经提交的音节，因此按完整输入和删除次数重放。英语同时核对每次写入与删除的文档内容。中文八种布局各执行选词、撤销、再转换和再次选词，九宫格另测 128 键连续输入与删除。

```sh
.build/native/vime-incremental-tests /path/to/all.vdict Native/evaluation/quality.tsv
```

默认 demo.vdict 是手工构造的功能样例。真机模型预算、异步编辑批次及正式客户端迁移仍在[后续计划](../Docs/Rewrite.md)中。

## 与 Swift 接入分支并行开发

Android 的 Swift 接入试验会对整个引擎目录计算指纹，新增的 C++ 文件也会计入。验证旧接入时可以继续使用独立的 `dev` 检出，或在本分支提交后从仓库根目录导出仅含原 Swift 包及其依赖的副本。

```sh
engine_path="$(mktemp -d)"
git archive HEAD -- . ':!Native' | tar -x -C "$engine_path"
export VIME_ENGINE_PATH="$engine_path"
```

这样可以沿用原有 Swift 源码锁。C++ 原型通过独立的 CMake 目标和 CTest 验证。
