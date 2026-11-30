# 互CARES 管理端

Flutter Web、Dart HttpServer、Firebase Auth及Firestore。單一管理中心，線下配送；物資A模式與出庫分離。保留SQLite相容模式，雲端入口不開SQLite。管理端不接受居民帳號、不在失敗時切假資料。

## 開始使用

工具先加入PATH；`flutter pub get`，再於`admin_server`執行`dart pub get`。使用Firebase Emulator：Auth127.0.0.1:9098、Firestore127.0.0.1:9099，project demo-hucares-sos，展示DB puli-demo。不要把正式ADC或雲端寫入旗標帶入本機測試。

在三個獨立PowerShell視窗執行（如現有port已用，先辨識程序，不能直接關閉）：

```powershell
# 在repository根目錄；先由負責人啟動既有Emulator設定。
./tool/start_step91_local.ps1 -Mode Seed -AskPassword
./tool/start_step91_local.ps1 -Mode Backend -BackendPort 8089 -SnapshotHandling
./tool/start_step91_local.ps1 -Mode Flutter -BackendPort 8089 -WebPort 8094 -SnapshotHandling
```

Seed只對本機合成資料；密碼自己安全輸入，不能使用文件固定密碼。Dart／Flutter可用參數指定路徑。氣象為後端CWA_API_KEY及CWA_WEATHER_ENABLED，缺少設定明確不可用，不放在dart-define／Web。不要重複Seed現有人工驗收資料。

雲端Reader：https://hucares-staging.web.app，使用負責人核准的Firebase管理員，不分享密碼／Token。所有雲端業務與公告寫入預設關閉。controlled Writer須重新核准精確範圍、有效期、角色及最小IAM；不能照README直接繞過正式保護。

## 測試、部署與交接

[團隊交接](admin_server/docs/step121_team_handoff.md)、[回歸結果](admin_server/docs/step121_final_regression.md)、[安全稽核](admin_server/docs/step121_security_audit.md)、[正式條件](admin_server/docs/step121_production_readiness.md)、[剩餘阻礙](admin_server/docs/step121_remaining_blockers.md)。Docker與Hosting範例在deploy；本輪不部署、不Push。

Python對照使用獨立venv及通訊組唯讀tools/admin-notice，設定CARES_TEST_PYTHON與CARES_MESH_SOURCE；不得把私鑰複製進repo。公開向量在test/fixtures。操作來源、讀寫與角色規格見[API契約](admin_server/docs/backend_ui_api_contract.md)。

[67張總審圖稿索引](admin_server/docs/step115a_final_screenshot_index.md)保留，圖片只在本機／外部備份，不隨來源commit。Android/BLE、正式公告收件仍待人工。備份不含憑證，還原後需個別安全配置。

<details><summary>歷史README（過時紀錄，不是目前操作指令）</summary>

# Disaster App - 管理端 Flutter 專案

## 專案說明
這是管理端的 Flutter App，包含民眾資料管理、物資分配、救援狀態更新等功能。

## 更新紀錄 (Changelog)

### 2026-03-13
- 修正 Citizen model
  - 將 `isRescued` 改成 `needsRescue`
  - `needsRescue` 欄位可修改 (非 final)
- ViewModel 更新
  - getter 改名為 `citizens`
  - 修正 `loadCitizens() / search() / updateNeedsRescue()` 使用方式
  - 修正 notifyListeners() 使用
- Repository 更新
  - `getCitizens()` 改成 instance 方法 (非 static) 或 static 方法
- 檔案搬移
  - 將 `viewModels` 從 `test/admin_APP/viewModels/` 移到 `lib/admin_APP/viewModels/`  
  - 讓 UI 組可以直接 import 使用，而不需要放在 test/ 
- 更新 import 路徑
  - 所有 ViewModel import Core Models 或 Repository 都改為：
    ```dart
    import 'package:flutter_disaster_app/admin_APP/viewModels/xxx_viewModel.dart';
    ```
  - 例如：
    ```dart
    import 'package:flutter_disaster_app/admin_APP/viewModels/citizen_viewModel.dart';
    ```
- 修正 EmergencyRequest model
  - 新增 `handled` 欄位 (bool) 可修改，用於追蹤求救是否已處理
  - 原本全為 final，UI 組無法直接更新


- UI 組注意事項
  - 所有 `isRescued` 改為 `needsRescue`
  - ViewModel getter 改為 `viewModel.citizens`
  - Repository 使用方式需對應新的 instance / static 設計
  - pull 最新 GitHub 後，更新 import 路徑：
     ```bash
     git pull origin main
     ```
  - 任何原本在 test/ 使用的 ViewModel，要改成從 lib/ import  
  - ViewModel 方法與欄位不變，UI 可直接使用
  - 現在可以使用 `emergency.handled = true` 或透過 ViewModel 的方法更新

### 2026-03-14 第一版
- **Supply_viewModel**
  - 新增 `supply_viewModel`，可管理物資分配、剩餘量計算及搜尋功能
  - 使用假資料初始化，方便 UI 組先做畫面
- **supply model**
  - 已存在的 model，欄位可修改，支援分配功能
- **說明**
  - UI 組可直接用 `Consumer<supply_viewModel>` 監聽資料
  - 支援載入、分配、搜尋功能
</details>
