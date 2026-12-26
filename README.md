# MacGlass

用 iPad 開一個網頁，就能遠端操作你的 Mac。連線走你自己的 [Tailscale](https://tailscale.com)，不經過其他人的伺服器。

*Control your Mac from an iPad through a web page, over your own Tailscale network. Up to 60 fps, sound, Magic Keyboard and mouse, Liquid Glass interface. The interface and this page are in Traditional Chinese.*

![在 iPad 上的樣子（示範桌面）](docs/preview.png)

## 一行安裝

在 Mac 的「終端機」貼上：

```bash
curl -fsSL https://raw.githubusercontent.com/ihsieh31/macglass/main/install.sh | zsh
```

不需要管理員密碼，也不用先裝 Xcode。它會下載做好的 App、放到 `~/Applications`，並設定成登入後自動執行。想先看它做什麼，可以讀 [install.sh](install.sh)。

更新時再執行同一行就好。

## 需要什麼

- Apple 晶片（M1 以後）的 Mac，macOS 26 以上
- iPad，建議使用最新的 iPadOS
- 兩台都安裝 Tailscale，並登入**同一個帳號**
- 在 [Tailscale 後台的 DNS 頁](https://login.tailscale.com/admin/dns)打開 **MagicDNS** 和 **HTTPS Certificates**

## 第一次使用

1. 執行上面的安裝指令。
2. Mac 會跳出權限視窗。到「系統設定 → 隱私權與安全性」，在「螢幕錄製」和「輔助使用」裡打開 MacGlass。
3. 用 iPad 的 Safari 打開安裝完顯示的網址，長得像 `https://你的電腦.xxxx.ts.net`。
4. 按「分享 → 加入主畫面」，以後從主畫面打開就會自動連線。
5. 連上後點一下畫面或按一個鍵，就會有聲音（這是 iPadOS 的規定）。

## 能做什麼

- **畫面變成 iPad 的比例：** 連線時自動調整，斷線後恢復原本的解析度和視窗位置。
- **Mac 螢幕是黑的：** 連線期間內建螢幕會關掉，旁人看不到。
- **最高每秒 60 張：** 選「更多空間」時，畫面寬度約 3000 像素。網路變慢時會自動降低畫質，恢復後再升回來。
- **滑鼠和鍵盤直接用：** 支援 iPad 接的滑鼠、觸控板、鍵盤，也能用手指和 Apple Pencil。
- **聲音從 iPad 出來：** 連線時 Mac 靜音，斷線後恢復。
- **文字剪貼簿互通。**
- **斷線後**可以選擇關螢幕、睡眠，或維持不變。

畫面左邊的小把手可以打開控制面板。

## 想要更順

如果畫面每半秒會頓一下，通常是 Apple 裝置互連功能讓 Wi-Fi 一直切換頻道。請依序試：

1. iPad「設定 → 一般 → AirPlay 與接續互通」，關掉「游標與鍵盤」。
2. 還是會頓，就把路由器的 5 GHz 頻道改成 149。在台灣，這是裝置互連使用的頻道；其他地區可能不同。

第 1 項在開發時實際測過有改善；第 2 項是依據系統紀錄推論的，還沒有實測。

## 安全

- 只有**你自己 Tailscale 帳號**底下的 iPhone 和 iPad 能連，其他裝置一律拒絕。
- 全程使用 HTTPS，憑證由 Tailscale 發給你的 Mac，MacGlass 不會另外存檔。
- 沒有帳號系統，不會收集或上傳任何資料。
- 能打開你 iPad 的人就能操作你的 Mac，請為 iPad 設定密碼。

## 限制

- 目前只在一台 M4 MacBook Air 和一台 11 吋 iPad 上試過。
- 為了建立 iPad 形狀的桌面，使用了 Apple 沒有公開的顯示功能，macOS 更新後可能失效。因此也不能上架 App Store。
- App 沒有經過 Apple 公證。
- 從完全睡眠中喚醒不保證成功，還沒有完整測試。想隨時能連，請選「關螢幕」。
- Mac 重新開機後，要先在本機登入一次才能連。
- 游標推到 iPad 最底部時，iPad 的 Dock 還是可能跑出來，網頁無法阻止。
- 不支援檔案傳輸和多台電腦。

## 移除

```bash
curl -fsSL https://raw.githubusercontent.com/ihsieh31/macglass/main/uninstall.sh | zsh
```

App、設定、紀錄和權限會一起清掉。

## 有問題時

紀錄在 `~/Library/Logs/MacGlass.log`：

```bash
tail -50 ~/Library/Logs/MacGlass.log
```

紀錄裡有你的裝置名稱和 Tailscale 網址，貼到公開的地方前請先刪掉。

## 自己編譯

需要 Xcode（開發時使用 27.3 版）。

```bash
git clone https://github.com/ihsieh31/macglass.git && cd macglass && ./scripts/install.sh
```

| 資料夾 | 內容 |
|---|---|
| `Sources/MacGlass` | Mac 程式：擷取、編碼、輸入、螢幕、聲音、伺服器 |
| `Sources/MacGlassCore` | 純邏輯：流量控制、鍵盤對照、連線流程 |
| `Sources/CPrivate` | Apple 未公開的顯示功能宣告 |
| `Web` | iPad 上的網頁，沒有使用任何第三方套件 |
| `Tests` | 測試，執行 `swift test` |

`./scripts/demo.sh` 會開一個假桌面，不碰真正的螢幕和輸入，適合改介面時用。
