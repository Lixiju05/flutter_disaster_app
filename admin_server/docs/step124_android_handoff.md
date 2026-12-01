# Android／通訊組最小整合交付

查證 main fa03aea4cf81e1387b71b9848d83d20805f39bf1，2026-11-30T15:24:51Z。相較 frozen 8967e912e8b7cf123c0c1b264fbe7a0c0d54fa7a，只變更 AdminKeyTable.kt、admin_public_keys.json 與工具 README；未改 wire、Python 發布工具、物資欄位及 UI。

|項目|原始碼證據／影響|最小配合|
|---|---|---|
|正式公鑰|[AdminKeyTable.kt](https://github.com/dioispen/cares-mesh-app-android/blob/fa03aea4cf81e1387b71b9848d83d20805f39bf1/app/src/main/java/com/bitchat/android/adminnotice/AdminKeyTable.kt)、[admin_public_keys.json](https://github.com/dioispen/cares-mesh-app-android/blob/fa03aea4cf81e1387b71b9848d83d20805f39bf1/tools/admin-notice/admin_public_keys.json) 均與持有人交付 keyId01 公鑰一致|提供實際安裝 APK commit／checksum，手機驗章；不用再次提供私鑰|
|空型錄 Seed|[supply_screen.dart:94](https://github.com/dioispen/cares-mesh-app-android/blob/fa03aea4cf81e1387b71b9848d83d20805f39bf1/flutter_ui/lib/screens/supply_screen.dart#L94) _initSupplyItems 空集合 batch.set，例外已 catch；[supply items.dart:72](https://github.com/dioispen/cares-mesh-app-android/blob/fa03aea4cf81e1387b71b9848d83d20805f39bf1/flutter_ui/lib/models/supply%20items.dart#L72) kSeedItems 含預設非零存量|正式不靠 App Seed。管理中心先盤點型錄，Rules 拒絕 client create／inventoryQty 修改；確認拒絕 Seed 不阻斷讀取，不要求新增業務功能|
|捐贈語意|supply_screen.dart:175–192 建 supply_pledges；qty／pledgedAt／pledged；:448–469 我的捐贈僅 ActivityTile，:499–503 delivered 標籤，不是確認送達按鈕|管理端既有 pledged／delivered 均可實收，保存 receipt、不改原 status；毋須要求 App 新增送達按鈕|
|取消與實收|現行 Rules 仍可 owner update/delete；正式候選加入 supply_pledge_receipts/{pledgeId} 不存在條件，實收先提交則取消／刪除拒絕|保留資料、不要重試刪除或回補庫存。最新該頁未找到取消操作入口；任何其他 client／API 取消仍須 Rules 保護，不把字串當作已有 UI|
|公告取代鎖|既有 tools/admin-notice/admin_notice_tool.py／notice_format.py 未改。管理端候選要求原公告 replacements/current 與新 wire/record 同原子提交|舊 CLI 不可直接視為相容；同步原子鎖／冪等最小實作或暫以受控 Flutter 發布。V1 wire／加密不變，不能用 SA 跳過 Rules|
|SOS／BLE|既有已驗簽 snapshot 不等於穩定 SOS eventId，UID／Handle 不作唯一事件合併|維持既有原始識別及獨立管理進度，不要求新增 lifecycle。此限制不得宣稱完整手機進度同步|

可轉傳：管理端新網址 https://hucares-admin.web.app 已是正式 Reader，原站保留。main 的 keyId01 新公鑰已核對一致，請帶該 APK 與 checksum、三台可作 Reporter／Relay／Gateway 的手機，測線上與斷網多跳。管理端不要求新增送達按鈕或新 SOS 欄位；型錄／盤點由管理中心負責，後續 Rules 會禁止 client 改 inventoryQty、實收後取消／刪除。Python CLI 的更正／撤回仍需同步原子取代鎖；在正式 Rules／Writer／公告另行放行前請勿正式發送或測試出入庫。

本次未修改其他組 repository；未進行手機／BLE 真機驗收。
