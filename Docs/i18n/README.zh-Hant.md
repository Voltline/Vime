<div align="center">

<img src="../../site/static/logo.svg" width="128" height="128" alt="Vime">

# Vime

[简体中文](../../README.md) | **繁體中文** | [English](README.en.md) | [日本語](README.ja.md) | [한국어](README.ko.md)

<a href="https://apps.apple.com/tw/app/id6819158776"><img src="https://toolbox.marketingtools.apple.com/api/v2/badges/download-on-the-app-store/black/zh-tw" width="110" alt="在 App Store 下載"></a>

[![TestFlight](https://img.shields.io/badge/TestFlight-%E5%8A%A0%E5%85%A5%E6%B8%AC%E8%A9%A6-0D96F6?logo=apple&logoColor=white)](https://testflight.apple.com/join/uqGa97xg) [![App Store](https://img.shields.io/itunes/v/6819158776?label=App%20Store)](https://apps.apple.com/tw/app/id6819158776) ![Platform](https://img.shields.io/badge/platform-iOS%2018%2B-blue) ![Swift](https://img.shields.io/badge/Swift-UIKit%20%2B%20SwiftUI-orange) ![License](https://img.shields.io/badge/license-GPL--3.0--or--later-green)

</div>

Vime 是一款完全離線的 iPhone 和 iPad 多語言輸入法，可以輸入日語、中文、韓語和英文。日語支援羅馬字 QWERTY 和假名九宮格兩種佈局，平假名、片假名和英文可以隨時切換；中文支援注音、倉頡、速成、粵拼、五筆、全拼、雙拼和九宮格，簡體繁體都能輸出；韓語支援兩套式和天地人鍵盤；假名漢字轉換以 [azooKey](https://github.com/azooKey/AzooKeyKanaKanjiConverter) 辭典引擎為基礎，中文輸入以 [librime](https://github.com/rime/librime) 為基礎。日語和中文各有一個裝置上的小型 Core ML 語言模型，結合上文為候選字詞重新排序，並在確認文字後提供下一詞聯想。轉換、糾錯、學習和聯想都在本機完成，輸入內容不會上傳。

主應用程式負責啟用引導、試打練習、外觀自訂和各項設定；系統鍵盤延伸功能可在任何支援第三方鍵盤的 App 中使用。

## 特色

### 輸入

- **兩種日語佈局**：羅馬字全鍵盤；或假名九宮格，點按輸入あ段，上下左右滑動輸入其他段，連續點按同一鍵依序切換（トグル入力）。九宮格附有 `↶` 退回、`゛゜小` 修飾和 `→` 結束連打鍵，「確定」佔兩列高度，更好按。
- **即時假名草稿**：輸入時立即顯示假名，尚未組成假名的子音保留為羅馬字；轉換和預測在背景更新，不會打斷輸入。
- **英文直接輸入**與日英一鍵切換，候選欄提供單字補全；可開啟滑行輸入，劃過字母就能打出單字。自動大寫和連按兩下空白鍵輸入句號可在設定中開啟。數字頁可選九宮格或全鍵盤。
- **韓語輸入**：兩套式或天地人十鍵，支援詞級補全、助詞補全、下一詞聯想、字母級糾錯與本機詞頻學習，並與日、中、英在同一鍵盤內切換。
- **iPad 原生佈局**：iPad 上使用接近系統鍵盤的全尺寸佈局，13 吋附數字列。

### 轉換與候選

- **整句與分段轉換**：展開候選後用 `−` / `+` 調整前段範圍，確認前段後繼續轉換後段，內文只寫入已確認的部分。
- **即時轉換**（ライブ変換，預設關閉）：輸入時直接顯示轉換結果，不必按空白鍵；空白鍵切換到下一個候選（次候補），Return 鍵會等結果出現後再確認。可在設定或鍵盤快速設定中開關。
- **智慧排序**：azooKey 產生候選，再由本機語言模型（INT8、僅 CPU）參考上文重新評分；也可改用純辭典排序。
- **下一詞聯想**：確認文字後，閒置的候選欄會顯示後續字詞，點一下即可接著輸入。
- **糾錯候選**：誤觸鄰鍵、近音和有限的多音錯誤會以候選形式出現，只有在您選取時才會採用。
- **日語中用拼音查詞**（中日混輸）：日語模式下以漢語拼音也能找到日語漢字詞，例如 `jiancha` → 検察，拼音和羅馬字也可以混著輸入；候選上方會標注假名讀音。意思與中文不同的詞（如 手紙）會註明它在日語中的意思，並在後面提供中文意思對應的日語詞。可在設定中關閉。

### 中文輸入

- **五筆**：五筆字型 86 版，預設簡體；先打 z 再打拼音可以反查不會拆的字，候選旁顯示五筆編碼。
- **注音、倉頡和速成**：注音用大千排列，倉頡為第五代，速成取倉頡首尾兩碼，預設輸出繁體。
- **粵拼**：在全鍵盤上輸入香港繁體粵語，聲調可打可不打。
- **重新轉換**：選取一段中文（最多 30 字）即可重新選字，也能一鍵恢復原文。
- **拼音輸入**：全拼、雙拼（小鶴、自然碼、微軟、搜狗、智能 ABC、拼音加加）和九宮格，支援整句輸入、只打聲母的簡拼和未打完音節的補全。
- **中文智慧排序**：本機中文模型（INT8、僅 CPU）結合上文重排候選，從 Rime 提供的多個整句中挑出最通順的幾句，長句裡還會替換不通順的詞；可在設定中關閉。
- **拼音糾錯**：鄰鍵誤觸、字母順序打反、漏打或多打一個字母都能找到想要的詞；跨音節的錯誤和整句裡打錯的拼音，停頓片刻後會提供改寫後的候選。
- **模糊音**：平翹舌、前後鼻音，以及 n/l、f/h、r/l 可分別開啟。
- **中英混輸**：同一串輸入裡可以直接打英文單字；大寫字母開頭的詞（如 Vime、GPT）照原樣留在句子裡。
- **簡繁切換**：點工具列上的「簡 / 繁」按鈕即可切換，簡繁轉換由 OpenCC 完成。注音、倉頡和速成共用一份選擇，拼音和五筆共用另一份，前者預設繁體。
- **本機學習**：選過的詞會排得更前面；上屏後馬上按退格刪掉，這次的學習也會一併撤銷。學到的詞可以逐筆查看和刪除、以 Rime 文字匯入匯出，也可以一鍵清除。
- 詞庫由多個開源詞表和詞頻資料產生，並補充了較新的品牌、網路用語和遊戲名詞，來源見第三方聲明。

### 效率工具

- **使用者辭典與短語快速輸入**：日語和中文各一本，各最多 1,024 筆。日語辭典可匯入 Google 日本語入力、Microsoft IME、ATOK 與 macOS 的使用者辭典，並以 JSON 或 Google 日本語入力文字格式匯出；中文辭典以 JSON 或文字匯入匯出，也能匯入 .scel 細胞詞庫。iOS 的文字替代也能直接使用。
- **剪貼簿建議**（預設關閉）：新拷貝的文字會出現在候選欄；另保留最近 24 小時的歷史記錄，只存在本機。
- **數字頁計算**：輸入 `1+1` 時，候選會提供 `2` 和 `1+1=2`。
- **符號面板**：分類符號、Emoji 和顏文字；直向時 ABC、面板切換、搜尋和退格都在底列，符號依頁排列，第一頁是目前輸入語言的常用符號。數字頁左側欄的符號可以自訂。

### 個人化

- 內建多種外觀，也可自建主題：背景、按鍵圖片和配色皆可設定，以 `.vimeskin` 檔案匯入匯出，也能直接分享給別人，匯入前先預覽。
- **字體**：按鍵和候選欄可分別選用 iOS 內建字體或匯入的字體。
- 鍵盤高度可拖動調整，按鍵聲音可選系統音或另外五種音色，震動有六種手感，強度可連續調整；按鍵預覽的停留時間可在 0–500 毫秒之間調整。
- **無障礙**：支援 VoiceOver（九宮格滑動和上滑符號可透過自訂動作輸入）、最大的輔助使用字級、粗體文字和增強對比。

### 主應用程式

- **三步驟啟用引導**：新增鍵盤、允許完整取用、切換到 Vime，完成後自動進入試打。
- **跟打練習**：跟隨輸入語言提供日語、中文或韓語例句，打對的部分逐字標為藍色。
- 介面支援简体中文、繁體中文、日本語、English 和 한국어。

## 安裝與啟用

可以直接[從 App Store 下載](https://apps.apple.com/tw/app/id6819158776)。以下是從原始碼建置的步驟。

需要 iOS 18 或以上版本，以及支援目前 SDK 的 Xcode。

1. 用 Xcode 開啟 [Vime.xcodeproj](../../Vime.xcodeproj)，選擇 `Vime` scheme。首次建置會解析固定版本的 SwiftPM 相依套件，模型和分詞器資源已包含在儲存庫中。
2. 安裝到實機前，請為主應用程式和 `VimeKeyboard` 延伸功能設定簽署，兩者須使用相同的 App Group（目前為 `group.com.Voltline.Vime`）。詳見 [開發與驗證](../Development.md)。
3. 執行主應用程式，依照首頁引導操作；也可以手動在「設定」→「一般」→「鍵盤」→「鍵盤」→「新增鍵盤⋯」中加入 Vime。
4. 在任一輸入框長按地球鍵，選擇「Vime」。

基本的離線輸入不需要「允許完整取用」。按鍵聲音和震動、App 與鍵盤共用設定、自訂主題和匯入的字體、使用者辭典同步以及剪貼簿建議，需要開啟完整取用。修改設定後，切換到其他鍵盤再切回來，延伸功能就會重新讀取設定。

## 常用操作

| 操作 | 行為 |
| --- | --- |
| 輸入羅馬字 | 即時顯示假名，未完成的子音維持羅馬字 |
| 九宮格點按 / 滑動 | 點按輸入あ段，上下左右滑動輸入其他段；連續點按同一鍵依序切換 |
| `↶` / `゛゜小` / `→` | 退回連打的上一個字 / 切換濁音、半濁音和小寫 / 結束連打，以同一鍵輸入新字 |
| 空白鍵 | 開始轉換，再按切換到下一個候選；沒有輸入中的文字時輸入空白，日語模式可在設定中選半形或全形，Shift + 空白鍵輸入另一種 |
| 點選候選 | 確認該候選；分段時後段繼續保持轉換狀態 |
| 展開候選 → `−` / `+` / `整句` | 調整前段範圍或恢復整句，捲動檢視更多候選 |
| Return / 確定 | 確認已選候選或目前的假名；沒有輸入中的文字時執行宿主 App 的 Return 動作 |
| 刪除 / 長按刪除 | 刪除一個字元 / 連續刪除 |
| `あ` / `ア`、日英鍵 | 切換平假名與片假名，或切換日英輸入 |
| 上滑語言鍵 | 在已啟用的語言之間切換 |
| `简` / `繁` | 中文模式下切換簡體和繁體 |
| 字母上滑、橫滑按鍵區、長按空白鍵拖動 | 輸入符號、移動游標 |
| 數字鍵、表情鍵 | 開啟數字頁、分類符號或 Emoji 面板 |
| 左上角 Vime 標誌 | 快速設定：剪貼簿歷史記錄、聲音與震動、數字佈局、即時轉換、單手模式、輸入語言 |

候選品質受辭典、上下文和查詢時間預算影響，不保證每個字詞或每種誤輸入都能得到理想結果。目前沒有 macOS 版本。

## 隱私

- 轉換、糾錯、排序、聯想和學習都在裝置上完成，沒有網路請求，不會上傳輸入內容或剪貼簿。
- 學習資料、使用者辭典和主題儲存在 App Group 共用容器中；剪貼簿歷史記錄不納入系統備份。
- 完整說明請見 [隱私權政策](../Guides/Privacy.zh-Hant.md)（另有 [简体中文](../Guides/Privacy.md)、[日本語](../Guides/Privacy.ja.md)、[English](../Guides/Privacy.en.md)、[한국어](../Guides/Privacy.ko.md)）。

## 專案結構

| 目錄 | 內容 |
| --- | --- |
| `Vime/` | 主應用程式（SwiftUI）：首頁、引導、自訂、設定和關於 |
| `Keyboard/` | 鍵盤延伸功能入口 `KeyboardViewController` |
| `Shared/` | 鍵盤 UI、系統整合與資源 |
| `Packages/VimeEngine/` | 輸入工作階段、候選引擎、語言模型與共用設定 |
| `Tests/` | 引擎、候選、工作階段、UI 元件和延伸功能的 XCTest |
| `Packages/VimeEngine/Dependencies/` | 內建的 SentencePiece 分詞器，以及中文輸入用的 librime（`VimeRime`） |
| `Scripts/` | 資源產生、模型和 App 資源驗證、可重現的測試腳本 |
| `Docs/` | 使用指南、開發流程和架構文件 |

## 開發

```bash
python3 Scripts/validate_model_resources.py
```

```bash
python3 Scripts/validate_app_resources.py
```

前者驗證模型 manifest、分詞器和 SHA256，後者驗證授權聲明、隱私權政策和在地化目錄是否完整。介面文字統一放在 `Shared/Resources/Localizable.xcstrings`，新增文字需要補齊五種語言。完整測試流程（`Scripts/verify_review.sh`）、實際鍵盤延伸功能的驗證方法和疑難排解請見 [開發與驗證](../Development.md)。

## 文件

以下文件以简体中文撰寫。

- [文件索引](../README.md)
- 使用：[App 設定](../Guides/AppSettings.md) · [自訂主題](../Guides/CustomSkins.md) · [使用者辭典](../Guides/UserDictionary.md) · [無障礙](../Guides/Accessibility.md)
- 開發：[專案目錄](../ProjectLayout.md) · [開發與驗證](../Development.md) · [裝置端語言模型](../Models/OnDeviceModels.md)
- 架構：[輸入與宿主](../Architecture/InputPipeline.md) · [候選與聯想](../Architecture/Candidates.md) · [學習與個人化](../Architecture/Personalization.md) · [輸入後端介面](../Architecture/InputBackends.md) · [表情顯示](../Architecture/EmojiRendering.md)

## 授權與致謝

Vime 以 [GPL-3.0-or-later](../../LICENSE) 授權發布，並依 GPLv3 第 7 條附加一項額外許可，允許在 App Store 等應用程式商店散布，條件是同時提供對應的原始碼，請見 [LICENSE-EXCEPTION](../../LICENSE-EXCEPTION)。2026-10-22 之前的版本仍以 GPL-2.0-only 發布。隨附的 [VimeML](https://github.com/Voltline/VimeML) 日語模型採用相同授權，訓練語料的署名請見第三方聲明。假名漢字轉換使用 [AzooKeyKanaKanjiConverter](https://github.com/azooKey/AzooKeyKanaKanjiConverter)，分詞使用 [SentencePiece](https://github.com/google/sentencepiece)。中文輸入使用 [librime](https://github.com/rime/librime) 和 [OpenCC](https://github.com/BYVoid/OpenCC)，拼音詞庫含 CC BY-SA 4.0 資料，並以相同授權發布。第三方程式碼與資料的授權、致謝和來源請見 [ThirdPartyNotices.txt](../../Shared/Resources/ThirdPartyNotices.txt)、[SentencePiece LICENSE](../../Packages/VimeEngine/Dependencies/VimeSentencePiece/LICENSE) 和 [語言資源來源清單](../../Shared/Resources/LanguageResourceSources.json)，App 內「設定 → 關於 Vime → 開放原始碼元件與授權」也可檢視完整原文。
