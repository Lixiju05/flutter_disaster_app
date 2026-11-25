# STEP 8.20：已核准14份文件，一次執行

**已完成，勿重跑新增部分。** 使用者已執行本文件指令；最新本機收據created_and_verified、28項剩餘查詢有資料成功、未驗證/缺索引/錯誤0，已核對並結束STEP 8。下方執行前說明/未確認Writer路徑是歷史紀錄，保留供追溯，不能視為現在仍需執行。見 [最終報告](step8_20_backend_acceptance.md)。14份資料繼續保留，不cleanup。

使用者已核准原提案全部14份文件，只限 hucares-staging/(default)。保留原提案 approved:false 作為不可自動執行的原始文件；CLI 的 --approve-project 才是本次明確執行參數。程式固定提案內容SHA-256，欄位、數量或專案一旦改變即拒絕，不接受任意Seed檔案。

## 本工具環境的實際狀態

Reader ADC 路徑已確認；工具環境未保留 STAGING_WRITER_ADC，已知 staging 設定目錄未找到獨立 Writer ADC 的位置。沒有用 Reader 代替 Writer、沒有遍搜個人憑證、沒有刷新ADC或執行雲端新增/查詢；因此**尚未證實14個路徑不存在、尚未建立、尚未完成補驗**。若由操作人員執行，請用先前成功Writer驗收所用的既有Writer ADC檔案，不重新登入、不建立新憑證。

## 安全行為

- bin/firebase_staging_seed820.dart：單一用途入口，沒有正式Server、SQLite、Auth帳號、Rules、IAM、索引或cleanup程式碼。驗證兩份ADC目標與quota project，沿用既有StagingConfig及共用Factory，沒有修改全域寫入旗標或ADC。
- Reader 先讀取全部14份文件；任一存在就停止。Reader/Writer不同身分。所有文件在同一個commit寫入，每筆currentDocument.exists=false，競爭出現也不能覆寫或部分成功。
- 新品項inventoryQty=0、居民delivered不入庫；不改既有庫存，不新建Auth帳號/角色。不是重跑Writer業務測試。
- 成功後Reader再次核對14份完整合成欄位；外部Temp收據記錄精確路徑及狀態。原manifest不擴權、不覆寫。若結果不明，不自動重試或刪除；先保留收據檢查，不再呼叫create。
- 唯讀查詢 --scope remaining 不跑11組SOS篩選/索引、aggregation、actions、Writer/IAM/Rules測試；只保留SOS列表/必要下一頁及users/health/supply查詢。精確搜尋續頁改使用上一頁最後一筆，避免重複第一頁可見資料。

## 全新 Windows PowerShell 5.1 視窗：貼上一次

不依賴任何舊視窗變數；沒有必要設定gcloud或Auth Token，兩份ADC由明確路徑指定。Writer路徑只輸入一次，不輸入ADC內容、密碼或Token。資料保留供UI使用，不cleanup。

```powershell
$ErrorActionPreference = 'Stop'
Set-Location 'C:\Users\User\AppData\Local\Temp\hucares-firestore-reports-20261117\admin_server'
$dart = 'C:\Users\User\Flutter\flutter\bin\cache\dart-sdk\bin\dart.exe'
$readerAdc = 'C:\Users\User\.config\gcloud-hucares-staging\application_default_credentials.json'
$writerAdc = (Read-Host '先前Writer驗收成功的 STAGING_WRITER_ADC 絕對檔案路徑（不要貼憑證內容）').Trim().Trim('"')
foreach ($entry in @{dart=$dart;reader_adc=$readerAdc;writer_adc=$writerAdc}.GetEnumerator()) {
  if (-not [IO.Path]::IsPathRooted($entry.Value) -or -not (Test-Path -LiteralPath $entry.Value -PathType Leaf)) {
    throw ('Missing or non-absolute path: '+$entry.Key)
  }
}
if ($readerAdc -ieq $writerAdc) { throw 'Reader and Writer ADC must be different files' }
if (-not (Test-Path .\.dart_tool\package_config.json -PathType Leaf)) { throw 'Backend dependencies are not ready' }

# 唯一一次新增；若回報失敗，不自動重試，不繼續標示成功。
$seedText = & $dart --suppress-analytics run .\bin\firebase_staging_seed820.dart `
  --approve-project hucares-staging --database '(default)' `
  --reader-adc $readerAdc --writer-adc $writerAdc
if ($LASTEXITCODE -ne 0) { throw 'Create not confirmed; retain the receipt and do not rerun blindly' }
$seed = ($seedText -join "`n") | ConvertFrom-Json
if ($seed.status -cne 'created_and_verified' -or $seed.project -cne 'hucares-staging' -or $seed.database -cne '(default)' -or $seed.createdDocuments -ne 14 -or $seed.verifiedDocuments -ne 14) {
  throw 'Unexpected create result; do not rerun'
}
$seed | Select-Object status,createdDocuments,verifiedDocuments,stockQtyAdded,authAccountsCreated,receiptFile

# 只補驗缺少樣本的查詢，全部用Reader。即使查詢失敗也先保存新報告。
$queryText = & $dart --suppress-analytics run .\bin\firebase_staging_queries.dart `
  --project hucares-staging --database '(default)' --reader-adc $readerAdc --scope remaining
$queryExit = $LASTEXITCODE
if (-not $queryText) { throw 'No query report; created documents remain preserved' }
$query = ($queryText -join "`n") | ConvertFrom-Json
if ($query.project -cne 'hucares-staging' -or $query.database -cne '(default)' -or $query.source -cne 'live_firestore' -or $query.firestoreWrites -ne 0) {
  throw 'Unexpected query report scope'
}
$queryReport = Join-Path (Split-Path -Parent $seed.receiptFile) 'remaining_queries.json'
if (Test-Path -LiteralPath $queryReport) { throw 'Refusing to overwrite query report' }
[IO.File]::WriteAllText($queryReport,($query | ConvertTo-Json -Depth 30),[Text.UTF8Encoding]::new($false))
$query.summary | Format-List
Write-Host ('QUERY_REPORT='+$queryReport)
$required = @('sos.next_page','users.next_page','users.exact.area','users.exact.area.next_page',
  'users.exact.name.next_page','health.list','health.detail','health.sos_source_page_filter','health.next_page',
  'supply_items.next_page','supply_requests.next_page','supply_pledges.list','supply_pledges.detail','supply_pledges.next_page')
$missing = @($required | Where-Object {
  $name = $_
  -not @($query.results | Where-Object { $_.query -ceq $name -and $_.status -ceq 'success_with_data' }).Count
})
$query.results | Where-Object { $_.status -cne 'success_with_data' } | Select-Object query,status,reason,code
if ($queryExit -ne 0 -or $missing.Count -gt 0) {
  $missing | ForEach-Object { Write-Host ('NEEDS_REVIEW='+$_) }
  throw 'Some necessary queries remain unverified; no cleanup or automatic retry performed'
}
Write-Host 'Remaining necessary queries passed. This is not production or mobile end-to-end acceptance.'
```

預期第一段 created_and_verified、createdDocuments=verifiedDocuments=14、stockQtyAdded=authAccountsCreated=0。第二段 index_required=error=0，required全部success_with_data；空集合成功不能代替有資料驗收。不要重複執行新增部分；新增已成功而後續讀取失敗時，只重跑Reader那段，保留收據與14份資料。

若任何14目標原本已存在，工具拒絕而不自動當作「我們已成功建立」。需先讀收據辨識是否屬前次成功操作，再人工決定後續，不能默默覆寫或cleanup。

## STEP 9實際順序與環境

1. 交付 [API契約](backend_ui_api_contract.md) 與 [逐檔UI計畫](step9_ui_integration.md)，先核對UI組員最新提交；不覆蓋組員畫面或拍攝工作樹。
2. 先在本機 Auth 9098/Firestore 9099、demo-hucares-sos 與既有8086 Emulator後端整合登入/Bearer/DTO。完整環境變數在 [STEP 5啟動區塊](firebase_business_phase5.md)，物資再加SUPPLY_ENABLED/READS_ENABLED/WRITES_ENABLED=true、SUPPLY_SCOPE=project（僅Emulator）。Flutter從專案根目錄執行 `flutter run -d chrome --dart-define=API_BASE_URL=http://127.0.0.1:8086`。不要把 hucares-staging 設到只接受demo專案的8086入口。
3. UI依序串使用者/健康→SOS詳情與歷史/兩支處理→Dashboard→物資A模式與獨立出庫。所有處理/庫存寫入先在Emulator驗證，測試帳號/角色需位於同一Emulator；14份staging profile不是Auth帳號，不用它們登入。
4. 14份資料保留供之後staging唯讀UI驗收。現有8086是Emulator-only、目前8085不改動；尚無經核准的完整staging HTTP部署，不得把Reader查詢通過說成UI已可直接切staging。正式入口仍有SQLite啟動依賴、物資live寫入鎖與部署/TLS/角色設定待確認。
5. 後續經核准的staging HTTP環境才使用hucares-staging Auth管理員與admin_roles、Reader ADC讀取這批資料；任何staging HTTP寫入、居民手機新增/撤回/再求救及進度回傳另行驗收。通知/逆地理編碼Firebase模式尚未整合，舊義工/調度/配送追蹤入口停用，不新增這些功能。
