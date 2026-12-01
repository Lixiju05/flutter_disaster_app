# Production Reader 精確回滾資訊

所有指令為後續必要時的方案，本輪未執行回滾。Project 必須為 bitchat-android-disaster-app，region asia-east1，service hucares-admin-production。

- 現行 Reader：hucares-admin-production-00002-24l；先前 Reader 00001-scz 不含 CWA Secret 接線。映像 digest 同為 sha256:ebad8f30b3150402925af840b985f067d627b8fe91403295b543066b0e4bdcd4。
- 只退回上一 Reader revision：

```powershell
gcloud run services update-traffic hucares-admin-production --project=bitchat-android-disaster-app --region=asia-east1 --to-revisions=hucares-admin-production-00001-scz=100
```

- 緊急收回公開後端（只移除本次新增 service-level binding）：

```powershell
gcloud run services remove-iam-policy-binding hucares-admin-production --project=bitchat-android-disaster-app --region=asia-east1 --member=allUsers --role=roles/run.invoker
```

- Hosting 當前 release sites/bitchat-android-disaster-app/releases/1796051109844000，version sites/bitchat-android-disaster-app/versions/e525d9578845d39f。發布前 releases=0，沒有先前內容可直接 rollback；不要假造「退回舊網站」命令。若必須撤下首次發布，需明確核准 Hosting 停用／替換方案；公開後端可先收回，使應用無法取得業務資料。
- 保留 revision／image／source manifest／Secret 版本及稽核，不以刪除業務資料或全域清空作回滾。Reader 本輪沒有正式業務寫入可回補，不接觸公告私鑰。
- Runtime Reader 代入權如需撤回，只移除 Reader SA 上 member=production-runtime 的 TokenCreator；不可修改原 Reader viewer 或其他人的 binding。CWA 如需停用可切回 00001-scz，不刪憑證或本機 DPAPI。
