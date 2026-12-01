# STEP12.11｜一次正式公告放行確認（提案，未執行）

僅bitchat-android-disaster-app/(default)、asia-east1、hucares-admin專用Hosting與既有hucares-admin-production-business。不得修改業務gate期限、canonical=false、型錄/庫存/其他居民資料、IAM或公告正式金鑰。代理不發布任何正式公告。

## 精確核准清單

1. **備份與差異前置**：正式Rules仍必須是83d9fa97-0526-4f4d-946e-78bd7bfc0eb9/LF087ac6b7...，Hosting仍為release1796103803805000/version1c1f610ae792cc03，runtime仍step1210-weather、同映像67b8de5b...。保存Rules/服務配置（只Secret引用，不讀payload）及Hosting回滾資訊。若他組已改，停止差異部分重審。
2. **獨立控制文件**：create-only建立admin_deployment_policies/production-notice，schemaVersion(int)=1、enabled(bool)=false、approvalId(string)=prod-notice-20261201-demo、expiresAt(timestamp)=2026-12-02T15:59:59Z（台灣12/2 23:59:59）。現查文件不存在；若建立前已存在，不覆蓋。只運維管理，正常client不可寫。業務production-writer文件不改。
3. **公告Rules**：部署現有完整候選admin_server/docs/drafts/step126_notice.rules.candidate，LF SHA256 5a80732c29cbfbd46c883224c94af954cb2ff98642e811b6a9d63f5cac1036c2；保留目前16個非公告區塊、既有庫存/實收保護與receipts。gate關閉先阻擋所有工具新發布/更正/撤回。注意同時取消舊工具刪wire權限，既有公告不被刪除、既有接收仍可進行。
4. **Cloud Run配置**：重用已驗證映像67b8de5b44b24d13a8eefad7a4976a302ae2ed4b8f8709935150edcae673ed58，不Linux Build。新增DEPLOYMENT_PRODUCTION_NOTICE_ENABLED=true、DEPLOYMENT_NOTICE_APPROVAL=prod-notice-20261201-demo、DEPLOYMENT_NOTICE_UNTIL=2026-12-02T15:59:59Z；legacy ADMIN_NOTICE_PUBLISHING_ENABLED仍false。Reader/Writer身分、CWA Secret引用、業務期限、canonical=false均原樣。先無正式流量候選（若驗tag用短tag避免46字元限制）、驗READY/Auth/gate=false能力後才切業務服務流量；不是新增SA或擴權。
5. **Hosting配置**：發布本輪已測的ADMIN_PRODUCTION_NOTICE=true / production-readwrite Web候選，保留原UI、同源/api與安全headers。只--only hosting、site=hucares-admin；/api仍指向既有business服務，沿service-wide rewrite不加自動pinTag；備援Reader站台不動。核對新Web main.dart.js SHA、專案、角色、能力與業務正常，公告仍因gate=false不可發。
6. **最後啟用**：本人確認APK新公鑰、測試帳號與正式環境廣播範圍之後，運維以updateTime CAS只將notice gate enabled=true；核對schema/approval/expiry完全相符。到期後Rules/能力都拒絕新公告，不自動撤回已發布公告。本輪只提案，未啟用；不附帶授權代理發廣播或任何公告。

公告簽章/加密始終在瀏覽器，Firestore commit始終用Firebase ID Token與admins角色，不能用runtime/Writer SA執行。沒有私鑰上傳/Secret設定/金鑰重生。前端2則/每則5裝置及Rules預算不改，不保證其他管理工具的每日配額或同Token工具隔離。

## 放行後驗證與停止條件

先核對缺Token/非管理員、gate=false/到期拒絕與正常能力讀取；正式負向驗證不建立虛構公告pair，使用已有Emulator正反向證據及安全讀取。實際簽章公告由本人另行核准並親自發布，不能拿合成/空資料說真機已通過。遇任何未授權讀寫、跨project或業務gate改動，先關公告gate、停止切換，保留業務Writer安全狀態。

## 回滾

優先只將production-notice.enabled=false（CAS），即使舊瀏覽器持有能力或舊Python仍無法新發布；保留強化Rules、既有公告、回條與取代鎖。必要時Hosting恢復目前本輪前version1c1f610ae792cc03並讓服務恢復step1210-weather/公告flag=false，業務Writer照常有效。沒有逆轉真實庫存或刪公告。

**不要自動回舊business-only Rules**：它不檢查notice gate，會重新允許舊Python發布及刪wire。Rules回退必須另作安全處置/確認；單純關UI或新gate不足以保障舊Rules。若Rules本身出現問題，先保留gate關閉，從備份比對採公告區塊最小修正，不覆蓋他組新改動。

## 仍待人工

實際APK checksum/commit、新公鑰、測試居民noticePublicKey及Gateway/BLE路徑；全體廣播可能到所有登入Gateway與BLE裝置，無可靠測試受眾隔離時先只做指定對象。新公鑰舊公告相容性限制保留；Android/BLE成功不能由本機測試替代。Python不含鎖的更正/撤回被拒絕，不妨礙Flutter合法鎖操作，但不能將「只用Flutter」稱為品牌強制限制。

確認後可連續執行1～5；第6須已確認APK與廣播測試範圍，並由本人授權啟用。全程不自動發布任何正式公告，不延長12/2期限。
