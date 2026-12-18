<div align="center">

<img src="site/static/logo.svg" width="128" height="128" alt="Vime">

# Vime

**简体中文** | [繁體中文](Docs/i18n/README.zh-Hant.md) | [English](Docs/i18n/README.en.md) | [日本語](Docs/i18n/README.ja.md) | [한국어](Docs/i18n/README.ko.md)

<a href="https://apps.apple.com/cn/app/id6819158776"><img src="https://toolbox.marketingtools.apple.com/api/v2/badges/download-on-the-app-store/black/zh-cn" width="110" alt="在 App Store 下载"></a>

[![TestFlight](https://img.shields.io/badge/TestFlight-%E5%8A%A0%E5%85%A5%E6%B5%8B%E8%AF%95-0D96F6?logo=apple&logoColor=white)](https://testflight.apple.com/join/uqGa97xg) [![App Store](https://img.shields.io/itunes/v/6819158776?label=App%20Store)](https://apps.apple.com/cn/app/id6819158776) ![Platform](https://img.shields.io/badge/platform-iOS%2018%2B-blue) ![Swift](https://img.shields.io/badge/Swift-UIKit%20%2B%20SwiftUI-orange) ![License](https://img.shields.io/badge/license-GPL--3.0--or--later-green)

</div>

Vime 是一款完全离线的 iPhone 和 iPad 多语言输入法，可以输入日语、中文、韩语和英文。日语支持罗马字 QWERTY 和假名九宫格两种布局，平假名、片假名和英文可以随时切换；中文支持全拼、双拼、九宫格、五笔、注音、仓颉、速成和粤拼，简体繁体都能输出；韩语支持两套式和天地人键盘；假名汉字转换基于 [azooKey](https://github.com/azooKey/AzooKeyKanaKanjiConverter) 词典引擎，中文输入基于 [librime](https://github.com/rime/librime)。日语和中文各有一个设备上的小型 Core ML 语言模型，结合上文为候选重新排序，并在确认文字后给出下一词联想。转换、纠错、学习和联想都在本机完成，输入内容不会上传。

主 App 负责启用引导、试打练习、外观定制和各项设置；系统键盘扩展可在任何支持第三方键盘的 App 中使用。

## 亮点

### 输入

- **两种日语布局**：罗马字全键盘；或假名九宫格，点按输入あ段、上下左右滑动输入其他段，连续点按同一键依次切换（トグル入力）。九宫格带 `↶` 回退、`゛゜小` 修饰和 `→` 结束连打键，「確定」占两行高度，更好按。
- **即时假名草稿**：输入时立即显示假名，未凑成假名的辅音保留为罗马字；转换和预测在后台更新，不打断输入。
- **英文直输**与日英一键切换，候选栏提供单词补全；可开启滑行输入，划过字母即可打出单词。自动大写和连按两下空格输入句号可在设置中开启。数字页可选九宫格或全键盘。
- **韩语输入**：两套式或天地人十键，支持词级补全、助词补全、下一词联想、字母级纠错与本机词频学习，并与日、中、英在同一键盘内切换。
- **iPad 原生布局**：iPad 上使用接近系统键盘的全尺寸布局，13 英寸带数字行。

### 转换与候选

- **整句与分段转换**：展开候选后用 `−` / `+` 调整前段范围，确认前段后继续转换后段，正文只写入已确认的部分。
- **实时转换**（ライブ変換，默认关闭）：输入时直接显示转换结果，不用按空格；空格切换到下一个候选（次候補），回车会等结果出来再确认。可在设置或键盘快捷设置中开关。
- **智能排序**：azooKey 生成候选，再由本地语言模型（INT8、仅 CPU）结合上文重新打分；也可改用纯词典排序。
- **下一词联想**：确认文字后，空闲的候选栏会显示后续词，点击即可接着输入。
- **片假名与英文互转**：片假名外来语的候选会给出英文原词，输入英文也能转换成片假名。
- **纠错候选**：邻键误触、近音和有限的多音错误以候选形式出现，只有你选中时才会采用。
- **日语中用拼音查词**（中日混输）：日语模式下按汉语拼音也能找到日语汉字词，例如 `jiancha` → 検察，拼音和罗马字也可以混着打；候选上方会标注假名读音。意思与中文不同的词（如 手紙）会注明它在日语里的意思，并在后面给出中文意思对应的日语词。可在设置中关闭。

### 中文输入

- **拼音输入**：全拼、双拼（小鹤、自然码、微软、搜狗、智能 ABC、拼音加加）和九宫格，支持整句输入、只打声母的简拼和未打完音节的补全。
- **五笔**：五笔字型 86 版，默认简体；先打 z 再打拼音可以反查不会拆的字，候选旁显示五笔编码。
- **注音、仓颉和速成**：注音用大千排列，仓颉为第五代，速成取仓颉首尾两码，默认输出繁体。
- **粤拼**：在全键盘上输入香港繁体粤语，声调可打可不打。
- **重新转换**：选中一段中文（最多 30 字）即可重新选字，也能一键恢复原文。
- **中文智能排序**：本地中文模型（INT8、仅 CPU）结合上文重排候选，从 Rime 给出的多个整句中挑出最通顺的几句，长句里还会替换不通顺的词；可在设置中关闭。
- **拼音纠错**：邻键误触、字母顺序打反、漏打或多打一个字母都能找到想要的词；跨音节的错误和整句里打错的拼音，停顿片刻后会给出改写后的候选。
- **模糊音**：平翘舌、前后鼻音，以及 n/l、f/h、r/l 可分别开启。
- **中英混输**：同一串输入里可以直接打英文单词；大写字母开头的词（如 Vime、GPT）按原样留在句子里。
- **简繁切换**：点工具栏上的「简 / 繁」按钮即可切换，简繁转换由 OpenCC 完成。拼音和五笔共用一份选择，注音、仓颉和速成共用另一份，后者默认繁体。
- **本机学习**：选过的词会排得更靠前；上屏后马上按退格删掉，这次的学习也会一并撤销。学到的词可以逐条查看和删除、以 Rime 文本导入导出，也可以一键清空。
- 词库由多个开源词表和词频数据生成，并补充了较新的品牌、网络用语和游戏名词，来源见第三方声明。

### 效率工具

- **用户词典与短语快捷输入**：日语和中文各一本，各最多 1,024 条。日语词典可导入 Google 日本語入力、Microsoft IME、ATOK 与 macOS 的用户词典，以 JSON 或 Google 日本語入力 文本导出；中文词典以 JSON 或文本导入导出，也能导入 .scel 细胞词库。iOS 的文本替换也能直接使用。
- **剪贴板建议**（默认关闭）：新复制的文字会出现在候选栏；另保留最近 24 小时的历史，只存在本机。
- **文本编辑面板**：从快捷设置打开，用方向键、跳词和行首行尾移动光标，复制、剪切、粘贴，或把选中的文字转换成繁简、全半角、大小写和假名等写法。
- **数字页计算**：输入 `1+1` 时候选给出 `2` 和 `1+1=2`。
- **符号面板**：分类符号、Emoji 和颜文字；竖屏时 ABC、面板切换、搜索和退格都在底栏，符号按页排列，第一页是当前输入语言的常用符号。数字页左侧栏的符号可以自定义。

### 个性化

- **自定义键盘**：在 iPhone 上自己排布按键，加入语言切换，也能导出分享给别人。
- 内置多种外观，可自建皮肤：背景、按键图片和配色均可设置，以 `.vimeskin` 文件导入导出，也能直接分享给别人，导入前先预览。
- **字体**：按键和候选栏可分别选用 iOS 自带字体或导入的字体。
- 键盘高度可拖动调节；按键声音可选系统音或五种音色，振动有六种手感，强度连续可调；按键预览的停留时间可在 0–500 毫秒之间调节。
- **无障碍**：支持 VoiceOver（九宫格滑动和上滑符号可通过自定操作输入）、最大辅助功能字号、粗体文本和增强对比度。

### 主 App

- **四步首启引导**：选择输入语言、添加键盘、开启完全访问，再用 Vime 打出第一句。
- **跟打练习**：跟随输入语言提供日语、中文或韩语例句，打对的部分逐字标蓝。
- 界面支持简体中文、繁體中文、日本語、English 和 한국어。

## 安装与启用

可以直接[从 App Store 下载](https://apps.apple.com/cn/app/id6819158776)。以下是从源码构建的步骤。

需要 iOS 18 或更高版本，以及支持当前 SDK 的 Xcode。

1. 用 Xcode 打开 [Vime.xcodeproj](Vime.xcodeproj)，选择 `Vime` scheme。首次构建会解析固定版本的 SwiftPM 依赖，模型和分词器资源已包含在仓库中。
2. 安装到真机前，为主 App 和 `VimeKeyboard` 扩展配置签名，两者须使用相同的 App Group（当前为 `group.com.Voltline.Vime`）。详见 [开发与验证](Docs/Development.md)。
3. 运行主 App，按首页引导操作；也可以手动在「设置 → 通用 → 键盘 → 键盘 → 添加新键盘」中添加 Vime。
4. 在任意输入框长按地球键，选择「Vime」。

基本的离线输入不需要「允许完全访问」。按键声音和振动、App 与键盘共享设置、自定义皮肤和导入的字体、用户词典同步以及剪贴板建议需要开启完全访问。修改设置后，切换到其他键盘再切回来，扩展就会重新读取设置。

## 常用操作

| 操作 | 行为 |
| --- | --- |
| 输入罗马字 | 即时显示假名，未完成的辅音保持罗马字 |
| 九宫格点按 / 滑动 | 点按输入あ段，上下左右滑动输入其他段；连续点按同一键依次切换 |
| `↶` / `゛゜小` / `→` | 退回连打的上一个字 / 切换浊音、半浊音和小写 / 结束连打，用同一键输入新字 |
| 空格 | 开始转换，再按切换到下一个候选；没有输入中的文字时输入空格，日语模式可在设置中选半角或全角，Shift + 空格输入另一种 |
| 点击候选 | 确认该候选；分段时后段继续保持转换状态 |
| 展开候选 → `−` / `+` / `整句` | 调整前段范围或恢复整句，滚动查看更多候选 |
| 回车 / 確定 | 确认已选候选或当前假名；没有输入中的文字时执行宿主 App 的回车动作 |
| 退格 / 长按退格 | 删除一个字符 / 连续删除 |
| `あ` / `ア`、日英键 | 切换平片假名，或切换日英输入 |
| 上滑语言键 | 在已启用的语言之间切换 |
| `简` / `繁` | 中文模式下切换简体和繁体 |
| 字母上滑、横滑按键区、长按空格拖动 | 输入符号、移动光标 |
| 数字键、表情键 | 打开数字页、分类符号或 Emoji 面板 |
| 左上角 Vime 标志 | 快捷设置：剪贴板历史、声音与振动、数字布局、实时转换、单手模式、输入语言 |

候选质量受词典、上下文和查询时间预算影响，不保证每个词或每种误输入都能得到理想结果。目前没有 macOS 版。

## 隐私

- 转换、纠错、排序、联想和学习都在设备上完成，没有网络请求，不上传输入内容或剪贴板。
- 学习数据、用户词典和皮肤保存在 App Group 共享容器中；剪贴板历史不纳入系统备份。
- 完整说明见 [隐私政策](Docs/Guides/Privacy.md)（另有 [繁體中文](Docs/Guides/Privacy.zh-Hant.md)、[日本語](Docs/Guides/Privacy.ja.md)、[English](Docs/Guides/Privacy.en.md)、[한국어](Docs/Guides/Privacy.ko.md)）。

## 项目结构

| 目录 | 内容 |
| --- | --- |
| `Vime/` | 主 App（SwiftUI）：首页、引导、定制、设置和关于 |
| `Keyboard/` | 键盘扩展入口 `KeyboardViewController` |
| `Shared/` | 键盘 UI、系统适配和宿主资源 |
| `Packages/VimeEngine/` | 输入会话、候选、语言模型与共用设置 |
| `Tests/` | 引擎、候选、会话、UI 组件和扩展的 XCTest |
| `Packages/VimeEngine/Dependencies/` | 内置的 SentencePiece 分词器，以及中文输入用的 librime（`VimeRime`） |
| `Scripts/` | 资源生成、模型和 App 资源校验、可复现测试脚本 |
| `Docs/` | 使用指南、开发流程和架构文档 |

## 开发

Xcode 通过 SwiftPM 自动获取固定版本的 [Vime-Engine](https://github.com/Voltline/Vime-Engine)。仅在重建词典等资源时运行 `Scripts/prepare_engine.sh` 准备相邻源码。

```bash
python3 Scripts/validate_model_resources.py
```

```bash
python3 Scripts/validate_app_resources.py
```

前者校验模型 manifest、分词器和 SHA256，后者校验许可声明、隐私政策和本地化目录是否完整。界面文字统一放在 `Shared/Resources/Localizable.xcstrings`，新增文字需要补全五种语言。完整测试流程（`Scripts/verify_review.sh`）、真实键盘扩展的验证方法和排查办法见 [开发与验证](Docs/Development.md)。

## 文档

- [文档索引](Docs/README.md)
- 使用：[App 设置](Docs/Guides/AppSettings.md) · [自定义皮肤](Docs/Guides/CustomSkins.md) · [用户词典](Docs/Guides/UserDictionary.md) · [无障碍](Docs/Guides/Accessibility.md)
- 开发：[项目目录](Docs/ProjectLayout.md) · [开发与验证](Docs/Development.md) · [端侧语言模型](Docs/Models/OnDeviceModels.md)
- 架构：[输入与宿主](Docs/Architecture/InputPipeline.md) · [候选与联想](Docs/Architecture/Candidates.md) · [学习与个性化](Docs/Architecture/Personalization.md) · [输入后端接口](Docs/Architecture/InputBackends.md) · [表情显示](Docs/Architecture/EmojiRendering.md)

## 许可与致谢

Vime 以 [GPL-3.0-or-later](LICENSE) 许可发布，并依 GPLv3 第 7 条附加一项额外许可，允许在 App Store 等应用商店分发，条件是同时提供对应源代码，见 [LICENSE-EXCEPTION](LICENSE-EXCEPTION)。2026-10-22 之前的版本仍以 GPL-2.0-only 发布。随附的 [VimeML](https://github.com/Voltline/VimeML) 日语模型采用相同许可，训练语料的署名见第三方声明。假名汉字转换使用 [AzooKeyKanaKanjiConverter](https://github.com/azooKey/AzooKeyKanaKanjiConverter)，分词使用 [SentencePiece](https://github.com/google/sentencepiece)。中文输入使用 [librime](https://github.com/rime/librime) 和 [OpenCC](https://github.com/BYVoid/OpenCC)，拼音词库含 CC BY-SA 4.0 数据，并以同一许可分发。第三方代码与数据的许可、致谢和来源见 [ThirdPartyNotices.txt](Shared/Resources/ThirdPartyNotices.txt)、[SentencePiece LICENSE](Packages/VimeEngine/Dependencies/VimeSentencePiece/LICENSE) 和 [语言资源来源清单](Shared/Resources/LanguageResourceSources.json)，App 内「设置 → 关于 Vime → 开源组件与许可」也可查看完整原文。
