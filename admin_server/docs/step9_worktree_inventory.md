# STEP 9 本機工作樹盤點（2026-11-23）

唯讀盤點本管理端 Repository 已登記的六個 worktree，另確認主工作區父目錄沒有第二個管理端資料夾。這不是對整台電腦所有 Repository 或其他組員電腦的掃描。以下為文件更新前的 `git status --porcelain=v1 -uall` 完整路徑快照；未讀取資料庫/備份內容、憑證或未知檔案內容。

UI 已依使用者補充 fetch `origin/integration/ui-polish-merge`，遠端仍為 `9dc536a37b418a158c1b865eb0597742981fd504`。只更新遠端追蹤資訊/FETCH_HEAD，未Pull、Merge、Checkout、Reset、Commit或Push。origin/main 只列本機追蹤ref，未聲稱已fetch最新main。

| 工作樹簡稱 | HEAD/分支 | 快照變動數 | 用途/禁止覆蓋 |
|---|---|---:|---|
| 主工作區 C:/xampp/.../flutter_disaster_app | main / 55681c5 | 8 | 程式UI較舊、無未提交lib UI；有已追蹤admin.db修改及未追蹤備份/未知檔案，全部保留，不作搬移來源 |
| hucares-filming-ui-20261119 | detached / 9dc536a | 9 | 組員UI同基底，但SOS Dialog/Widget Test及7個generated檔案有本機修改；拍攝版凍結，不修改/搬入整合 |
| hucares-firestore-reports-20261117 | integration/firestore-health-sos-readonly-20261117 / 6f4f4ae | 112 | 目前後端唯一權威來源，含啟動/Schema/Auth/SOS/Supply/文件/測試大量未提交成果；UI不是最新設計 |
| hucares-notification-a8b699d-20261117 | detached / a8b699d | 6 | 舊通知安全修改副本與文件；不當作新後端來源，不清理 |
| hucares-notification-integration-20261117 | integration/notification-backend-safety-20261117 / f26c49f | 0 | 已提交通知安全修正，乾淨；不重複移植或合併 |
| hucares-notification-write-acceptance-20261117 | feature/notification-write-acceptance-20261117 / 7394b2a | 7 | 尚未提交的獨立通知驗收入口/測試/文件，不覆蓋、不混入此次UI整合 |

目前沒有本機分支實際checkout為 integration/ui-polish-merge。組員UI內容可由已fetch的Git物件唯讀取得；拍攝版只是同一基底，不能把其dirty內容當作分支已提交成果。六個worktree均無未解決衝突（diff-filter=U為空）。後續僅在明確UI檔案清單中整合，不帶入DB/備份/ADC/未知檔案/generated檔案。

## 未提交檔案完整清單

### C:\xampp\htdocs\flutter\Dart\test\disaster_APP\flutter_disaster_app

```text
 M admin_server/data/admin.db
?? admin_server/data/admin_backup_userid_fix_20261013_185118_067386_9848ac98.db
?? admin_server/data/test.sqbpro
?? admin_server/docs/full_integration_plan.md
?? devtools_options.yaml
?? h@{1}'
?? "tash show --stat --include-untracked stash@{1}"
?? "tash show --stat stash@{0}"
```

### C:\Users\User\AppData\Local\Temp\hucares-filming-ui-20261119

```text
 M lib/admin_APP/screens/emergency_page.dart
 M linux/flutter/generated_plugin_registrant.cc
 M linux/flutter/generated_plugin_registrant.h
 M linux/flutter/generated_plugins.cmake
 M macos/Flutter/GeneratedPluginRegistrant.swift
 M windows/flutter/generated_plugin_registrant.cc
 M windows/flutter/generated_plugin_registrant.h
 M windows/flutter/generated_plugins.cmake
?? test/emergency_dialog_layout_test.dart
```

### C:\Users\User\AppData\Local\Temp\hucares-firestore-reports-20261117

```text
 M admin_server/bin/admin_server.dart
 M admin_server/docs/demo_to_production_roadmap.md
 M admin_server/docs/firebase_health_reports_api.md
 M admin_server/docs/firebase_users_api.md
 M admin_server/lib/database/database_service.dart
 M admin_server/lib/services/firebase/firebase_reports_bootstrap.dart
 M admin_server/lib/services/firebase/firebase_users_bootstrap.dart
 M admin_server/lib/services/firebase/firebase_users_service.dart
 M admin_server/lib/services/firebase/firestore_health_report_reader.dart
 M admin_server/lib/services/firebase/firestore_readonly_reader.dart
 M admin_server/pubspec.lock
 M admin_server/pubspec.yaml
 M admin_server/test/demo_acceptance_test.dart
 M admin_server/test/integration_readonly_test.dart
?? admin_server/bin/firebase_business_emulator_server.dart
?? admin_server/bin/firebase_staging_acceptance.dart
?? admin_server/bin/firebase_staging_queries.dart
?? admin_server/bin/firebase_staging_seed820.dart
?? admin_server/docs/backend_ui_api_contract.md
?? admin_server/docs/examples/firebase_business_phase5.json
?? admin_server/docs/examples/firestore_supply_indexes.json.example
?? admin_server/docs/examples/firestore_supply_phase6.json
?? admin_server/docs/examples/sos_events_mock.json
?? admin_server/docs/examples/staging_sos_required_indexes.json.example
?? admin_server/docs/examples/step8_20_staging_data_proposal.json
?? admin_server/docs/firebase_business_phase5.md
?? admin_server/docs/firestore_authentication.md
?? admin_server/docs/firestore_supply_phase6.md
?? admin_server/docs/production_startup_safety.md
?? admin_server/docs/sos_events_api.md
?? admin_server/docs/sos_events_phase1.md
?? admin_server/docs/sqlite_migration_design.md
?? admin_server/docs/sqlite_schema_contract.md
?? admin_server/docs/staging_acceptance_runbook.md
?? admin_server/docs/staging_auth_setup.md
?? admin_server/docs/staging_cloud_acceptance.md
?? admin_server/docs/staging_query_acceptance.md
?? admin_server/docs/staging_rules_readiness.md
?? admin_server/docs/step7_integration_acceptance.md
?? admin_server/docs/step7_remaining_apis.md
?? admin_server/docs/step8_19_indexes_ready_20261123.json
?? admin_server/docs/step8_19_query_acceptance_report_20261123.json
?? admin_server/docs/step8_20_approved_run.md
?? admin_server/docs/step8_20_backend_acceptance.md
?? admin_server/docs/step9_ui_integration.md
?? admin_server/lib/database/production_database.dart
?? admin_server/lib/database/sqlite_schema_contract.dart
?? admin_server/lib/services/firebase/firebase_admin_auth.dart
?? admin_server/lib/services/firebase/firebase_admin_bootstrap.dart
?? admin_server/lib/services/firebase/firestore_client_factory.dart
?? admin_server/lib/services/firebase/firestore_dashboard.dart
?? admin_server/lib/services/firebase/staging_acceptance.dart
?? admin_server/lib/services/firebase/staging_business_check.dart
?? admin_server/lib/services/firebase/staging_queries.dart
?? admin_server/lib/services/firebase/staging_readiness.dart
?? admin_server/lib/services/firebase/staging_rules_check.dart
?? admin_server/lib/services/sos/firestore_sos_event_store.dart
?? admin_server/lib/services/sos/sos_bootstrap.dart
?? admin_server/lib/services/sos/sos_event.dart
?? admin_server/lib/services/sos/sos_event_service.dart
?? admin_server/lib/services/sos/sos_event_store.dart
?? admin_server/lib/services/sos/sos_page_token.dart
?? admin_server/lib/services/sos/sos_read_dto.dart
?? admin_server/lib/services/supply_firestore/firestore_supply_store.dart
?? admin_server/lib/services/supply_firestore/supply_bootstrap.dart
?? admin_server/lib/services/supply_firestore/supply_service.dart
?? admin_server/lib/services/supply_firestore/supply_store.dart
?? admin_server/test/emulator/firebase_auth_step7.json
?? admin_server/test/emulator/firebase_business.json
?? admin_server/test/firebase_admin_auth_test.dart
?? admin_server/test/firebase_auth_live_emulator_test.dart
?? admin_server/test/firebase_business_emulator_test.dart
?? admin_server/test/firebase_business_http_test.dart
?? admin_server/test/firebase_business_test.dart
?? admin_server/test/firestore_client_factory_test.dart
?? admin_server/test/firestore_supply_emulator_test.dart
?? admin_server/test/firestore_supply_handling_test.dart
?? admin_server/test/firestore_supply_http_test.dart
?? admin_server/test/firestore_supply_rest_test.dart
?? admin_server/test/firestore_supply_service_test.dart
?? admin_server/test/production_startup_test.dart
?? admin_server/test/sos_contract_test.dart
?? admin_server/test/sos_emulator_test.dart
?? admin_server/test/sos_event_service_test.dart
?? admin_server/test/sos_firestore_store_test.dart
?? admin_server/test/sos_http_test.dart
?? admin_server/test/sos_reads_rest_test.dart
?? admin_server/test/sos_reads_test.dart
?? admin_server/test/sqlite_schema_contract_test.dart
?? admin_server/test/staging_acceptance_emulator_test.dart
?? admin_server/test/staging_acceptance_test.dart
?? admin_server/test/staging_auth_powershell_test.dart
?? admin_server/test/staging_auth_prerequisites_test.dart
?? admin_server/test/staging_preflight_powershell_test.dart
?? admin_server/test/staging_queries_test.dart
?? admin_server/test/staging_readiness_test.dart
?? admin_server/test/staging_rules_check_test.dart
?? admin_server/test/staging_seed820_test.dart
?? admin_server/test/staging_sos_indexes_powershell_test.dart
?? admin_server/test/staging_tool_powershell_test.dart
?? admin_server/test/step7_firestore_emulator_test.dart
?? admin_server/test/step7_read_integrations_test.dart
?? admin_server/test/step8_20_handoff_contract_test.dart
?? admin_server/test/support/firebase_admin_fixture.dart
?? admin_server/test/support/memory_sos_store.dart
?? admin_server/test/support/memory_supply_store.dart
?? admin_server/test/support/sos_emulator_fixture.dart
?? admin_server/test/support/sqlite_schema_fixture.dart
?? admin_server/tool/staging_acceptance.ps1
?? admin_server/tool/staging_auth.ps1
?? admin_server/tool/staging_preflight.ps1
?? admin_server/tool/staging_sos_indexes.ps1
```

### C:\Users\User\AppData\Local\Temp\hucares-notification-a8b699d-20261117

```text
 M admin_server/bin/admin_server.dart
 M admin_server/lib/services/notifications/notification_service.dart
 M admin_server/test/notification_http_test.dart
 M admin_server/test/notification_service_test.dart
?? admin_server/docs/full_integration_plan.md
?? admin_server/test/notification_safety_test.dart
```

### C:\Users\User\AppData\Local\Temp\hucares-notification-integration-20261117

```text
(clean)
```

### C:\Users\User\AppData\Local\Temp\hucares-notification-write-acceptance-20261117

```text
 M admin_server/docs/notifications_api.md
?? admin_server/bin/notification_write_acceptance_server.dart
?? admin_server/docs/notification_write_acceptance.md
?? admin_server/lib/services/notifications/notification_acceptance.dart
?? admin_server/lib/services/notifications/notification_acceptance_server.dart
?? admin_server/test/notification_acceptance_sos_test.dart
?? admin_server/test/notification_acceptance_test.dart
```
