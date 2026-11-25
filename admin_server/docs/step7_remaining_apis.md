# STEP 7：Firebase 模式尚未遷移 API 清單

來源：目前 main HTTP type switch，減去 Firebase available 與 Supply types。origin 已 fetch；UI 已提交版本 integration/ui-polish-merge `9dc536a`，main `7394b2a`。字串引用僅證明程式存在，不代表可從導覽進入或已實際驗收。

| API（Firebase 模式 409 API_NOT_MIGRATED） | 最新可取得 UI 字串引用 |
|---|---|
| addEmergencyRequest | 未找到 |
| assignSupplyRequestVolunteer | 未找到 |
| cancelAllocation | 未找到 |
| cancelSupplyRequestClaim | 未找到 |
| claimSupplyRequest | 未找到 |
| completeSupplyRequest | 未找到 |
| createStationTransfer | 未找到 |
| dispatchSupplyRequest | 未找到 |
| getAllocations | `lib/core/repositories/admin_repository.dart` |
| getDispatches | `lib/core/repositories/admin_repository.dart` |
| getEmergencyRequestsByAdmin | `lib/core/repositories/admin_repository.dart` |
| getNotificationRecipients | `lib/admin_APP/screens/notification_page.dart` |
| getPendingSupplyRequests | 未找到 |
| getSentNotifications | `lib/admin_APP/screens/notification_page.dart` |
| getStationTransfers | 未找到 |
| getStations | 未找到 |
| getVictimDashboard | 未找到 |
| getVolunteerClaims | 未找到 |
| getVolunteerHistory | 未找到 |
| healthReport | 未找到 |
| receiveStationTransfer | 未找到 |
| reverseGeocode | `lib/admin_APP/services/reverse_geocoding_client.dart` |
| sendNotification | `lib/admin_APP/screens/notification_page.dart` |
| shipStationTransfer | 未找到 |
| updateEmergencyStatus | `lib/core/repositories/admin_repository.dart` |

舊 allocate／dispatch／adminDispatchSupplyRequest／adminCompleteSupplyRequest 不在上述清單，因為 Supply 明確回 409 SUPPLY_WORKFLOW_CONTRACT_REQUIRED。不是已遷移成功。舊義工／跨中心調度／配送追蹤不列入後續開發，保留歷史程式與 SQLite 相容模式。
通知三支既有 API 在 Firebase 模式仍被入口阻擋，需後續核對 writer 隔離與設定契約；不新增通知功能、不因 reader 驗收就啟用通知寫入。

## A 模式舊呼叫引用

- `adminDispatchSupplyRequest`：未找到最新 UI 字串引用。
- `adminCompleteSupplyRequest`：未找到最新 UI 字串引用。
- `allocate`：`lib/core/repositories/admin_repository.dart`。
- `dispatch`：`lib/core/repositories/admin_repository.dart`。
- `updateSupplyRequestStatus`：未找到最新 UI 字串引用。
