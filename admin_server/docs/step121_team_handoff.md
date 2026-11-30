# 團隊交接

架構：Flutter Web → Dart HttpServer → Firebase Auth／Firestore。雲端不初始化SQLite；SQLite只保留獨立相容入口。八頁為指揮中心、用戶、救難、緊急事件、健康、物資、災害資訊、訊息通知。

環境：Emulator demo-hucares-sos，Auth9098／Firestore9099、展示DB puli-demo。8086／8091與最新8089／8094分開；8087／8092正式Reader、8088／8093 Staging預設Reader。不要動8085。

工具：Dart3.11.1、匹配Flutter SDK、Node／Java／Firebase CLI、Python（對照測試用cryptography50.0.2）。使用PATH或顯式參數，不依賴原使用者Temp路徑。CARES_MESH_SOURCE指定獨立唯讀通訊組原始碼，其tools/admin-notice須含notice_format.py、admin_notice_tool.py、firebase_rest.py；CARES_TEST_PYTHON指定venv python。對照為既有凍結檔案，不聲稱重新查證最新版main。

完整後端：設定SOS_TEST_EMULATOR_HOST=127.0.0.1:9099、FIREBASE_AUTH_EMULATOR_HOST=127.0.0.1:9098後，admin_server內 dart test --concurrency=2。完整Flutter另加STEP9_LOCAL_EMULATOR_TEST=true；不設STEP112B/C雲端核准變數。controlled Hosted另用明確staging profile與合法run格式跑step115bplus_hosted_test.dart。

真機交接：核對APK commit、project/default、測試帳號，至少求救／中繼／Gateway三機；線上健康與SOS、互助、需求捐贈；斷網BLE重送、舊包與無GPS；雲端Reader核對來源／時間／驗章。公告須另核准正式或Staging目標、測試key、公鑰、裝置與實驗窗口；發布不等於送達。

API：backend_ui_api_contract.md、supply_pledge_receipt_api.md。所有管理操作需Bearer、角色、expectedVersion與clientRequestId；成功重新讀詳情。A模式不扣庫存、實際出庫才扣、實際實收才加；居民status獨立。最新部署由既有deploy範例與step113配置文件進行另行審查，回滾先關gate／撤Writer再切Reader，不刪稽核。
