# 多仓库、分支与工作区开发规范

Vime 当前由三个仓库协作维护：`Vime-Engine`（跨平台核心引擎）、`Vime`（iOS 客户端）和 `Vime-Android`（Android 客户端）。本文约定代码真源、分支流向、同步校验和工作区清理规则，供开发者与各 AI agent 统一遵守。

## 1. 唯一代码真源（Single Source of Truth）

| 仓库 | 负责范围 | 试用期集成分支 | 正式开发分支 |
| --- | --- | --- | --- |
| `Vime-Engine` | C++20 原生引擎（`Native/`）、词典构包与迁移工具、共享 `VimeCore` Swift 逻辑与单测 | `feat/native-engine` | `dev` |
| `Vime`（iOS） | iOS 键盘 UI、主 App、iOS 词表源码与构建脚本、iOS 端侧对拍/集成测试 | `feat/native-engine-trial` | `dev` |
| `Vime-Android` | Android 键盘 UI、主 App、Kotlin/JNI 适配、Android 构建与回归脚本 | `feat/native-engine-trial` | `dev` |

**硬规则**：
- **严禁在 `Vime/Packages/VimeEngine/` 内直接编辑源码而不回流**。该目录始终是 `Vime-Engine` 某一已推送提交的精确镜像快照。
- 凡涉及 C++ 引擎、`Native/tools/`、`Native/data/sources.json` 或 `Sources/VimeCore/` 的改动，必须先在 `Vime-Engine` 提交并推送，再用同步脚本嵌入客户端仓库。
- 屏蔽/降权明文表、本机私有语料与生成的 `native.vdict`、`vime_radical.dict.yaml` 永不入库。

## 2. 引擎同步与校验流程

### 同步到 iOS（`Vime`）
使用 [Scripts/sync_engine.sh](../../Scripts/sync_engine.sh)：

```bash
Scripts/sync_engine.sh /path/to/Vime-Engine [ref]
```

脚本固定执行以下步骤：
1. 读取 `Vime-Engine` 指定 `ref`（默认 `origin/feat/native-engine`）的提交哈希与根树哈希 `HEAD^{tree}`。
2. 用 `git archive` 干净替换 `Packages/VimeEngine/`，不夹带未跟踪的构建产物或缓存。
3. 强制核对 `git write-tree --prefix=Packages/VimeEngine/` 与引擎提交的 `HEAD^{tree}` 完全一致，不一致直接中止。
4. 检测 `Native/tools/language_pack.py`、`Native/data/sources.json`、`Native/tools/dictc.cpp` 或 `Native/src/dictionary.hpp` 是否有改动；如有改动，提示（或传 `--rebuild-dict` 自动执行）运行 `Scripts/build_native_dictionary.sh` 重编 `Shared/Resources/native.vdict`。

### 同步到 Android（`Vime-Android`）
1. 在 `Vime-Android` 更新 `engine/VimeEngine.sha256` 指向同一引擎提交。
2. 运行 `scripts/verify_engine.py` 校验源码一致。
3. 运行 `scripts/build_native_engine.sh` 与 `scripts/build_native_dictionary.sh` 重编 `libVimeNative.so` 和 `native.vdict`。

## 3. 工作区与临时 Worktree 纪律

为了避免本机同时散落多个过期目录和分叉分支：
- **常驻目录只保留 3 个**（每仓 1 个主 checkout）：`Vime`、`Vime-Engine`、`Vime-Android`。
- **多任务 / 多 Agent 并行时**：
  - 不在他人正在使用的工作区里切分支或改文件。
  - 临时 worktree 统一建在仓库外部的隔离目录（如 `$HOME/.codex/worktrees/<task-name>/`），分支名遵守 `feat|fix|perf|docs|chore|build/<short-name>`。
  - **收尾即清理**：分支合入或放弃后，立即执行 `git worktree remove` 删除临时目录与本地旧分支，不长期留存闲置 worktree。
- **模拟器与真机隔离**：iOS 一律走 `simlease`（`Scripts/test.sh` / `Scripts/install_device.sh` 自动租用与归还）；Android 并行时各自使用独立 AVD 与端口。

## 4. 标准验证顺序

1. **引擎层（`Vime-Engine`）**：
   - C++ Release 编译 + 全量 `ctest`
   - `python3 -m unittest discover -s Native/evaluation -p 'test_*.py'`
   - 如涉及词典或排序：`quality.py --native ... --check` 零退化
   - macOS 上运行 `swift test`（含 `VIME_TEST_PACK` / `VIME_RIME_DATA` 真实词包校验 Swift 桥接）
2. **iOS 集成层（`Vime`）**：
   - 执行 `Scripts/sync_engine.sh`（必要时加 `--rebuild-dict`）
   - 优先通过 `Scripts/install_device.sh` 安装 Release 包到真机验证（真机手感和内存优先于长耗时单测）
   - 在模拟器通过 `Scripts/test.sh NativeParityScenarioTests` 与相关 `--module` 做双引擎对拍回归

## 5. 分支收口路线（试用期 → 正式合入 `dev`）

当真机诊断日志（冷启、脏内存、单键延迟、零崩溃）与双引擎对拍达标后，按以下顺序统一收口：
1. `Vime-Engine`：将 `feat/native-engine` 合入 `dev`，清理已合入的阶段性子分支（如 `feat/native-engine-parity`、`feat/native-ja-parity` 等）。
2. `Vime`：确认 `Packages/VimeEngine` 对齐 `Vime-Engine` 的 `dev` 提交，将 `feat/native-engine-trial` 合入 `dev`。
3. `Vime-Android`：确认 `engine/VimeEngine.sha256` 对齐同一提交并补齐端侧回执/防误触接线，将 `feat/native-engine-trial` 合入 `dev`。
4. 清理本机所有试用期临时 worktree，回归每仓单主目录状态。
