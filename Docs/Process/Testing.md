# 单元测试

[test.sh](../../Scripts/test.sh) 分级运行单元测试。不加参数时只跑与改动相关的测试类，范围更大的级别必须显式指定。每次运行先打印预计耗时，用的是本机之前跑过的每个用例的实测时间。

## 分级

| 级别 | 命令 | 范围 | 耗时 | 什么时候跑 |
| --- | --- | --- | --- | --- |
| 相关 | `test.sh` | 与改动相关的测试类，不含慢测试 | 视改动而定，改一个文件通常 2–4 分钟 | 每次改完代码 |
| 模块 | `test.sh --module zh` | 一个或几个模块，不含慢测试 | 见下表 | 改动面较大、相关选测不放心时 |
| 点名 | `test.sh 类名 类名/方法名` | 指定的类或方法，含慢测试 | 视范围而定 | 修具体问题、复现失败 |
| 失败重跑 | `test.sh --failed` | 上次失败的用例 | 很短 | 修完失败后 |
| 全部 | `test.sh --all` | 全部类，不含慢测试 | 约 9 分钟 | 开 PR 前 |
| 完整 | `test.sh --full` | 全部类，含慢测试 | 约 21 分钟 | 发版前 |

`--all` 和 `--full` 跑之前先告诉用户预计耗时，用户同意后再跑。agent 不能为了"保险"自己跑全量。

`--list` 放在任何级别前面，只打印将要跑的类和预计耗时，不编译也不占用模拟器，例如 `bash Scripts/test.sh --list --module zh`。

所有级别都不跑 `TipJarTests`（它会弹出真实的 App Store 对话框），也不跑主 checkout 里不进 git 的本地类 `Local*`、`ZZ*`（测评和跟踪用，需要各自的环境变量）。它们只有点名时才会运行。

### 模块

| 模块 | 测试目录 | 对应代码 | 耗时 |
| --- | --- | --- | --- |
| `zh` | `Chinese` | `Packages/VimeEngine/Sources/VimeCore/Chinese`、Rime 词库与 schema | 约 3 分钟（含慢测试约 12 分钟） |
| `ja` | `Input`、`Candidates` | `Packages/VimeEngine/Sources/VimeCore/Input`、`Packages/VimeEngine/Sources/VimeCore/Candidates` | 约 4 分钟 |
| `ko` | `Korean` | `Packages/VimeEngine/Sources/VimeCore/Korean` | 约 1.5 分钟 |
| `keyboard` | `UI` | `Shared/UI`、`Packages/VimeEngine/Sources/VimeCore/Host`、`Packages/VimeEngine/Sources/VimeCore/Preferences`、`Keyboard/` | 约 3.5 分钟（含慢测试约 5 分钟） |
| `app` | `App`（不含 `TipJarTests`） | `Vime/` | 约 1.5 分钟 |
| `models` | `Models` | `Packages/VimeEngine/Sources/VimeCore/Models` | 约 2 分钟（含慢测试约 4 分钟） |
| `diagnostics` | `Diagnostics` | `Packages/VimeEngine/Sources/VimeCore/Diagnostics` | 约 2 分钟 |
| `regression` | `Regression` | 跨模块的回归用例 | 约 1.5 分钟 |

耗时含增量编译和启动模拟器，约 1.5 分钟。数据来自 2026-12-04 在本机 slim 模拟器上的一次完整运行：1028 个用例，测试本身耗时 1254 秒，没跑 `TipJarTests`。其余级别的耗时由这次运行的单个用例耗时相加得出，不含慢测试时减去慢测试的部分。换机器或测试增减后，以 `test.sh` 打印的估计为准；每次运行结束时脚本都会更新单个用例的耗时。

共享包的独立测试在 `Packages/VimeEngine` 下运行 `swift test`。宿主的剪贴板、皮肤、字体、导航和触摸诊断仍在 `Shared`。安卓专用适配请在安卓工程中交叉编译并运行设备测试。

## 相关测试怎么选

`test.sh` 收集相对 `origin/dev` 的全部改动：已提交的、未提交的和未跟踪的文件。`VIME_TEST_BASE` 可以换比较基准。选测规则见 [test_select.py](../../Scripts/test_select.py)：

1. 改了 `Tests/UIKit/` 下的测试文件：跑文件里的测试类。改了 `Support/` 下的公共代码时，只给出提示，建议跑 `--all`。
2. 改了 `Packages/VimeEngine/Sources/VimeCore/`、`Shared/`、`Keyboard/`、`Vime/` 下的 Swift 文件：找出代码里提到这个文件名（即类型名）的测试类。例如改了 `ChineseInputSession.swift`，就跑所有提到 `ChineseInputSession` 的测试。
3. 没有测试提到它：跑这个目录对应的整个模块，例如 `Packages/VimeEngine/Sources/VimeCore/Chinese` 对应 `zh`，`Vime/` 对应 `app`。Rime 词库和 schema 归入 `zh`。
4. 文档、网站、工作流、`Scripts/`、本地化目录、扩展 UI 测试：不跑单元测试。扩展 UI 测试用 `--extension` 单独跑，需要在模拟器的系统设置里启用键盘。

打印时会列出走了第 3 步的文件，方便判断是否需要补跑。相关选测是为了快：它找不到通过协议、通知或资源间接依赖的测试。改动牵涉面广时，用 `--module` 或 `--all`。

## 慢测试

单个用例要十秒以上的语料守卫和模型一致性测试开头调用 `skipSlowTestUnlessFullRun()`，只在 `--full`、点名运行和 `verify_review.sh` 时才跑。它们约占完整运行时间的三分之二。新写的测试如果单个超过十秒，也照此标记。

## 编译目录与模拟器

- 编译目录固定为 `DerivedData/Vime-tests`，所有 checkout 和 worktree 共用。同一时间有两个 `test.sh` 在跑时，后来的那个用 `Vime-tests-2`。在不同 checkout 之间切换时，Swift 代码需要重编（约 40 秒）；C/C++ 依赖通过编译缓存复用。
- 模拟器通过 simlease 租用，结束时归还。同时最多两台。
- 结果在 `Vime-tests/Results/`：日志、结果包、失败列表，以及估算耗时用的 `test-timings.json`。
