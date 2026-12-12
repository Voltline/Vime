# VimeEngine

Vime 的共享输入引擎。Swift 包可单独检出，App 和键盘界面留在各自宿主。当前为本地迁移试验，尚未承诺稳定的 Swift ABI。

| 入口 | 用途 |
| --- | --- |
| `VimeCore` | 中日韩英输入会话、学习、候选、推理、按键语义、设置格式与宿主编辑协议 |
| `VimeDictionary` | 只供需要随包安装 azooKey 默认词典的宿主使用。iOS 仅键盘扩展链接它 |
| `Sources/VimeCore/Android` | Android 专用 JSON 会话和文件适配，按 `os(Android)` 编译 |
| `AndroidSupport` | 仅在 Android 链接的兼容模块及 INT8 推理实现 |
| `Dependencies` | VimeRime 和 VimeSentencePiece 两个本地包，各自附上游来源与许可 |

## 测试

使用与两端一致的 Swift 6.4 工具链和 macOS 15 或以上版本。在包根目录运行以下命令。

```sh
swift test
VIME_RIME_DATA=/absolute/path/to/RimeData.bundle swift test --package-path Dependencies/VimeRime
```

第一条只需要源码和 SwiftPM 依赖。第二条使用宿主的预编译词库，包放在 iOS 工程的 Packages 目录中时可省去环境变量。涉及真实模型、候选排序、设置和键盘生命周期的测试仍由两端运行。切换路径后请重新解析本地依赖。

## 宿主约定

- iOS 通过 `import VimeCore` 访问接口。键盘扩展提供 RimeData、Core ML 模型与大词表，App 在扩展包内查找它们。小型资源、本地化和 App Group 权限由宿主管理。仅显式启用 `VIME_EVAL` 的 iOS 测评构建包含 `ChineseEvaluation`。传输和界面都在 App 内。
- Android 用本地 SwiftPM 依赖链接 VimeCore。宿主保留 C 入口、JNI、主线程调度和资源解包，启动时把数据目录交给引擎。按输入框策略禁用学习的会话不能写入学习记录。
- 引擎源码不携带模型和用户数据。不要在核心引入 UIKit、SwiftUI 或宿主的视图类型。引擎、词典、模型与本地化的兼容性需由发布者一起验证。

本次试验从 Vime 的 c288d77 和 Vime-Android 的 789de36 提取。上游依赖及贡献者许可随源码保留。分发时请同时查看 LICENSE、LICENSE-EXCEPTION 与两端宿主的第三方声明。
