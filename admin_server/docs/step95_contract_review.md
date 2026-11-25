# STEP 9.5 用戶端契約與有效狀態核對

本輪唯讀使用本機居民端快照 main `8967e912e8b7cf123c0c1b264fbe7a0c0d54fa7a`（先前取得於 hucares-step91-resident-readonly）。未修改或重新假定 APK 版本；不能將此快照說成目前手機實際建置或遠端 main 沒有後續更新。

| 程式證據（居民端 flutter_ui/lib 相對路徑） | 確認內容 | 本輪處理 |
|---|---|---|
| models/health_report.dart | statusUndeclared=未宣告，只與SOS同時出現；sos bool，最新文件 health_reports/{uid} | 不映射安全；預設健康列表／全部回報排除未宣告+sos=true，另保留「僅有求救資訊」入口及原始Reader回應。 |
| services/mutual_aid_tasks.dart | mutualAidInjuries={輕傷,重傷}；註解「安全不構成任務」；TaskStatus waiting/accepted/done；helperId nullable | 管理端不把缺欄位預設為waiting；安全、無SOS、無協助者且無有效任務時為無互助需求。未知資料另行呈現。 |
| services/sos.dart / health_report_publisher.dart | SOS可由健康回報表示，原main不直接符合管理端 sos_events 新案件協議 | 保留Reader；不宣稱手機→新SOS案件→管理員處理的真機流程已完成。 |
| models/supply request.dart | supply_requests 使用 quantity，狀態 pending/fulfilled/cancelled | 不改原狀態；中心handling獨立，完成需在交易內證實已全數出庫。 |
| models/supply pledge.dart | supply_pledges 使用 qty，pledged/delivered/cancelled | delivered不是實收；本系統一次驗收允許實收≠承諾，不增設部分收貨的跨端狀態。 |

## 有效狀態（均為管理端解讀，不覆寫來源）

| 模組 | 判斷優先順序 | 操作限制 |
|---|---|---|
| SOS | resident.state=withdrawn→已撤回；否則handling pending/processing/completed | 已撤回不得開始或完成；舊操作的相同冪等收據仍可重讀，不新增處理。 |
| 健康協助 | 有當前revision的獨立傷患handling且無有效共用SOS→保留獨立進度；其餘已關聯SOS取其進度，但撤回優先為已撤回；未關聯且安全→無須協助；缺資料→待確認 | 共用SOS不另外寫健康紀錄。撤回之後只有已存在且有效的獨立傷患流程能繼續，不能憑姓名或撤回自動新建協助。 |
| 物資申請 | 原申請cancelled→已取消；fulfilled→用戶已結案（不假稱中心完成）；其餘取中心handling | pending→processing不扣庫存；剩餘>0不得完成；實際出庫獨立交易；完成不改fulfilled、不改累計申請量。 |
| 捐贈 | 已有實收紀錄→已收貨；其餘cancelled→已取消；delivered→待收貨；pledged→承諾捐贈 | 分類互斥，原登記與實收分開。來源取消但已有收貨時保留入庫，標記需人工核對，不逆轉庫存。 |

同UID且位置一致（僅容許1e-10度的浮點表示誤差）時，地圖優先SOS，不將同人列為兩個選項。不同UID不合併；同UID不同位置保留兩個來源的座標及時間。無GPS仍在統計／清單；SOS完成或撤回不表示傷癒，原輕傷／重傷標記可保留。沒有修改原GPS。

## 原始吉祥物

唯讀比對UI分支9dc536a的 `assets/images/mascot_safety.png`：Git blob與目前均為 `9892052560d727e2efbc689546d6e58d6e07be16`。1136×2048、32-bit ARGB，角落Alpha=0，有透明背景。原 `_FloatingMascot` Image.height=210、right=12、bottom=0；已恢復，不生成或更換資源，只在指揮中心顯示，不預留頁面底部。右側資訊保留避讓空間，Dialog遮罩在其上。
