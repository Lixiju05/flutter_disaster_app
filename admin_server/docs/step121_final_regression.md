# 完整回歸

後端完整891通過，Flutter一般193通過／18限定模式或授權跳過。首次失敗證據保留本機；修正後完整重跑，不用單次重跑掩蓋失敗。

修正：Hosted七項只在明確controlled profile執行；三個物資Widget斷言更新為完成處理／合併待收貨／實物確認checkbox，仍驗證不自動入庫。兩個多啟動測試給有限總時限，保留每次30秒啟動及5／10秒HTTP限制；控制suite併發，兩套完整測試循序執行。

Pure Emulator fixture不再依賴2026年到期manifest；Python對照可設定CARES_TEST_PYTHON、CARES_MESH_SOURCE，保留舊快取相容，不修改通訊組repo。

Linux本輪不新建置：無Docker且未授權Cloud Build。沿用Build 5122509c-2b61-4a65-aab5-2c52c15dda32的實際Linux AOT／非root驗收；當前66檔閉包SHA全部相同，image sha256:3b90fd79bf3bc7c4d38980dc4992369bf6d357c235a387d6b6ccf08cdfd08b3c。不能說本輪重新執行Linux建置。Web只本機build，不部署。

未啟用兩項雲端交易opt-in及會修改既有展示資料的測試；模式專用案例另列。尚未真機測試。

最終：controlled Hosted7通過；後端analyze 0error/0warning/309info，Flutter 0error/22既有warning/591info（exit2為lint，非error）；Web release成功；6個本輪Dart檔格式0變更，diff check通過。雲端現況6個唯讀檢查通過，舊candidate當輪非JSON回應未冒稱403重驗成功；gate=false／Writer binding已撤回獨立確認。
