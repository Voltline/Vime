# 输入引擎独立计划

> 状态：计划，尚未开始。建议在 1.6 的自定义键盘完成后再动手，避免和大范围的键盘改动同时进行。

[Vime for Android](https://github.com/Voltline/Vime-Android) 与 iOS 版共用同一套输入引擎：`Shared/` 中不依赖 UIKit 的部分交叉编译成 `libVimeEngine.so`，经 JNI 供安卓键盘调用。本文记录目前的共享方式、它的问题，以及把引擎整理成独立 Swift 包、再拆成独立仓库的步骤。

## 现状

### 引擎的范围

| 目录 | 内容 | 依赖 |
| --- | --- | --- |
| `Shared/Candidates` | 候选池、统一排序、纠错、联想 | Foundation、azooKey |
| `Shared/Chinese` | 中文会话、Rime 封装、整句生成 | Foundation、CRime、CSentencePiece、Accelerate |
| `Shared/Korean` | 韩语组字、候选 | Foundation |
| `Shared/Models` | 端侧模型加载与推理 | CoreML、Accelerate |
| `Shared/Input` | 输入会话、组合状态、编辑命令 | Foundation（`KeyboardClipboard.swift` 用 UIKit） |
| `Shared/Preferences` | 设置、学习记录、用户词典的存储 | Foundation（皮肤与自定义字体用 UIKit） |
| `Shared/Host`、`Shared/Diagnostics` | 宿主文字读取、诊断 | 各有一个文件用 UIKit |
| `Shared/UI` | 键盘界面 | UIKit / SwiftUI；其中按键纠偏、表情目录等 7 个文件不依赖 UIKit，安卓也要用 |

除 Foundation 外，引擎用到的 Apple 框架只有 `os`、`Accelerate`、`CoreML`、`CryptoKit`、`CoreGraphics`、`Darwin`。外部依赖是 [Dependencies/VimeRime](../../Dependencies/VimeRime)（librime 及其数据，约 800 MB）、[Dependencies/VimeSentencePiece](../../Dependencies/VimeSentencePiece) 和 SwiftPM 引入的 AzooKeyKanaKanjiConverter（固定在一个提交）。词库与模型在 `Shared/Resources`（约 116 MB）。

### 两边如何使用

- **iOS**：Xcode 工程把 `Shared/` 的文件直接编进 App 和键盘扩展两个 target，没有包边界。VimeRime 和 VimeSentencePiece 是本地包，azooKey 按提交引用。
- **安卓**：Vime-Android 的 `engine/` 是一个 Swift 包，构建前由脚本从旁边的 Vime 目录复制源码和资源：
  - `sync_vime_shared.sh` 用 rsync 把 `Shared/` 的 `.swift` 文件复制到 `engine/Sources/VimeCore`（不入库），另外单独复制 `Shared/UI` 中的 7 个文件，并在 `Package.swift` 中排除用 UIKit 的 6 个文件。
  - `sync_vime_rime.sh` 复制 VimeRime 并打上两处安卓补丁（Boost 的 Linux 平台头文件、LevelDB 的 `HAVE_FULLFSYNC`）。
  - `sync_assets.sh` 复制 `Shared/Resources` 中的词库，并转换模型。
  - 安卓独有的部分在 Vime-Android 中：`AndroidShims`（代替上述 Apple 框架，`CoreML` 由 `VimeMLRuntime` 实现）、`VimeMLRuntime`（C++ INT8 推理）、`Platform/`（`EngineHost` 的 JSON 状态接口和 Foundation 补充）以及 `VimeEngineJNI`。

## 问题

- **版本不固定**：安卓用的是同步时旁边目录里恰好检出的代码，构建记录里只有同步时打印的提交号，无法从 Vime-Android 的某个提交还原出当时的引擎。
- **构建依赖目录布局**：必须把 Vime 放在 Vime-Android 旁边（或者使用 `../Vime-port`），安卓的 CI 和新机器都要先准备一份 Vime。
- **边界靠清单维护**：哪些文件属于引擎，写在同步脚本的复制清单和 `Package.swift` 的排除清单里。iOS 新增一个依赖 UIKit 的文件，或把引擎用到的代码移进 `Shared/UI`，安卓要等下次同步失败才发现。
- **依赖版本要手动对齐**：azooKey 的提交在 Xcode 工程和 `engine/Package.swift` 中各写一次。
- **适配改动跨仓库**：为安卓做的可移植性修改（`#if os(Android)`、资源包位置、平台判断）只能提交到 Vime，而它们服务的代码在 Vime-Android。

## 方案

分两步。第一步只在 Vime 仓库内整理，不改变 iOS 的开发流程；第二步等边界稳定后再拆出仓库。

### 第一步：仓库内的引擎包

1. 在 Vime 中新建本地 Swift 包 `Packages/VimeEngine`，把 `Shared/` 中不依赖 UIKit 的代码移进去，按现有目录分成几个 target（例如 `VimeCandidates`、`VimeChinese`、`VimeKorean`、`VimeModels`、`VimeSession`）。`Shared/UI` 中安卓要用的 7 个文件随之移入。
2. 依赖 UIKit 的 6 个文件留在 `Shared/`，或者拆成平台无关的部分（进包）与 UIKit 部分（留下）。
3. VimeRime、VimeSentencePiece 和 azooKey 改为 `Packages/VimeEngine/Package.swift` 的依赖，Xcode 工程只依赖 `VimeEngine` 一个包，azooKey 的提交只写一处。
4. iOS 的 App 和键盘扩展通过本地包引用引擎，调用处补上 `public`。这一步的大部分工作量在这里：引擎目前大量使用 `internal` 类型，加包边界时要定出对外接口。
5. Vime-Android 用 git submodule 引用 Vime，固定到一个提交；`sync_vime_shared.sh` 改为直接依赖 submodule 中的 `Packages/VimeEngine`，删除复制清单和排除清单。`AndroidShims`、`VimeMLRuntime` 和 JNI 暂时仍在 Vime-Android。

完成后，引擎的边界由编译器检查：包内代码引用 UIKit 会在 iOS 上直接编译失败。安卓每个提交都固定了引擎版本。

### 第二步：独立仓库 Vime-Engine

当第一步的接口稳定、跨平台改动不再频繁时：

1. 用 `git filter-repo` 把 `Packages/VimeEngine` 连同提交历史拆成 `Voltline/Vime-Engine`，许可与 Vime 相同（GPL-3.0-or-later）。
2. `AndroidShims`、`VimeMLRuntime`、`EngineHost` 与 C 接口从 Vime-Android 移入 Vime-Engine，按平台条件编译。JNI 仍留在 Vime-Android。
3. Vime-Engine 打版本标签，Release 附带预编译的 `libVimeEngine.so`（arm64-v8a）。Vime-Android 默认下载固定版本的 `.so`，不必每次自己编译引擎；需要改引擎时再从源码构建。
4. Vime 的 Xcode 工程按版本引用 Vime-Engine。修改引擎时先在 Vime-Engine 合并并打标签，再在 Vime 和 Vime-Android 中升级版本。

## 待定事项

- **资源放在哪里**：`Shared/Resources` 的词库和模型约 116 MB，VimeRime 的数据更大。可以留在 Vime、放进 Vime-Engine 并用 Git LFS，或作为 Release 附件按版本下载。需要考虑 Xcode Cloud 构建时如何取得这些文件。
- **本地化文字**：引擎中约 50 处使用 `String(localized:)`（候选、学习记录、用户词典和设置项的文字），目前由 `Localizable.xcstrings` 翻译。拆包后要么引擎自带字符串目录，要么改为返回 key、由界面翻译。
- **测试和测评**：会话、排序和纠错的单测要随引擎移动，iOS 只保留界面和集成测试。`Scripts/test.sh` 的相关测试选择、`eval.sh` 的设备测评都依赖现在的目录结构，需要一起调整。
- **许可声明**：第三方声明和许可证页的组件清单目前在 Vime 中维护，引擎拆出后两边的 App 都要能取得同一份声明。
- **发布节奏**：引擎版本与 App 版本是否一一对应，还是独立编号、由 App 选择版本。

## 不在计划内

- 不改变引擎的行为或接口语义，只调整代码所在位置和引用方式。
- 不为引擎提供 Swift 以外的绑定，安卓继续经 C 接口和 JNI 调用。
