# STEP12.7｜公開Writer最後集中放行清單（尚未執行）

## 必須先完成／接受的限制

1. 以既有正式管理員在私有候選驗證合法讀取及gate=false寫入拒絕；目前只有IAM/未登入/錯Token拒絕與本機Auth/交易證據。無需提供密碼/Token給代理，也不再要求專用Chrome登入。新runtime→Writer綁定已確認，實際Writer代入資料存取尚缺雲端證據；不得為方便授權運維廣域TokenCreator。
2. Android main fa03aea的空型錄Seed會遭business候選拒絕。請確認已有型錄與實機拒絕後回復行為；品項及期初庫存由管理中心核對，不歸零、不重建，不允許居民修改inventoryQty。收貨後update/delete捐贈須由Rules拒絕。部分出庫後剩餘需求取消仍屬未定政策，不能取消既有交易或自行回補庫存。
3. 健康SOS為回報UUID範圍，Mesh為已驗簽快照範圍；不宣稱手機完整SOS lifecycle/進度同步。相同UUID未被觀察到的撤回/再次求救無法重建；已完成且revision變動列待核對。出現精確canonical混合來源的案件目前只能讀共享狀態，禁止非原子的快照操作，不能把該案例標成已可寫。
4. Gate授權期限為台灣2026/12/2 23:59:59。超過期限應重新明確核准配置與gate，不能自動延長；正式Writer配置到期會安全拒絕啟動/新操作，Reader保留供回復。

## 一次確認的精確正式變更提案

僅在以上條件有證據且本人再次核准後：

- 備份並重查正式ruleset未被他組更新；部署 `drafts/step125_business.rules.candidate`（LF SHA256 43045fb14aed96def7bd49d616e3a0daa0b178d950a47a5b3f7982b66268f647），保留原公告規則，不部署完整notice候選；Android註冊、健康、互助、Gateway既有Rules不改。若有差異先重審。
- 只將既有控制文件 `admin_deployment_policies/production-writer.enabled` 從false改true，其他approval/期限/runtime/Writer精確核對。最初限本人批准的少量真實業務案例，不建正式合成manifest。
- 只對 `hucares-admin-production-business` 授單一服務 `allUsers roles/run.invoker`（不授project層級），應用Firebase Auth+admins、每請求/交易gate繼續強制；部署後立即驗未登入/非管理員/跨專案/錯Token及gate撤銷拒絕。未驗證成功立刻恢復私有。
- `hucares-admin` 專用Hosting改指新service的 /api rewrite與Hosted production-readwrite build；原bitchat-android-disaster-app站台與Reader revision00003-h4m保留作備援。只發布Hosting，不廣泛部署Rules/索引。
- 若要沿用氣象，僅另核准新runtime讀既有 `hucares-production-cwa` 單一Secret，維持後端Proxy，不複製或輸出Key。私有候選目前安全停用氣象，原Reader不受影響。
- 公告gate仍關閉。公告Rules/正式公告發布另一次明確授權，不能因業務Writer放行而附帶啟用。

## 回滾順序（提案，未執行）

1. 由核准運維先將writer gate enabled=false；保留稽核與所有實際交易，不逆轉庫存。
2. 專用Hosting回Reader release1796059462423000/version9ca3891a8f443259及Reader API rewrite，確認00003-h4m仍100%。
3. 移除新service單一allUsers invoker（本輪不存在該綁定，不需要現在執行）：

```powershell
gcloud run services remove-iam-policy-binding hucares-admin-production-business --project=bitchat-android-disaster-app --region=asia-east1 --member=allUsers --role=roles/run.invoker
```

4. 必須回Rules時，使用已備份原來源重新建立ruleset及切release，不覆蓋其他組更新、不刪資料；不要為回復舊App方便而自動放回居民庫存寫權。撤銷IAM不保證既有OAuth token立即失效，gate優先。

## 今晚組員與真機順序

先確認APK commit/checksum、正式project/default及新keyId01公鑰；Reader下註冊/線上健康SOS→三台手機斷網BLE多跳/Gateway→管理端來源/位置/無GPS與時間核對。上述手機產生資料須由本人/組員依原正式測試授權操作，代理不代造資料。

業務另核准後：SOS/健康/Mesh快照開始完成（不改居民傷勢、SOS或互助）→需求開始不扣庫存→少量實際/部分出庫與歷史→pledged/delivered實際收貨與庫存→收貨後取消拒絕→重試/舊版本拒絕。不同UUID/已驗簽快照不能繼承舊完成，未知同裝置週期不自行合併。

公告另核准且新APK/Rules/工具協議完成後才由本人手動載入私鑰、小量廣播/定向→非收件者不可解密→離線接收→回條同步→更正/撤回。不用SA發布；沒有回條不等於未收到。詳見step125_device_test_plan.md與step126_python_handoff.md。
