# STEP 9.2 驗收紀錄（2026-11-24）

工作樹：`C:/Users/User/AppData/Local/Temp/hucares-firestore-reports-20261117`；分支 `integration/firestore-health-sos-readonly-20261117`。保留所有STEP9/9.1、正式啟動安全與Schema未提交修改；沒有Commit/Push/Merge/Reset。只使用9098/9099、8086、8091與puli-demo；沒有操作正式/staging、IAM/Rules、其他Repository、正式SQLite或8085。

## 完成事項

- 正常Firebase登入的有效enabled admin角色具有全部核准業務權限，不作管理員/居民逐筆授權；仍每次驗證Token、帳號、角色，居民拒絕。SQLite模式獨立，無自動降級。
- phone/email列表與精確搜尋投影補齊；詳情補緊急聯絡與醫療白名單，健康敏感資料另標來源。登入/角色失效統一清Session、回登入並提示。
- 18位既有埔里合成居民補上遮罩緊急電話、關係、血型及合成醫療例，建立對應health_report_sensitive。透過原Seed的owned-data增量補齊，不覆寫非空資料、不改庫存、案件或Auth帳號；重跑contactProfilesUpdated=0。
- 四張統計卡保留設計，實際數量18登記居民、6求救中、8傷患、7待處理申請。新增健康與待辦摘要：安全6、輕傷5、重傷3、未知4，待救援4、處理中2、待驗收4。
- 綜合地圖接SOS及輕/重傷健康位置，圖層可切換，保留縮放/回轄區與來源時間；無GPS仍在清單/統計，不補0,0。避難圖層已接既有Service但來源未設定，見下方限制。
- 救難頁移除內嵌用戶重複Header；居民詳情以同一Firebase UID查健康、SOS與申請摘要，居民/中心狀態分開。只讀，不更改事件或配送流程。
- 用戶、健康、SOS詳情能查聯絡來源；長UID與長標題限制寬度，詳情可捲動。互CARES品牌補S。吉祥物獨立占位，不蓋事件/按鈕。Sidebar原捲動與合成資料標示保留。

## 「未提供／未授權」實際原因

1. FirebaseUsersService原列表/搜尋只投影name/area/registeredAt，所以有phone文件也沒回列表。
2. 用戶DTO原本保留phone，但未保留完整緊急聯絡、血型、medicalInfo；後端detail亦只按舊能力欄位取得email/phone。
3. 健康/SOS DTO原本phone/bloodType固定空值，沒有讀取其UID的個人檔案。
4. UI將上述情況混稱未提供/未授權，無法分辨。

本輪修正來源與白名單後，API查詢/Browser均確認遮罩電話及緊急聯絡可見。缺值只說未提供；讀取/授權失敗保留錯誤；Token/角色失效回登入。沒有用居住地代替事件GPS，沒有回傳密碼、憑證、加密金鑰或原始文件。

居民契約證據：本機可取得居民main快照 `8967e912e8b7cf123c0c1b264fbe7a0c0d54fa7a` 的 flutter_ui/lib/models/user.dart、health_report.dart、profile_validation.dart；敏感健康集合是 **health_report_sensitive**，不是其他拼法。本輪僅讀取該Repository。

## 統計與資料來源

詳見 [step92_api_contract.md](step92_api_contract.md)。users/health使用全庫Aggregation；SOS沿用穩定事件聚合；物資以同快照的來源文件/中心處理與收貨文件join。join最多2000筆，超限明確未確認，不把頁數當全庫。地圖僅來源頁，資料多時提示，不假裝已載入所有位置。

本機HTTP實際結果：列表200且phone存在、detail200且緊急聯絡與敏感白名單存在；居民總覽200，同一UID查到1件SOS及1筆申請；Dashboard200、overview.status=ok、errors={}，上述數量一致。

快照補驗曾發現Emulator GET document + readTime回400，導致總覽503；已改read-only batchGet，未移除快照驗證。新增真實本機Firestore回歸測試；Mock成功不當作雲端證據。

## 測試與瀏覽器

- 完整後端：670項通過，含Mock/本機Auth/Firestore Emulator及隔離SQLite回歸。
- 完整Flutter：78項通過，含本機Auth/8086/Firestore HTTP、SOS、A模式、收貨、獨立出庫、通知重試及新增權限/電話/統計/詳情/座標測試。
- Dart/Flutter analyze：無error；最終warning/info數量見本頁結尾（保留既有未使用舊功能，不任意刪除）。
- git diff --check通過。
- Browser八頁×1280×720、1366×768、1920×1080，共24組開啟，RenderFlex Overflow=0。電話列表、詳情、圖層切換、缺GPS、來源未設定、快照居民摘要另實際操作。
- 測試期間為既有HTTP fixture短暫使用(default)測試後端，完成還原puli-demo；展示資料未清除，原8085未動。
- Chrome除錯client在重啟8091過程曾記錄DWDS WebSocket中斷；重新載入後頁面可操作。這與API成功/送達狀態分開，不宣稱完全無除錯訊息。

## 啟動與登入（PowerShell5.1）

目前8086/8091已保留。直接開 http://127.0.0.1:8091 。以下供日後重新啟動；若Port已占用，腳本會停止而不關閉其他服務。

**Emulator視窗：只在9098/9099未執行時**

```powershell
Set-Location 'C:/Users/User/AppData/Local/Temp/hucares-firestore-reports-20261117'
& "$env:APPDATA/npm/firebase.cmd" emulators:start --only auth,firestore --project demo-hucares-sos --config admin_server/test/emulator/firebase_business.json
```

**後端視窗**

```powershell
Set-Location 'C:/Users/User/AppData/Local/Temp/hucares-firestore-reports-20261117'
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ./tool/start_step91_local.ps1 -Mode Seed -AskPassword
# 8086已執行時，不要重複啟動：
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ./tool/start_step91_local.ps1 -Mode Backend
```

**Flutter視窗**

```powershell
Set-Location 'C:/Users/User/AppData/Local/Temp/hucares-firestore-reports-20261117'
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ./tool/start_step91_local.ps1 -Mode Flutter
```

Login email為 `puli.admin@example.invalid`。已有本機DPAPI憑證時Seed不改密碼；首次AskPassword才安全提示輸入。需要現有隨機密碼，可只複製剪貼簿，不印在終端：

```powershell
$c = Import-Clixml -LiteralPath "$env:TEMP/hucares-puli-demo/credential.dpapi.xml"
Set-Clipboard -Value $c.GetNetworkCredential().Password
Remove-Variable c
# 貼到密碼欄後可清空剪貼簿：Set-Clipboard -Value ''
```

腳本明確設定demo-hucares-sos/puli-demo、9098/9099、Auth/firebase、SOS/Supply本機旗標與Local通知；全域READ_ONLY=true、Writer=false、NOTIFICATIONS_ENABLED=false。僅本機Store可以測試寫入，不取得ADC，不開正式Server，不依賴舊PowerShell變數。

## 未完成與限制

- **真實避難場所來源仍缺**：GovShelterService.urls目前空白，Repository沒有實際避難座標資料。圖層/座標解析/錯誤提示完成，但不能宣稱真實場所已整合。需團隊提供/核准可信政府資料URL或既有資料檔、更新日期與服務區；本輪未造假場所或對外新增資料服務。
- Android通知簽章/指定通知加密/手機實收與DTN仍未跨端驗收；published只代表資料庫發布，delivery/read仍not_tracked，UI保留明示。
- 正式雲端IAM/Rules/新增查詢索引與正式Auth UI本輪未驗收或部署。正式Rules必須禁止居民寫admin_roles與管理端處理/收貨/異動資料；目前Emulator不代表正式Rules安全。
- 地圖分頁上限、資料時效、統計join上限已明示；非即時追蹤。個人敏感檔案是最新檔案資料，不等於事件當時醫療紀錄。
- 未開啟義工、跨中心調度或配送追蹤；A模式及實際出庫分離，舊不支援API仍409。

## 總審截圖建議

1. 指揮中心1920×1080：四卡18/6/8/7、綜合地圖、健康/待辦摘要與合成標示。
2. 地圖圖層切換：各源時間/來源、SOS及傷患位置；不得拿未設定避難來源當完成。
3. 用戶管理：遮罩電話、精確搜尋、分頁；個人詳情及緊急聯絡/醫療來源。
4. 救難管理：無重複Header、居民詳情的UID關聯健康/SOS/申請。
5. 緊急事件：居民撤回與管理處理獨立、開始/完成及歷史；無GPS清單仍保留。
6. 物資管理：A模式、確認收貨原子入庫、實際出庫與異動紀錄。
7. 健康回報：分類及範圍、事件時間、聯絡資料來源；通知頁保留發布不等於實收說明。

檔案清單：[step92_modified_files.json](step92_modified_files.json)。截圖與匿名摘要見下方補充。


## 最終檢查補充

- 後端 analyze：**0 error、0 warning、22 info**。Flutter analyze：**0 error、19 warning、169 info**。未刪除既有功能以消除非阻斷項目；本輪亦保留部分格式風格 info，並非宣稱靜態分析完全無提示。
- 完整後端測試最終紀錄：`step92-backend-complete.log`，670通過；Flutter：`step92-flutter-complete.log`，78通過。原始本機日誌位於Windows TEMP，不加入Repository。
- 已重新載入目前8091程式，實測四卡中的「待處理物資申請」直接開啟物資需求分頁；居民救難詳情同時顯示健康、SOS與申請的獨立處理狀態。未在本輪Browser操作中更改這些案件狀態。
- API新增/擴充為既有getFirestoreDashboard及getFirebaseUsers/searchFirebaseUsers/getFirebaseUserById（具體type以API文件為準）；未新增居民逐筆授權機制。讀取錯誤、登入失效及缺少欄位仍為不同狀態。
- 展示環境保留8086/8091及puli-demo；原8085未停止或重啟。沒有新增雲端查詢、寫入或正式部署。

### 畫面與檢查摘要

以下均為本機Emulator合成資料，不是實際居民或手機端到端證據：

- [指揮中心1920×1080](step92_screenshots/dashboard-1920.png)：全庫四卡、SOS及傷患位置、健康與待辦摘要。
- [健康回報1280×720](step92_screenshots/health-1280.png)：分類、資料來源、Sidebar及列表。
- [訊息通知1366×768](step92_screenshots/notifications-1366.png)：管理端發布及持久化紀錄；不代表手機送達。
- [24組瀏覽器尺寸檢查摘要](step92_browser_summary.json)。

截圖保留回報原始時間，未為展示刷新事件時間。地圖是回報位置，不是即時追蹤；地圖來源頁與全庫統計的範圍仍有區別。
