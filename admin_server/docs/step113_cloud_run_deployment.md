# STEP 11.3 Cloud Run 部署與回滾草案

未部署；未建立Artifact Registry、Cloud Run、SA、IAM或付費資源。以下操作均需後續明確核准，不能在本輪執行。

## 建置與啟動

`deploy/Dockerfile` 採Dart 3.11.1 SDK多階段AOT、scratch runtime及非root UID65532；只複製backend pubspec／lock／lib／兩個入口。根`.dockerignore`先拒絕全部，再允許必要Dart來源，最後排除ADC、DB、key、token檔。保留合法`sos_page_token.dart`，不能用廣泛`*token*`排除原始碼。

容器不帶SQLite執行資料、Git歷史、備份、DPAPI、正式／測試私鑰、截圖、Flutter產物或任何本機ADC。無Docker／Podman工具，**本輪沒有實際建置Linux映像、拉取base image、容器啟動、驗證image digest或漏洞掃描**。Windows AOT編譯與獨立程序測試不等於容器實跑。

取得工具安裝及網路下載核准後，本機可使用：

```powershell
# DRAFT，未執行；工作樹根目錄
# docker build --pull -f deploy/Dockerfile -t hucares-admin:step113 .
# docker run --rm --read-only --cap-drop ALL --security-opt no-new-privileges:true `
#   -p 127.0.0.1:8089:8080 --env-file <reviewed-public-env-file> hucares-admin:step113
```

普通本機Docker沒有Cloud Run metadata，不能掛本機ADC冒充雲端測試。此時metadata模式應安全拒絕。容器預驗須另核准隔離的metadata Mock harness／專用測試容器網路或Staging Cloud Run；目前未做，不能把啟動拒絕稱為成功連線。沒有把host Docker port映射當作合法Emulator身份證據。

容器綁0.0.0.0:$PORT；Cloud Run負責TLS終止，本程式提供HTTP/1。非容器新入口僅127.0.0.1。啟動先驗完整配置、身分與DB、建立Reader及Service，然後才bind及輸出READY。失敗不開Port、不建替代DB。參考[容器契約](https://docs.cloud.google.com/run/docs/container-contract)。

SIGTERM／SIGINT：先撤ready／停收新連線，排空已接請求最多6秒，最後關HTTP與Auth／Firestore clients。未確定commit結果的寫入不可換requestId重做；必須用原idempotency key對帳。Cloud Run停止寬限與未完成交易仍需Linux／雲端實測。

`/healthz`只驗程序存活，`/readyz`表示已完成初始化且未關閉；不會每次probe讀取居民資料／Firestore，不承諾外部服務永不故障。下游故障由業務API回503/504，不回空集合。可設HTTP startup/readiness→/readyz、liveness→/healthz；詳[健康檢查](https://docs.cloud.google.com/run/docs/configuring/healthchecks)。

## Runtime 身分與IAM（只草案）

1. 建議新runtime SA無Firestore資料角色；metadata token僅作固定目標SA impersonation來源，實際project／email與環境必須一致。
2. 在**指定Reader SA資源**授予runtime `roles/iam.serviceAccountTokenCreator`，不在整個專案授予。Reader既有權限不擴大。未核准Writer時完全不授予其TokenCreator。
3. 未來Writer獨立SA／client，限定必要datastore entities get/list/create/update及交易權限，避免delete、IAM、索引管理、Auth帳號管理。具體custom role必須依既有Staging結果與官方permission map再審；IAM不是文件級別的Rules。
4. 啟用IAM Credentials API、部署者對runtime的actAs、Artifact Registry與Cloud Run操作權限皆需另核准。沒有建立SA或下載JSON key。
5. Reader只讀HTTP GET／runQuery／batchGet／aggregation；Writer額外限制原子commit的業務collection／子集合、拒絕Notice／roles／users、delete／batchWrite、跨專案body引用。Service仍逐請求驗管理員，不能只信任SA。
6. Admin Notice維持瀏覽器Firebase使用者＋Rules，私鑰僅當前分頁記憶體。Runtime SA不可代簽或代發。

參考[SA impersonation](https://docs.cloud.google.com/iam/docs/service-account-impersonation)、[Firestore IAM](https://firebase.google.com/docs/firestore/security/iam)。Runtime Reader／Writer獨立metadata流程本輪只Mock驗證，尚未Cloud Run驗證。

## 未執行的部署指令草案

先選定既有Firestore區域可配合的Cloud Run／Hosting rewrite支援區域、專用Hosting site與明確project，核准費用及IAM後才建立資源。`${...}`不是現有資源名稱；環境範例的REPLACE值未填不得部署。

```powershell
# DRAFT ONLY；沒有自動建立Registry或上傳image。
# gcloud run deploy <approved-service> --project=<approved-project> --region=<approved-region> `
#   --image=<approved-registry-image-at-reviewed-digest> `
#   --service-account=<approved-runtime-sa> --port=8080 `
#   --env-vars-file=deploy/<reviewed-mode>.env.yaml `
#   --min-instances=0 --max-instances=1 --concurrency=8 --timeout=55s `
#   --startup-probe='httpGet.path=/readyz,httpGet.port=8080,periodSeconds=5,timeoutSeconds=2,failureThreshold=24' `
#   --liveness-probe='httpGet.path=/healthz,httpGet.port=8080,periodSeconds=30,timeoutSeconds=2,failureThreshold=3' `
#   --no-traffic --no-allow-unauthenticated
```

先私有無流量revision驗證；這個草案**尚不能供瀏覽器Hosting呼叫**。Firebase Hosting標準rewrite需允許Cloud Run invocation；公開invoker／ingress配置必須另審核，不可把Firebase ID Token當Cloud Run IAM Token。若選公開HTTP invocation，所有業務資料仍由本程式Firebase Auth＋角色保護，健康檢查與有界登入代理不授予資料權。每實例20次／分鐘登入限流不能取代跨實例／邊界防護；Cloud Armor／LB等額外資源涉及費用，先評估，不建立。

不信任Forwarded／X-Forwarded-*作為身分或CORS判斷。錯誤僅code，不記錄body、UID、姓名、GPS、Token、密碼或stack。Cloud Run access logs與保留期需正式審查；API只使用固定路徑、不放個資query。

## 部署與回滾順序

保留現有版本digest、環境、服務revision與Hosting release→新revision無流量→IAM／Auth／CORS／只讀驗收→人工核准少量流量→再核准正式流量。健康失敗或異常時把traffic改回舊revision，Hosting回舊release；使用pinTag讓兩者成對驗證。回滾不回寫Firestore、不回補庫存、不改Rules／索引或刪資料；既有idempotency與未知commit結果仍須對帳。Rules/IAM回滾是另批核准操作，不隨程式自動執行。

## 費用與維護

建議小型Firebase Hosting＋單一Cloud Run服務，免自行管理VM；代價為需Billing與監測、容器建置／Registry儲存、Firestore讀取／聚合／網路、Secret Manager及日誌的可能費用。min=0與max=1只是建議容量，不保證零費用或符合SLA。確切區域、用量、現有免費額度與帳戶方案尚未確認；不可承諾免費。參考[Cloud Run計費](https://cloud.google.com/run/pricing)、[Hosting＋Cloud Run](https://firebase.google.com/docs/hosting/cloud-run)。本輪實際新增付費資源為0。
