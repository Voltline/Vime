# App Store 截图

截图由 [shots.sh](../../Scripts/shots.sh) 统一调度：建模拟器、编译、拍原图、合成成图。拍摄和合成工具都是本地文件，不进 git（见文末）。

## 拍什么

每种语言 7 张，顺序按语言不同（见合成脚本中的 `ORDER`）：

| 场景 | 原图编号 | 内容 |
| --- | --- | --- |
| convert | 01 | 日语整句变换 |
| flick | 05 | 假名九宫格（仅日语版） |
| customize | 06 | 自定义 |
| privacy | 07 | 设置与隐私 |
| pinyin | 08 | 拼音整句 |
| korean | 12 | 韩语 |
| zhuyin | 13 | 注音（日语版不用） |
| glide | 14 | 滑行输入 |

还有一些场景只拍不用：02、03、04、09、10、11、15。版本说明里没提到的界面不需要重拍。

## 设备与语言

| 设备 | 模拟器 | 说明 |
| --- | --- | --- |
| `iphone69` | iPhone 18 Pro Max | 6.9 英寸，App Store 必需 |
| `iphone63` | iPhone 18 Pro | 6.3 英寸 |
| `ipad13` | iPad Pro 13-inch (M5) | 每换一种语言重启一次，状态栏日期才会跟着变 |
| `duo` | iPhone Duo | 拍合起来时的外屏；不能 slim，slim 后 SpringBoard 会崩溃 |

语言为 `zh-Hans`、`zh-Hant`、`ja`、`en`、`ko`。每种语言由脚本改模拟器的系统语言，再按语言写一份 xctestrun，App 和键盘扩展都会以该语言重新启动。四台设备依次拍，同一时间只开一台模拟器。

## 步骤

1. **确认范围。** 对照本版更新说明，列出改过界面的场景，只重拍这几张；其余沿用上一版的成图。
2. **编译。** `bash Scripts/shots.sh build`，编译到 `Vime-shots`。
3. **准备模拟器（只需一次）。** `bash Scripts/shots.sh setup`。它创建 `Vime Shots <设备>` 模拟器，并在系统设置里添加 Vime、打开完全访问。已存在的模拟器会直接复用。
4. **拍原图。**
   ```sh
   bash Scripts/shots.sh capture 1.5 --shots "08 13" --force       # 四台设备、五种语言，只重拍 08 和 13
   bash Scripts/shots.sh capture 1.5 iphone69 --languages "ja ko"   # 只补一台设备的两种语言
   ```
   原图写到 `Artifacts/AppStore-<版本>/raw/<设备>-<语言>-<编号>-<场景>.png`。已存在的原图会跳过，所以中断后重跑会从断点继续；`--force` 只重拍 `--shots` 列出的编号。某个场景失败时，脚本自动重试最多三次，日志留在 `raw/` 下。
5. **检查原图。** `bash Scripts/shots.sh status 1.5` 列出每台设备、每种语言已有的编号。逐张打开改过的原图看一遍：语言对不对，候选对不对，状态栏是否 9:41、满电。
6. **合成。** `bash Scripts/shots.sh compose 1.5 --bezels <机框目录>`。成图写到 `Artifacts/AppStore-<版本>/<语言>/<设备>/NN-场景.png`。机框来自 [Apple Design Resources](https://developer.apple.com/design/resources/#product-bezels)，只能用于 App 宣传图，不进仓库。
7. **只换改过的几张。** 从上一版的 `Artifacts/AppStore-<上一版>/` 拷贝没变的成图，和新成图放在一起，再手动上传到 App Store Connect。提审任务不上传截图。

标题文案写在合成脚本的 `COPY` 里，五种语言都要写，用各自的地道说法（例如注音在日语中写作ボポモフォ，在韩语中写作주음부호，繁体中文用台湾用语）。文案定稿存为 `Artifacts/AppStore/screenshot-copy-<版本>.md`。

## 本地工具

以下文件已在 `.git/info/exclude` 中排除，只在主 checkout 里：

- `Tests/ExtensionUI/AppStoreScreenshotTests.swift`：每个场景一个测试（`test01Convert`…），以及 `testPrepareKeyboard`。
- `Scripts/capture_app_store_screenshots.sh`：单台设备的拍摄，处理语言切换、分组和重试。
- `Scripts/compose_app_store_screenshots.py`：合成，内含文案、顺序和机框对应关系。
- `Scripts/capture_glide_frames.py`：滑行场景的逐帧抓取。

在 worktree 里拍摄时，先把这些文件从主 checkout 拷进来。`Artifacts/` 下的截图（PNG）已被 `.gitignore` 忽略，不要提交 `Artifacts/` 下的任何文件。
