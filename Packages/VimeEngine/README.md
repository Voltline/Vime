<div align="center">

<img src="Docs/logo.svg" width="128" height="128" alt="Vime-Engine">

# Vime-Engine

[![Swift tests](https://github.com/Voltline/Vime-Engine/actions/workflows/tests.yml/badge.svg)](.github/workflows/tests.yml) ![Platform](https://img.shields.io/badge/platform-iOS%2018%2B%20%7C%20macOS%2015%2B%20%7C%20Android-blue) ![Swift](https://img.shields.io/badge/Swift-6-orange) ![License](https://img.shields.io/badge/license-GPL--3.0--or--later-green)

</div>

Vime-Engine 是 [Vime iOS](https://github.com/Voltline/Vime) 和 [Vime Android](https://github.com/Voltline/Vime-Android) 共用的输入引擎。它接收按键和输入框上下文，生成预编辑文本、候选词和上屏指令；键盘的绘制、与系统输入框的交互，以及模型和预编译词库的交付，由两端客户端负责。转换、纠错、排序和学习都在设备上完成。

## 文档

| 想了解什么 | 从这里开始 |
| --- | --- |
| 一次按键怎样变成候选，选中前缀后为什么还能继续输入 | [输入流程与架构](Docs/Architecture.md) |
| 怎样编译、接入 iOS 或 Android、准备资源、排查两端候选差异 | [宿主接入与验证](Docs/Integration.md) |
| 如何独立实现转换、词典、排序和学习，逐步移除 Rime 与 azooKey | [自研引擎重写计划](Docs/Rewrite.md) |
| 如何编译并逐键回放 C++20 原型，验证 Swift 和 Kotlin 调用 | [Vime Native](Native/README.md) |

## 输入能力

- **中文**：全拼、九宫格、双拼、注音、仓颉、速成、五笔和粤拼。通过 Rime 查词和组句，再结合上下文排序。入口是 [ChineseInputSession](Sources/VimeCore/Chinese/ChineseInputSession.swift)。
- **日语**：罗马字和假名输入、文节转换、纠错、再转换和联想，假名汉字转换使用 azooKey。入口是 [KeyboardSession](Sources/VimeCore/Input/KeyboardSession.swift)。
- **韩语**：两套式和天地人组字，支持补全、纠错和词频学习。入口是 [KoreanInputSession](Sources/VimeCore/Korean/KoreanInputSession.swift)。
- **英文**：直输、缩写、补全和滑行输入，由[输入组件](Sources/VimeCore/Input)和各语言会话共同完成。

三种会话都实现 [KeyboardInputSession](Sources/VimeCore/Input/KeyboardInputSession.swift)。Swift 包提供两个库：`VimeCore` 是引擎本身；`VimeDictionary` 带上 azooKey 默认词典，只由 iOS 键盘扩展链接。

## 快速开始

需要 macOS 15 或更高版本和 Swift 6.4 工具链。首次运行会下载 SwiftPM 依赖。

```sh
git clone https://github.com/Voltline/Vime-Engine.git
cd Vime-Engine
swift test --disable-automatic-resolution -j 4
```

中文原生集成测试使用客户端预编译的词库，把路径换成本地的词库目录：

```sh
VIME_RIME_DATA=/path/to/RimeData.bundle swift test --package-path Dependencies/VimeRime
```

## 接入客户端

两端以本地路径包的方式引用引擎，并记录所用的引擎提交、依赖锁和资源版本。编译、资源准备和两端候选差异的排查方法见[宿主接入与验证](Docs/Integration.md)。

日常开发在 `dev` 分支，稳定版本在 `main`。[持续集成](.github/workflows/tests.yml)在推送到 `dev` 和向 `dev`、`main` 发起合并请求时运行。

## 项目结构

| 目录 | 内容 |
| --- | --- |
| `Sources/VimeCore/` | 引擎本体：各语言输入会话、候选与排序、端侧模型、设置和宿主接口 |
| `Sources/VimeDictionary/` | 引入 azooKey 默认词典，供 iOS 键盘扩展链接 |
| `Tests/VimeCoreTests/` | 引擎的 XCTest |
| `Dependencies/` | 内置的 librime（`VimeRime`）和 SentencePiece 分词器（`VimeSentencePiece`） |
| `AndroidSupport/` | 在 Android 上编译 `VimeCore` 所需的系统框架替代模块和模型运行时 |
| `Docs/` | 架构、接入和重写计划 |

## 文档

| 想了解什么 | 从这里开始 |
| --- | --- |
| 一次按键怎样变成候选，选中前缀后为什么还能继续输入 | [输入流程与架构](Docs/Architecture.md) |
| 怎样编译、接入 iOS 或 Android、准备资源、排查两端候选差异 | [宿主接入与验证](Docs/Integration.md) |
| 如何独立实现转换、词典、排序和学习，逐步移除 Rime 与 azooKey | [自研引擎重写计划](Docs/Rewrite.md) |

## 许可与致谢

Vime-Engine 以 [GPL-3.0-or-later](LICENSE) 许可发布，并附有一项[额外许可](LICENSE-EXCEPTION)。假名汉字转换使用 [AzooKeyKanaKanjiConverter](https://github.com/azooKey/AzooKeyKanaKanjiConverter)，中文输入使用 [librime](https://github.com/rime/librime) 和 [OpenCC](https://github.com/BYVoid/OpenCC)，分词使用 [SentencePiece](https://github.com/google/sentencepiece)。第三方组件保留各自的许可声明，来源见 [VimeRime](Dependencies/VimeRime/UPSTREAM.md) 和 [VimeSentencePiece](Dependencies/VimeSentencePiece/UPSTREAM.md)。
