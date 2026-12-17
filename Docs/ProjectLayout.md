# 项目目录

Vime 使用一个 Xcode 工程构建 iOS 主 App 和系统键盘扩展，共享 Swift 代码按职责组织。

| 路径 | 职责 |
| --- | --- |
| `Vime/App` | 三 Tab 路由、临时编辑、外部文件导入、快捷指令及界面设计常量 |
| `Vime/Home` | 使用系统键盘的试打首页与启用指南 |
| `Vime/About` | 关于、隐私政策、开源许可目录和详情 |
| `Vime/Resources` | App 专用的隐私政策及分组件许可原文 |
| `Vime/Settings` | 设置、皮肤、字体、高度、键位、用户词典、学到的词、剪贴板固定条目和设置备份 |
| `Vime/Tips` | 赞助开发（App 内购买） |
| `Vime/Testing` | 使用系统键盘的试打与扩展诊断页面 |
| `Keyboard` | 系统键盘扩展入口及宿主接入 |
| `Packages/VimeEngine/Sources/VimeCore/Input` | 会话协议、日语组合状态、罗马音、分段边界、重新转换、句读点、英文缩写与变音字母，以及 `Glide` 下的英文滑行输入 |
| `Packages/VimeEngine/Sources/VimeCore/Chinese` | 中文会话（Rime）、双拼、五笔、注音、仓颉、速成和粤拼、中文模型排序、整句生成、联想、重新转换及 .scel 词库导入 |
| `Packages/VimeEngine/Sources/VimeCore/Korean` | 韩语两套式与天地人组字、词库、纠错和本机学习 |
| `Packages/VimeEngine/Sources/VimeCore/Host` | preedit、marked text、提交回执，以及文本编辑面板的移动和选中文字转换 |
| `Packages/VimeEngine/Sources/VimeCore/Candidates` | 候选快照及 UI 展示数据；实现按职责分目录 |
| `Packages/VimeEngine/Sources/VimeCore/Models` | Core ML 与 SentencePiece 封装 |
| `Packages/VimeEngine/Sources/VimeCore/Preferences` | App Group 设置、自定义键位和存档格式 |
| `Shared/Input`、`Shared/Host`、`Shared/Preferences`、`Shared/Diagnostics` | 剪贴板、光标导航、皮肤、字体和触摸诊断 |
| `Packages/VimeEngine/Sources/VimeCore/UI` | 键位纠偏、布局、Emoji 与符号目录 |
| `Shared/UI` | 共享界面组件，按键盘、按键、候选、符号、外观和控件分类 |
| `Packages/VimeEngine/Sources/VimeCore/Diagnostics` | 可选性能测量、评测和扩展审计 |
| `Shared/Resources` | 模型、分词器、词库、表情目录、隐私声明及第三方许可 |
| `Configuration` | App 信息、entitlements 与模型资源输入清单 |
| `Packages/VimeEngine/Dependencies` | 本地 SentencePiece 包、librime 封装（`VimeRime`）及其许可 |
| `Scripts` | 资源生成、模型安装、校验及测试工具 |
| `ci_scripts` | Xcode Cloud 构建前脚本及加密保存的过滤词表 |
| `.github` | GitHub Actions 工作流及发布脚本 |
| `Tests/UIKit` | 引擎、会话、UI 组件测试和固定参考数据 |
| `Tests/ExtensionUI` | 真正系统键盘扩展的 UI 测试 |
| `Docs` | 公开使用、开发和架构文档 |
| `site` | 项目网站（GitHub Pages）的构建脚本、多语言文案和样式 |
| `Docs/internalDocs` | Git 忽略的本地计划、历史记录和验证产物 |

## 共享 UI

| 路径 | 职责 |
| --- | --- |
| `Shared/UI/Keyboard` | 键盘主视图、输入根视图及布局尺寸 |
| `Shared/UI/Keys` | 按键、触摸归属、手势、按住选项及删除提示 |
| `Shared/UI/Candidates` | 转换候选按钮及符号、计算快捷候选栏 |
| `Shared/UI/Symbols` | 符号、Emoji 和颜文字面板及目录模型 |
| `Shared/UI/Symbols/Emoji` | Emoji 可用性检测、字体位图解码和图片缓存 |
| `Shared/UI/Appearance` | 主题、皮肤文字、图标和 Logo 绘制 |
| `Shared/UI/Clipboard` | 候选栏行内剪贴板预览、一天历史与固定条目列表、清空操作 |
| `Shared/UI/Settings` | 键盘内快捷设置、分组控件与主题适配 |
| `Shared/UI/Controls` | 振动强度滑块及高度调节控件 |

## 候选处理

以下是日语候选链路；中文和韩语的候选处理在 `Packages/VimeEngine/Sources/VimeCore/Chinese` 与 `Packages/VimeEngine/Sources/VimeCore/Korean`。

| 路径 | 职责 |
| --- | --- |
| `Packages/VimeEngine/Sources/VimeCore/Candidates/Engine` | 转换引擎及串行后台 worker |
| `Packages/VimeEngine/Sources/VimeCore/Candidates/Ranking` | 候选竞争、重排、排序模式及联想排序 |
| `Packages/VimeEngine/Sources/VimeCore/Candidates/Learning` | 学习反馈、频次和用户偏好持久化 |
| `Packages/VimeEngine/Sources/VimeCore/Candidates/Correction` | 纠错变体与读音索引 |
| `Packages/VimeEngine/Sources/VimeCore/Candidates/Dictionary` | 表记资源、补充词库及用户词典 |

## 测试

`Tests/UIKit` 下的 Swift 文件分为 `App`、`Candidates`、`Chinese`、`Korean`、`Input`、`UI`、`Models`、`Diagnostics`、`Regression` 和 `Support`。跨模块的历史问题回归放在 `Regression`，测试辅助代码放在 `Support`。测试类名和 scheme 选择器保持稳定，可继续按类运行测试。

## 工程与资源

[Vime.xcodeproj](../Vime.xcodeproj) 使用 filesystem synchronized groups；target 包含关系及排除项以 [project.pbxproj](../Vime.xcodeproj/project.pbxproj) 为准。App 与扩展均导入 [VimeCore](../Packages/VimeEngine/README.md)。宿主 UI 仍由两个 target 编译。

模型、分词器、语言数据和测试参考文件保留原位置。运行时资源从 bundle 查找，调整目录或更换文件名必须同时核对资源清单和加载代码。当前模型交付文件已纳入版本控制，正常 checkout 不需要另行安装模型。

[LanguageResourceSources.json](../Shared/Resources/LanguageResourceSources.json) 记录表记偏好与补充词库的来源、许可及校验和。修改这些语言数据时使用 [build_language_resources.py](../Scripts/build_language_resources.py)，不要用运行日志代替可复现的数据输入。测试使用的 corpus 和模型参考输出保留在 `Tests/UIKit/Resources`，不归入本地验收产物。
