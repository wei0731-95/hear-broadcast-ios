# 聽見廣播 iOS App

[聽見廣播](https://github.com/wei0731-95/hear-broadcast)的乘客端 iOS 版。車站喇叭在播放廣播時，同時送出人耳聽不到的高頻聲波（19.5～20.35 kHz）。手機收到後在本機解碼，即時顯示中文、English、日本語、한국어字幕，不需要網路。

用 Swift 重寫，與網頁版使用同一套通訊協定（v3）和模板庫，可以直接接收網頁版站務端送出的廣播。

> ⚠ 協定 v3 與舊版 v2 互不相容：這一版 App 收不到舊版站務端的廣播，舊版 App 也收不到新版站務端的廣播。

## 功能

- **接收字幕**：自動偵測頻段，最新廣播以大字看板顯示，重點資訊（目的地、分鐘數、月台、出口）會突顯
- **背景接收**：鎖定螢幕或切到其他 App 時繼續接收，並推播通知；鎖定畫面與動態島顯示最新字幕（Live Activity）
- **廣播防偽**：每則廣播附有時間槽令牌，手機離線驗證，無法驗證的一般廣播不顯示；緊急廣播一律顯示，並以 Ed25519 數位簽章確認來源（驗證中、已驗證、驗證失敗、沒收到簽章）。用 CryptoKit 驗證，iOS 17 都支援
- **緊急廣播**：紅色全螢幕警示，持續震動直到按「我知道了」（最多 5 分鐘）
- **換車站**：原車站安靜 60 秒或聽到別站的緊急廣播時自動改收，也可以手動改收
- **歷史紀錄**：收到的廣播保存在手機裡，切換語言時重新翻譯
- **硬體診斷**：頻譜、各頻道強度、掃頻量測與頻段建議
- **示範模式**：手機自己產生廣播訊號送進解碼器，不需要喇叭就能展示（含一則偽造廣播與一則有簽章的緊急廣播）
- **線上更新**：有網路時從網頁版的 GitHub Pages 下載新版模板庫、站點資料與防偽信任資料（`trust.json`），App 內建版本為後備

## 專案結構

| 資料夾 | 內容 |
| --- | --- |
| `HearKit/` | Swift Package：數據機（FSK 解調、Reed–Solomon、都卜勒補償、自動頻段偵測）、協定 v3、防偽（時間槽令牌、Ed25519）、模板庫、收件匣，附通道模擬與防偽測試 |
| `HearBroadcast/` | App 本體（SwiftUI、AVAudioEngine、SwiftData） |
| `HearBroadcastWidget/` | Live Activity（鎖定畫面與動態島）的畫面 |
| `Shared/` | App 與 Widget 共用的 Live Activity 資料 |
| `project.yml` | [XcodeGen](https://github.com/yonaskolb/XcodeGen) 設定，`HearBroadcast.xcodeproj` 由它產生 |

## 安裝到 iPhone

需要 Xcode 16 以上、iOS 17 以上的 iPhone。

1. 用 Xcode 打開 `HearBroadcast.xcodeproj`。
2. 在 **Signing & Capabilities** 把 `HearBroadcast` 和 `HearBroadcastWidget` 兩個 target 的 Team 都選成自己的 Apple ID。如果 bundle ID 已被使用，把 `com.hearbroadcast.app` 改成自己的（Widget 結尾保留 `.widget`）。
3. 接上 iPhone，選它當執行目標後按 Run。第一次安裝要在 iPhone 的「設定 → 一般 → VPN 與裝置管理」信任開發者憑證。

免費 Apple 帳號安裝的 App 7 天後會失效，需要重新安裝。

改了 `project.yml` 之後執行 `xcodegen generate` 重新產生專案。

## 測試

```bash
cd HearKit && swift test -c release
```

通道模擬測試（雜訊、回音、都卜勒、手持晃動）的成功率與網頁版一致。數位訊號處理在 Debug 模式很慢，請用 `-c release`。

防偽測試會確認 Swift 算出的雜湊鏈錨點與網頁版產生的 `trust.json` 完全相同。要用網頁版站務端實際產生的 WAV 測試（令牌約 90 秒內有效）：

```bash
cd HearKit && HB_WAV=/path/broadcast.wav HB_WAV_TIME_MS=<產生時間（毫秒）> swift test -c release --filter testWebStationWav
```

## 防偽金鑰

⚠ 目前與網頁版共用**展示用的公開金鑰**（`HearKit/Sources/HearKit/Auth.swift` 的 `DemoKeys`，只用在示範模式與測試），任何人都能產生「通過驗證」的廣播。網頁版換成正式金鑰並重新產生 `trust.json` 後，App 有網路時會自動下載新的信任資料；也請把新的 `trust.json` 複製到 `HearBroadcast/Resources/` 與 `HearKit/Tests/HearKitTests/Fixtures/`。信任資料的錨點目前涵蓋到 2028-12-31。
