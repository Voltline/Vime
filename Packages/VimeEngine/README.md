# Vime-Engine

Vime-Engine 是 [Vime iOS](https://github.com/Voltline/Vime) 和 [Vime Android](https://github.com/Voltline/Vime-Android) 的共享输入引擎。它接收按键和输入框上下文，生成预编辑文本、候选词和上屏指令。两端客户端负责绘制键盘、操作系统输入框，以及交付模型和预编译词库。

## 文档

| 想了解什么 | 从这里开始 |
| --- | --- |
| 一次按键怎样变成候选，选中前缀后为什么还能继续输入 | [输入流程与架构](Docs/Architecture.md) |
| 怎样编译、接入 iOS 或 Android、准备资源、排查两端候选差异 | [宿主接入与验证](Docs/Integration.md) |
| 如何独立实现转换、词典、排序和学习，逐步移除 Rime 与 azooKey | [自研引擎重写计划](Docs/Rewrite.md) |
| 如何编译并逐键回放 C++20 原型，验证 Swift 和 Kotlin 调用 | [Vime Native](Native/README.md) |

## 当前实现

| 语言 | 输入能力 | 主要入口 |
| --- | --- | --- |
| 中文 | 全拼、九宫格、双拼、注音、仓颉、速成、五笔、粤拼。通过 Rime 查词和组句，结合上下文排序 | [ChineseInputSession](Sources/VimeCore/Chinese/ChineseInputSession.swift) |
| 日语 | 假名与罗马字输入、文节转换、纠错、再转换和联想。使用 azooKey 做假名汉字转换 | [KeyboardSession](Sources/VimeCore/Input/KeyboardSession.swift) |
| 韩语 | 两套式、天地人组字、补全、纠错和词频学习 | [KoreanInputSession](Sources/VimeCore/Korean/KoreanInputSession.swift) |
| 英文 | 直输、缩写、补全和滑行输入 | [输入组件](Sources/VimeCore/Input)与各语言会话 |

三个会话共用 [KeyboardInputSession](Sources/VimeCore/Input/KeyboardInputSession.swift)。Swift 包提供 `VimeCore` 和 `VimeDictionary` 两个库产品。前者提供引擎接口，后者引入 azooKey 默认词典，供 iOS 键盘扩展链接。

## 快速开始

在 macOS 15 或更高版本上使用 Swift 6.4 工具链。首次运行需要下载 SwiftPM 依赖。独立包测试可直接运行。

```sh
git clone https://github.com/Voltline/Vime-Engine.git
cd Vime-Engine
swift test --disable-automatic-resolution -j 4
```

中文原生集成测试单独使用客户端预编译的词库。将下面的路径替换为本地词库目录。

```sh
VIME_RIME_DATA=/path/to/RimeData.bundle swift test --package-path Dependencies/VimeRime
```

日常开发使用 `dev`，稳定版本使用 `main`。[持续集成](.github/workflows/tests.yml) 在 macOS 上运行独立包测试。两端接入时使用本地路径包，并记录引擎提交、依赖锁和资源版本。

## 许可

采用 [GPL-3.0 或更高版本](LICENSE)，附有[额外许可](LICENSE-EXCEPTION)。第三方组件保留各自的许可声明，参见 [VimeRime](Dependencies/VimeRime/UPSTREAM.md) 与 [VimeSentencePiece](Dependencies/VimeSentencePiece/UPSTREAM.md) 的来源记录。
