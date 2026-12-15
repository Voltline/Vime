# 工程流程

单测、测评和截图都很慢，跑错一次就是几十分钟。这里的规则都写进了脚本的默认行为：不加参数时只做便宜的事，全量必须显式加参数，并且脚本会先打印预计耗时。开发者和 agent 都按脚本来，不再每次临时拼 xcodebuild 命令。

| 要做的事 | 入口 | 默认行为 | 说明 |
| --- | --- | --- | --- |
| 单元测试 | `Scripts/test.sh` | 只跑与改动相关的测试类 | [单元测试](Testing.md) |
| 中文输入测评 | `Scripts/eval.sh PRESET LABEL` | 必须选预设；只认真机结果 | [测评](Evaluation.md) |
| App Store 截图 | `Scripts/shots.sh` | 已有的截图不重拍 | [截图](Screenshots.md) |
| 装到手机 | `Scripts/install_device.sh` | 优化构建 | [开发与验证](../Development.md) |
| 同步引擎 | `Scripts/sync_engine.sh` | 镜像 `Vime-Engine` 并校验树哈希 | [多仓库与分支规范](MultiRepoWorkflow.md) |
| 清理磁盘 | `Scripts/clean.sh` | 只列出清单，`--apply` 才删除 | [存储与清理](Storage.md) |

## 给 agent 的规则

1. 不直接调用 `xcodebuild test`。单测用 `test.sh`，测评用 `eval.sh`，截图用 `shots.sh`。脚本固定了编译目录、模拟器租用和结果格式。
2. 改完代码先跑 `bash Scripts/test.sh`，它只跑与改动相关的测试。开 PR 前跑 `--all`，发版前跑 `--full`。两者都要先告诉用户预计耗时，经用户同意再跑。
3. 本地测试永远不跑 `TipJarTests`，它会弹出真实的 App Store 对话框。脚本已默认排除；只有点名时才会运行。
4. 同时最多使用两台模拟器，通过 simlease 租用，用完归还。`test.sh`、`eval.sh` 和 `install_device.sh` 会自动租用和归还用到的模拟器和手机，用 `VIME_SIMULATOR`、`VIME_DEVICE` 指定的也一样；被别的会话占着时脚本立刻退出，不会抢用。租用时写明用途，`simlease devices` 或 `simlease tui` 能看到谁在用、在做什么。手机锁屏会在编译前报出；30 分钟以上的测评结束后手机冷却 20 分钟（需要 simlease 0.2 及以上，旧版本只租不指定的模拟器）。
5. 测评结论只认真机。先跑 `smoke` 或加 `--limit` 跑小样本，确认流程和耗时后再跑大预设。
6. 后台任务要盯着：定期看日志是否还在推进，失败或卡住时及时停下并报告。
7. 临时输出统一放在 `/private/tmp/vime/` 下（可用 `VIME_TMP` 改），不要散落到仓库或其他目录。

## 编译目录

所有脚本都显式传 `-derivedDataPath`，按用途共用以下几个固定目录。worktree 和主 checkout 也用同一组目录，C/C++ 依赖的编译结果通过 `CompilationCache.noindex` 共享。

| 目录（`~/Library/Developer/Xcode/DerivedData/` 下） | 用途 | 使用者 |
| --- | --- | --- |
| `Vime-tests`（被占用时用 `-2`、`-3`…） | 单元测试、扩展 UI 测试 | `test.sh` |
| `Vime-device-wholemodule` / `Vime-device-singlefile` | 装到手机 | `install_device.sh` |
| `Vime-eval-device` / `Vime-eval-sim` | 测评 | `eval.sh` |
| `Vime-shots` | 截图 | `shots.sh` |
| `CompilationCache.noindex` | 编译缓存，以上目录共用 | 全部 |

不带 `-derivedDataPath` 的 xcodebuild（包括 `test-without-building`）会新建 `Vime-<哈希>` 目录。这类目录由 `clean.sh` 清理。

## 私有数据

测评题集在 `~/Documents/new_benchmark/`，是私有语料：不提交、不引用原文、不发给任何外部服务。仓库里的脚本只通过路径读取它，报告只写数量、比例、p 值和题目 id。读取语料的本地工具（`LocalZh*` 测试和 `Scripts/local_zh_*`）已在 `.git/info/exclude` 中排除，不进 git。
