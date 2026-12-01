# STEP 9.1：埔里展示資料、排版與通知

本輪只操作既有 STEP 9 工作樹 integration/firestore-health-sos-readonly-20261117，未提交 Git。正式／staging Firebase、SQLite、IAM／Rules／索引、居民 Repository、拍攝版本與8085均未操作。

## 展示資料與隔離

- Emulator Project：demo-hucares-sos；Auth9098；Firestore9099。
- 獨立本機 named database：**puli-demo**。原先自動化測試 (default) 資料庫不刪除、不覆寫；回歸測試仍使用其自行建立的合成文件。
- `LOCAL_DEMO_DATASET=puli` 為必要 opt-in；未知 named DB／正式專案／遠端 Emulator 都拒絕。
- 所有姓名均虛構、Email 使用 example.invalid；電話刻意遮成 09XX-00-xx（示意），不能撥打。GPS 為埔里公共區域附近的合成點，不是居民住址／真實災情。里名參考[埔里鎮公所公開防災資訊](https://www.puli.gov.tw/Tag/PostDoc?AspxAutoDetectCookieSupport=1&ID=156)。
- 18位居民／18筆最新健康回報：安全6、輕傷5、重傷3、未宣告4；傷患=8，未知不當安全。
- 9件SOS：pending5、processing2、completed2；其中一件居民撤回，兩件缺GPS。居民 state 與管理 handling 各自保存。Dashboard未完成且active=6，地圖只有其中5件有效GPS；缺GPS仍在清單與統計。
- 10品項（食品飲水、生活用品、醫療衛生、衣物）、12申請（含A模式三狀態、取消）、8捐贈、2收貨紀錄、34庫存／處理操作紀錄。
- 收貨示例保留承諾10／實收8；另一筆承諾12／實收12。捐贈 delivered 而未驗收的範例亦保留，未自動增加庫存。庫存含一般、低庫存與0庫存。
- 初始3通知（單人／兩人／廣播）；另經瀏覽器各發布一筆，現有6筆持久化紀錄，**沒有手機送達證據**。
- Seed 使用既有 SOS、Supply、通知 Service。A模式開始／完成不動庫存，收貨、補貨、獨立出庫及歷史均走既有交易。居民原始建立使用相同 Firestore Schema 與 create-only precondition。
- 固定 seed manifest / 穩定 clientRequestId 防止重跑累加；已完成重跑結果 `PULI_DEMO_ALREADY_READY ... writes=0`。半途失敗保留資料，使用相同本機憑證續跑，不清空資料、不重置案件。

## 啟動（Windows PowerShell 5.1，可全新視窗）

目前8086／8091已更新為此展示環境，直接開 http://127.0.0.1:8091 即可，勿重複啟動。以下供日後重新啟動；遇到占用Port會停止，不會自行結束其他程序。PowerShell支援以下正斜線路徑。

**視窗一，僅當9098／9099尚未運作**

```powershell
Set-Location 'C:/Users/User/AppData/Local/Temp/hucares-firestore-reports-20261117'
& "$env:APPDATA/npm/firebase.cmd" emulators:start --only auth,firestore --project demo-hucares-sos --config admin_server/test/emulator/firebase_business.json
```

**視窗二，建立展示資料後啟動8086**

```powershell
Set-Location 'C:/Users/User/AppData/Local/Temp/hucares-firestore-reports-20261117'
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ./tool/start_step91_local.ps1 -Mode Seed -AskPassword
# 若8086已在運作，不要再次執行下面一行：
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ./tool/start_step91_local.ps1 -Mode Backend
```

管理員Email：`puli.admin@example.invalid`。首次沒有憑證時AskPassword才提示安全輸入；重跑使用原憑證，不重設密碼。未指定AskPassword則安全亂數產生，DPAPI保存於Repository外 `$env:TEMP/hucares-puli-demo/credential.dpapi.xml`。

本輪已建立隨機密碼。需登入時，在自己的PowerShell只複製到剪貼簿、不列印：

```powershell
$c = Import-Clixml -LiteralPath "$env:TEMP/hucares-puli-demo/credential.dpapi.xml"
Set-Clipboard -Value $c.GetNetworkCredential().Password
# 貼到瀏覽器密碼欄後，可清空剪貼簿：
# Set-Clipboard -Value ''
Remove-Variable c
```

**視窗三，啟動8091**

```powershell
Set-Location 'C:/Users/User/AppData/Local/Temp/hucares-firestore-reports-20261117'
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ./tool/start_step91_local.ps1 -Mode Flutter
```

等價Flutter指令：

```powershell
& "$env:USERPROFILE/Flutter/flutter/bin/flutter.bat" run --no-pub -d web-server --web-hostname 127.0.0.1 --web-port 8091 --dart-define=API_BASE_URL=http://127.0.0.1:8086 --dart-define=ADMIN_FIREBASE_PROJECT=demo-hucares-sos
```

READY須為 `sqlite=not_initialized`。腳本明確設定所有Firebase／SOS／Supply／local-notification變數，不依賴舊視窗。全域READ_ONLY=true、NOTIFICATIONS_ENABLED=false、Writer=false；僅Emulator專用本機寫入啟用。沒有ADC或真實SQLite。Emulator重啟若沒有匯入資料會失去記憶體資料，可重新Seed；若Auth與Firestore狀態不一致，腳本會拒絕owner不符，不猜測帳號或覆寫資料。

## 排版與資料呈現

- Sidebar保留原設計，選單區可垂直捲動，連線狀態與登出固定底部；極矮視窗整體可捲動。
- 健康回報增加未宣告／未知，明示「已載入、篩選前、非全庫」；傷患只計重傷+輕傷。
- 通知撰寫區可捲動、標題及長ID在詳情處理；broadcast不再把目前收件者頁當成全庫人數。
- 物資居民狀態與管理狀態使用各自的中文名稱；不改底層enum、出庫或完成邏輯。
- Dashboard依後端展示轄區呈現埔里；回到轄區只是地圖視野，不是替缺GPS案件補座標。統計只使用已驗證的全庫SOS聚合；未提供的全庫指標維持「詳見列表」。

## 本輪驗收紀錄

- 完整後端：661項通過。
- 完整Flutter：69項通過，包含真實本機Auth／8086／Firestore HTTP測試；沒有Mock當雲端成功。測試期間8086暫用(default)隔離fixture，結束已還原puli-demo，未污染展示資料。
- Backend analyze：0 error／0 warning，僅既有healthReport.dart命名info。
- Flutter analyze：0 error；保留既有非阻斷warning/info，詳見下方實際數量。
- 三尺寸1280×720、1366×768、1920×1080：瀏覽器8主要頁共24組成功開啟，RenderFlex Overflow=0；側欄Widget三尺寸登出可點擊，瀏覽器1280×720亦完成確認登出及重新登入。已包含救難管理頁；健康／SOS／通知／物資詳情及三種通知發布亦實際檢查。
- 15項資料一致性檢查通過（使用者/健康/SOS/申請/捐贈關聯、收貨數量、非負庫存、缺GPS、A模式）。Seed已驗證重跑不重複寫入。
- UI實際發送單人、多選及廣播均published，後端紀錄與本機文件存在；delivery/read=not_tracked。UI會帶Bearer、正確解析data物件、穩定保留重試識別與expiry；錯誤不建成功紀錄。
- 新增測試包含Firebase通知角色/個資白名單/撤權/原子失敗/冪等、Emulator missing transactional read/rollback、timeout、named DB與雲端拒絕、UI失敗及重試。
- 新增健康頁三尺寸Widget測試，驗證傷患計數、未知篩選、非全庫提示與長UID省略。
- `git diff --check`通過；沒有Commit/Push/Merge，所有既有修改保留。

## 適合總審截圖

1. 指揮中心：埔里地圖、6件待救援／處理中、真實全庫SOS統計、吉祥物與合成展示標示。
2. 健康回報：18/3/5/6/4及範圍說明；未宣告篩選與無GPS詳情。
3. 緊急事件：三處理狀態、無GPS案件仍可見、詳情及操作歷史。
4. 用戶管理：自然中文虛構姓名、里別、精確搜尋與下一頁。
5. 物資需求：居民／管理狀態分離；開始／完成處理不等於出庫。
6. 捐贈登記：承諾10／實收8、已送出但未驗收、確認收貨。
7. 庫存管理：單一中心、真實數量、補貨／實際出庫、異動紀錄。
8. 訊息通知：選取合成居民、廣播、已發布紀錄；**截圖須保留尚未手機接收的說明**。

本機瀏覽器截圖位於 `$env:TEMPhucares-step91-*.png`；驗證摘要為 hucares-step91-browser-matrix.json / hucares-step91-consistency.json，無Token或密碼。

## 尚未完成

Android簽章通知接收與DTN契約見 [step91_notifications_integration.md](step91_notifications_integration.md)。未修改居民App、未產生簽章金鑰、未驗證手機收到、未實作FCM。正式Auth／HTTPS／角色／Rules與新增收貨功能的雲端驗收仍需獨立核准。所有展示均是Emulator合成情境，不是即時居民災情。

完整本輪檔案清單：[step91_modified_files.json](step91_modified_files.json)。先前STEP9後端與交易功能保留。

最終Flutter analyze實際結果：{'error': 0, 'warning': 19, 'info': 150}。既有warning主要是舊物資／使用者畫面的未使用欄位、方法與測試import；未為消除警告刪除舊程式。


## STEP 9.2 更新

後續單中心管理員、電話/緊急聯絡資料、Dashboard全庫總覽與居民關聯詳情已整合；最新操作及限制見 [step92_acceptance.md](step92_acceptance.md)。本頁保留9.1當時紀錄。
