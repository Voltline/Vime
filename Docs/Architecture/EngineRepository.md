# 共享引擎接入

Xcode 通过 SwiftPM 按完整提交号获取远端 Vime-Engine。仓内 `Packages/VimeEngine` 是给资源生成脚本和本地文档保留的相对符号链接。App 和键盘用同一个 Swift 包，Android 可从同一提交制备 AAR。

## 代码边界

| 位置 | 职责 |
| --- | --- |
| `Packages/VimeEngine/Sources/VimeCore` | 输入会话、拼音与日文转换、韩文组字、候选、学习、模型、设置格式、宿主编辑协议、可移植的布局与符号逻辑 |
| `VimeCore/Android` 与 `AndroidSupport` | JSON 会话、文件路径、Foundation 适配及 INT8 推理，平台条件由包管理 |
| `Packages/VimeEngine/Dependencies` | Rime 与 SentencePiece，包含从安卓移来的读音查询、Boost Linux 头和按平台选择的 LevelDB 配置 |
| `Shared`、`Keyboard`、`Vime` | UIKit、SwiftUI、剪贴板、字体、皮肤、系统交互、App 与扩展入口 |
| `Vime-Android/engine` | JNI、动态库产品和引擎指纹。Kotlin 仍加载 `libVimeEngine.so` |

App 与键盘扩展均链接 `VimeCore`。只有扩展链接 `VimeDictionary`，带入 azooKey 默认词典。azooKey 的版本由包清单指定。会话之间仍有相互依赖，暂时共用一个 Swift 模块。宿主使用显式导入和 public 接口，只有测试目标能访问内部实现。

原来的安卓补丁已纳入源码。禁止学习的输入框在中日韩会话和异步工作队列中传递该策略，日语时间转换只在 Android 使用宿主时区。韩英词表异步加载完成后检查当前组合状态。迁移没有改动键位存档格式。

## 资源与工具

- 模型、词表、键音和本地化目录仍由宿主提供。iOS 保留 `Shared/Resources` 与 App Group 布局，大词库由 App 从内嵌扩展查找。Android 可独立指定 `VIME_RESOURCES` 和 `VIME_ENGINE_PATH`。安卓的 INT8 模型缓存或转换源仍需另备。
- 重新生成 Rime 依赖请使用 `Scripts/vendor_rime.py`。同步更新了词库、拼音生成和测试选择脚本。独立包内的 Rime 测试用 `VIME_RIME_DATA` 指向预编译的 RimeData.bundle。
- 中文测评由 App 处理设备连接、传输和状态显示，`ChineseEvaluation` 仅随 `VIME_EVAL` 构建。发布包沿用原有归档保护。
- 引擎可在没有 App 源码的目录执行 `swift test`。在 iOS 根目录执行 `Scripts/test.sh --module zh,ja,ko` 检查宿主集成。完整测试和模拟器租用遵循[测试流程](../Process/Testing.md)。安卓使用 `scripts/verify_engine.py` 核对源码，再做交叉编译、设备回归和候选顺序比对。

## 依赖版本

azooKey 固定在 `d59a28e4`。本轮沿用两个宿主原有的 SwiftPM 解析结果。六个远程依赖中有五个提交完全相同，传递依赖 swift-collections 在 Xcode 工程为 1.7.1，在独立包和 Android 为 1.7.7。两端的源码指纹相同并不保证传递依赖版本相同。若统一该依赖，请在两个平台上重新验证。

## 获取与升级

1. 正常构建直接打开 Xcode 工程。Xcode Cloud 校验版本并恢复受保护资源。重建 Rime 词典或拼音规则时，先运行 `Scripts/prepare_engine.sh`，它把固定版本的引擎源码取到 `.build/VimeEngine`，`Packages/VimeEngine` 指向那里。需要用自己的引擎源码时，设置 `VIME_ENGINE_DIR` 再运行。
2. 本地联调可在单独的 Xcode workspace 中同时加入 Vime.xcodeproj 和本地 Vime-Engine 包，以同名包覆盖远端依赖。发布验证用原工程和远端锁。
3. 引擎通过测试并推送后，在 iOS 仓库执行 `python3 Scripts/engine_pin.py --update <完整提交号>`，可用 `--derived-data <目录>` 指定 Xcode 构建目录。解析失败或锁定值未更新时，脚本还原工程、Package.resolved 与 Packages/VimeEngine.revision。切回旧版时传入旧版完整提交号，再次构建并核验词典与模型。Android 同步版本和源码指纹，重新制包。回退时一起还原两端版本记录及资源。

## M3 共享接口

三个仓库统一使用 `shared-engine` 分支，具体版本以 `Packages/VimeEngine.revision` 为准。iOS 直接调用 Swift 会话的 `perform`，Android 从 JNI 调用引擎包的[版本化 C 接口](../../Packages/VimeEngine/Docs/SessionABI.md)。两端沿用同一组输入命令和语言实现。

## M2 本地验收（2026-12-16）

iOS 使用 `d9e740fd`，Android 使用 `d6b8604`，两个客户端将引擎锁定在 `c641d45`。两端转换会话继续使用 Rime 和 azooKey。测试输入、预算与分层说明见[引擎验收记录](https://github.com/Voltline/Vime-Engine/blob/f130a4f/Docs/SharedEngine.md)。

- 定向测试 67 项通过。随后用 simlease 分配的模拟器执行 `Scripts/test.sh --full`，首轮 1,187 项通过、60 项跳过、7 项失败。全量期间还执行了其他构建。
- 下表逐项核对 XCTest 标识，两个版本复测的是同一批 7 项。拆分版用另一份构建目录运行 `Scripts/test.sh --failed`。没有改动排名、纠错条件、候选时限或测试门槛。复测通过不能说明全量运行时的异常退出已消失。
- arm64 Release 用通用 iOS 目标关闭签名构建，重复构建成功。检查扩展包含 RimeData 和 azooKey 默认词典。两份模型、46 项许可、5 份隐私政策和 988 条翻译通过校验。没有安装到真机。

| 首轮异常 | 原版 dev 定向复测 | 拆分版定向复测 |
| --- | --- | --- |
| 中文迟到评分后首选不一致 | 失败，另行单测连续 3 轮通过 | 通过 |
| 日语混音纠错候选缺失 | 通过 | 通过 |
| 假名键盘发送键状态未及时更新 | 通过 | 通过 |
| 日语近音学习候选缺失 | 失败 | 通过 |
| 长输入纠错预热超时 | 通过 | 通过 |
| 个人词召回 107.5 ms，高于 100 ms 门槛 | 通过 | 通过 |
| 按键预览测试期间进程退出，XCTest 自动恢复 | 通过 | 通过 |

日语拼音反查开关对照中，日常 240 组和混音 108 组的预编辑与提交检查均通过，分别有 18 组、4 组后排候选不同。此项是同一构建内的开关对照。
