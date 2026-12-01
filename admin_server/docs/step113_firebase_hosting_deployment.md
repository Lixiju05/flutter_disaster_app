# STEP 11.3 Flutter Web／Firebase Hosting 草案

未執行firebase deploy；沒有覆蓋根firebase.json或既有本機Web服務。

優先使用同源 `https://<approved-site>/api` Hosting rewrite，避免跨站設定分歧；後端原樣接受/api，不假設Hosting會去掉prefix。第二方案為直接HTTPS Cloud Run `/api`，須設定精確CORS來源，不使用*或cookie型登入。

## 本機建置指令

在目前工作樹根目錄，以下只做建置，example.invalid不是真實部署站：

```powershell
.\tool\build_step113_web.ps1 -Mode production-readonly `
  -ApiOrigin 'https://api.example.invalid' -WebOrigin 'https://admin.example.invalid' `
  -Flutter "$env:USERPROFILE\Flutter\flutter\bin\flutter.bat"
.\tool\build_step113_web.ps1 -Mode staging -SameOrigin `
  -ApiOrigin 'https://staging.example.invalid' -WebOrigin 'https://staging.example.invalid' `
  -Flutter "$env:USERPROFILE\Flutter\flutter\bin\flutter.bat"
```

Hosted profile必要dart-define：ADMIN_DEPLOYMENT_MODE、ADMIN_FIREBASE_PROJECT、ADMIN_FIREBASE_DATABASE=(default)、ADMIN_API_ORIGIN、ADMIN_WEB_ORIGIN、API_BASE_URL。沒有API Key、帳密、ADC或私鑰dart-define。登入經自己HTTPS後端cloudAuth代理，回傳Token仍由後端完整驗證；refresh／logout與401/403／暫時503恢復沿用既有Session。瀏覽器只在記憶體保留Token，不增加localStorage憑證儲存。

相對/api只允許實際瀏覽器位於已核准HTTPS webOrigin，http://localhost／127.0.0.1預覽應拒絕登入，不能關閉此限制求方便。原8086／8087／8088本機profile不變；正式Hosted不接受舊Staging寫入驗收旗標。所有Hosted profile目前業務寫入與Notice發布均停用，production-readwrite配置能力尚待角色與跨組決策，不宣稱已可啟用。

輸出分別在`.dart_tool/step113/web-production-readonly`及`web-staging`，不替換build/web或8091/8092/8093正在服務的產物。本輪release產物檢查不含9098登入網址、8086預設API、synthetic-local-only、CWA憑證模式或private-key標頭；這是模式／已知模式掃描，不是任意秘密不存在的形式證明。公開Firebase識別設定與機密服務Key不同。

## Hosting 設定草案

`deploy/firebase.hosting.<mode>.json.example` 需審核後另存為部署用config，填**專用**site／serviceId／region，再明確 --project／--config。草案只含hosting，不含Rules／indexes／functions，禁止整包覆蓋既有其他組配置。

- /api與/api/** rewrite先於SPA/**→index.html；JSON POST仍送後端，不能回SPA200冒充API成功。
- API no-store，其他檔案no-cache；未雜湊的main.dart.js／bootstrap不能設immutable而保留舊環境或舊API。
- build使用pwa-strategy=none，不讓舊Service Worker快取舊後端／登入。此旗標已deprecated但目前SDK仍接受，未來升版須重新核對。
- nosniff、DENY framing、strict-origin-when-cross-origin；CSP須實測Flutter CanvasKit／Wasm、字型、OSM tiles與Firestore/Auth connect-src，不能未驗證就強制一個會破壞UI的政策；正式CSP/XSS review列阻礙。
- pinTag=true部署與rollback需成對保留Hosting release和Cloud Run revision；區域支援及tag配額仍須部署前核對。
- Firebase Hosting rewrite有60秒上限，草案後端timeout55秒；不要以自動重試非冪等寫入掩蓋超時。參考[Hosting配置](https://firebase.google.com/docs/hosting/full-config)、[Cloud Run rewrite](https://firebase.google.com/docs/hosting/cloud-run)。

```powershell
# DRAFT ONLY，尚未核准部署；REPLACE值與未驗證region不可直接執行。
# firebase deploy --project <approved-project> --config deploy/<reviewed-hosting>.json --only hosting:<approved-site>
```

兩個環境需不同site／API／project。HTTPS、CORS、Authorization轉送、API不快取、Token更新與八頁資料呈現，均須在真正Hosting＋Cloud Run網址另驗；本輪沒有實際HTTPS站台，Mock／Widget或本機HTTP不冒充正式部署成功。舊八頁版型、圖示、地圖及吉祥物未重新設計。
