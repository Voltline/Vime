# 存储与清理

多个 worktree 和 agent 会话同时编译、测试，很容易在磁盘上留下大量碎片。规则有两条：编译只进固定目录，临时输出只进一个目录。剩下的碎片由 [clean.sh](../../Scripts/clean.sh) 列出，确认后再删除。

## 碎片从哪来

| 来源 | 位置 | 原因 |
| --- | --- | --- |
| `Vime-<哈希>` 目录 | `~/Library/Developer/Xcode/DerivedData/` | 没带 `-derivedDataPath` 的 xcodebuild（主要是 `test-without-building`）为每个 checkout 路径新建一个目录，里面只有日志和测试结果，单个很小，但会一直累积 |
| 测评编译目录 `Vime-zheval*` | 同上 | `eval.sh` 之前每次测评各建一个目录，每个约 1.8 GB |
| simlease 克隆模拟器 | `~/Library/Developer/CoreSimulator/Devices/` | 每个 2–12 GB，用完没有删除 |
| 临时输出 | `/private/tmp/` 下各处 | 各脚本和 agent 会话随手写的日志、截图、证据 |
| 模拟器里的 Core ML 缓存 | 模拟器中 Vime 容器的 `Library/Caches/…/com.apple.e5rt.e5bundlecache` | 每次加载模型都编译一份，系统不清理；测试模拟器上曾涨到 29 GB |

## 规定

- **编译目录**：只用 [工程流程](README.md#编译目录) 中列出的固定目录。脚本已经全部显式指定；手写 xcodebuild 时也必须带 `-derivedDataPath`，包括 `test-without-building`。
- **临时输出**：统一写到 `/private/tmp/vime/<用途>/`（`VIME_TMP` 可改）。`verify_review.sh` 的默认证据目录也在这里。要长期保留的放进 `Docs/internalDocs/`（不进 git）；测评结果在 `~/Documents/new_benchmark/runs/`。
- **模拟器**：通过 simlease 租用，同时最多两台。截图用的 `Vime Shots <设备>` 模拟器长期保留，拍完会关机。

## clean.sh

```sh
bash Scripts/clean.sh               # 只列出可删的东西和大小
bash Scripts/clean.sh --days 7      # "旧"的标准改为 7 天未动
bash Scripts/clean.sh --verbose     # 同时逐条列出要删和保留的路径
bash Scripts/clean.sh --apply       # 真正删除
```

默认只列清单，不删除任何东西。它检查：

1. `Vime-<哈希>` 目录：一小时内没动过的都列入。
2. `Vime-zheval*`：`--days` 天（默认 3 天）没动过的列入。
3. 临时输出：`/private/tmp/vime/` 和旧的 `/private/tmp/VimeReview.*` 下 `--days` 天没动过的。
4. agent 会话临时目录（`/private/tmp/claude-<uid>/` 下各会话的目录）：`--days` 天没动过的。
5. 模拟器中 Vime 容器里的 Core ML 缓存（`com.apple.e5rt.e5bundlecache`）：一小时内没动过的都列入，下次加载模型时重建。
6. 没人租用、也没在运行的 simlease 克隆：通过 `simlease gc --prune-clones` 删除。另有系统标记为 unavailable 的模拟器。

每类只显示要删的数量和大小；最近动过的条目只计入括号里的"in use kept"，加 `--apply` 也不会删除，所以正在编译或运行的任务不受影响。固定编译目录和 `CompilationCache.noindex` 只报告大小，从不删除；不在固定列表里的其他 `Vime-*` 目录单独列出，需要手动处理。

agent 不能自己执行 `--apply`：先把清单给用户看，由用户决定是否删除。
