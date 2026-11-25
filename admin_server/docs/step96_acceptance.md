# STEP 9.6 最終業務邏輯修正與驗收

工作樹：`C:\Users\User\AppData\Local\Temp\hucares-firestore-reports-20261117`。分支 `integration/firestore-health-sos-readonly-20261117`，HEAD保持6f4f4ae33cb4bb69de3a70ae80165ced34226ae0。已讀AGENTS，保留STEP9～9.5未提交成果。本輪沒有Commit／Push／Merge、切換分支、清空資料、操作8085或正式／staging環境。

## 完成事項

| 項目 | 實際結果 |
|---|---|
| 協助者識別 | 所有互助畫面改協助者UID，列表縮短、詳情完整。只有來源型別明確且精確UID用戶文件存在才提供查看資料；姓名不作關聯鍵。未知型別明確標示，不猜Firebase身分。 |
| 用戶端契約 | 本輪ls-remote確認最新可取得main仍8967e91；已核對updateTask/updateStatus、接受／完成／放棄、SOS撤回、健康寫入、BLE本機進度及Repository Rules。細節見契約文件。 |
| 管理確認 | SOS與健康完成共用確認Dialog，必選確認方式，其他方式需說明；note保存可閱讀確認方式與備註，操作歷史保存管理員及伺服器時間。保留版本、冪等及交易保護。 |
| 處理獨立 | 接案accepted或互助done不改管理進度；完成救援不改原健康、sos或taskStatus。來源安全但同精確事件有未完成管理流程時仍為processing，需管理員確認才完成。 |
| 事件關聯 | SOS/健康只在ID、UID及Schema精確一致時共用進度與SOS歷史；健康歷史不再只按UID混入其他事件。新獨立健康處理採UID＋精確report UUID穩定定位，reportRevision仍拒絕過期提交；保留能精確核對的舊revision紀錄。 |
| 撤回 | 新撤回操作仍拒絕，原handling、歷史與原傷勢保留；不計有效SOS，不等於獲救或完成。 |
| 小修正 | SOS搜尋實際加入案件ID匹配，與原提示一致；安全已人工結案詳情移除無須傷患處理的矛盾文字。沒有重新設計版型。 |

[20個程式／測試檔案清單](step96_modified_files.json)、[用戶端契約](step96_contract_review.md)、[API補充](step96_api_contract.md)。沒有新增SQLite Schema或用戶端狀態，也未進行正式Migration。

## 本機實際案例

資料僅於demo-hucares-sos／puli-demo新建9份STEP96合成文件，先逐份確認不存在、用exists=false原子建立，不覆寫既有STEP9.5資料。健康reportTime依來源字串契約；SOS排序欄位使用Firestore Timestamp。首次合成資料誤用字串時被SOS_SORT_FIELD_INVALID拒絕，已只修正本輪三份新SOS文件的型別，時間值、處理狀態與既有歷史未改，不放寬Store驗證。

| 情境 | 瀏覽器／實際HTTP結果 |
|---|---|
| 有人提供協助 | 沈書涵合成重傷來源taskStatus=accepted，管理處理仍pending；完整協助者UID可查精確用戶資料。 |
| 開始及確認完成 | 實際列表開始→processing；完成Dialog選「已確認用戶送醫」並填合成備註→completed，操作紀錄有確認方式、管理員UID及伺服器時間。 |
| 共用案件 | 同event ID健康詳情顯示已完成，共用SOS的兩筆操作歷史，未新建重複健康操作；健康仍重傷，互助仍accepted。 |
| 同UID不同事件 | puli-step96-older-event仍pending，沒有因同一用戶另一案完成而被結案。 |
| 安全及互助done | 謝承宇合成案例管理開始後，僅來源改安全／done，同精確report ID管理仍processing；之後由瀏覽器電話確認才completed，歷史保留開始與完成。 |
| 用戶撤回 | 呂詩涵合成SOS在管理開始後模擬來源withdrawn；顯示已撤回、無開始／完成按鈕，原handling仍processing，沒有補造完成歷史。 |
| 四頁一致 | 指揮中心有效SOS排除withdrawn/completed，健康傷患仍按最新傷勢；SOS、健康與救難總覽共享同事件進度，獨立事件不誤共用。 |

[本機實際HTTP摘要](step96_browser_summary.json)不含密碼、Token；以上來源變動由本機合成資料模擬，不是Android手機新增／撤回／送醫的真機端到端驗收。

## 測試與分析

| 本輪實際執行 | 結果 |
|---|---|
| 17支相關後端測試檔 | 178通過、0失敗；含新增9項Workflow與1項真實loopback Firestore交易、原SOS／health／Auth Emulator／物資／收貨／通知回歸。 |
| 6支主要Flutter相關測試檔 | 51通過、0失敗；含新增4項UID／確認Dialog及原健康、SOS、出庫、收貨等UI／Repository測試。 |
| 通知、Dashboard、共用版面3支補驗 | 15通過、0失敗；Flutter本輪合計66項。 |
| 後端analyze | 0 error、0 warning、56 info。 |
| Flutter analyze --no-pub | 0 error、23 warning、241 info；未為清提示刪除原功能。 |
| 格式及diff檢查 | 20個Dart程式／測試檔format檢查0變動；git diff --check、cached --check及本輪未追蹤檔空白檢查均通過。 |

詳細摘要：[step96_validation_summary.json](step96_validation_summary.json)。本輪依要求執行受影響回歸，沒有重跑未受影響的完整692／108項套件，不把前輪數量宣稱為本輪結果。既有雲端Writer／Rules／IAM及真機測試沒有重跑。

Mock首輪找出新確認欄位尚未納入REST Store寫入白名單的缺漏，已只加入受驗證note／confirmationMethod；真實Emulator補驗確認同交易保存、讀取投影與原始欄位保留。沒有放寬resident寫入、權限或正式專案限制。

## 截圖

- [指揮中心](step96_screenshots/dashboard.png)
- [協助者UID](step96_screenshots/helper-visible.png)、[精確用戶資料](step96_screenshots/helper-profile.png)
- [人工確認Dialog](step96_screenshots/confirmation-dialog.png)、[確認方式](step96_screenshots/confirmation-options.png)
- [SOS完成及另一案件保留](step96_screenshots/sos-completed.png)、[撤回案件](step96_screenshots/withdrawn.png)
- [健康仍重傷但已完成救援](step96_screenshots/shared-health-completed.png)、[共用處理歷史](step96_screenshots/shared-health-detail.png)
- [安全仍待人工完成](step96_screenshots/safe-still-processing.png)、[人工確認後詳情](step96_screenshots/safe-completed-detail.png)
- [救難總覽UID及狀態](step96_screenshots/rescue.png)

## 已完成模組及STEP10缺口

| 已完成的管理端能力 | 尚須跨組／正式整合 |
|---|---|
| Firebase管理員登入／角色、讀取用戶與健康、SOS處理與歷史、Dashboard／地圖、精確UID資料查閱 | App仍需共同穩定SOS ID與sos_events寫入／撤回協議，讀取管理處理進度並驗證真機登入後可見；不能將本機合成案例視為跨端完成。 |
| 互助來源讀取與獨立管理處理 | App現有accepted/done/waiting只在最新health_reports，無不可否認完整互助歷史、接案／完成時間或被協助者確認契約；BLE進度仍本機，通訊組需提供安全橋接及識別方式。 |
| 單中心物資A模式、申請關聯／獨立出庫、捐贈實收與原子入庫、異動歷史 | 正式資料所有權、Rules／IAM、索引、遷移及跨端實測仍須依先前文件另核准；不在本輪操作雲端。 |
| 通知單人／多人／廣播發布與持久化 | 簽章、指定通知加密、手機實收／已讀及DTN送達未完成跨端驗收；發布不等於送達。 |
| 新舊API相容 | confirmationMethod在UI必選；舊API呼叫缺欄位仍相容但不可偽造其確認方式。舊健康revision失去可靠對照的歷史需另審查，未自動掃描猜配或搬移。 |

本輪到此停止新增功能，不直接進入STEP10。安全備份及Git checkpoint只是建議：[step96_checkpoint_recommendation.md](step96_checkpoint_recommendation.md)，未執行備份、暫存、提交或推送。

## 保留本機操作環境

- Flutter：http://127.0.0.1:8091；後端：http://127.0.0.1:8086。
- Auth 127.0.0.1:9098，Firestore 127.0.0.1:9099，demo-hucares-sos／puli-demo。
- 帳號puli.admin@example.invalid，密碼沿用本機受保護設定，不寫入文件。
- 只在核對程序來源後重啟本輪8086／8091；8085未操作。來源fixtures與既有處理結果保留，不需要重新Seed或清空。
- 若需另行重開，同工作樹執行 `tool/start_step91_local.ps1 -Mode Backend`、另一視窗 `-Mode Flutter`；連接埠已使用時請用現有服務，不重複啟動。
