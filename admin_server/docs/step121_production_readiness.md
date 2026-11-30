# 正式部署條件

本輪僅本機整理與唯讀查證，沒有雲端交易、部署、IAM／Rules／索引變更。正式及Staging維持唯讀，公告停用。Android／BLE仍待人工，合成回條不等於手機已讀。

正式專案bitchat-android-disaster-app需合法Owner批准Hosting／Run／Billing、最小Runtime SA、Reader／Writer分離、正式Auth與管理員角色、Rules／索引、CWA Secret與公開信任key。不得只改project字串或用合成manifest作永久授權。

目前Staging Reader 00007-hes、gate=false、Writer代入權撤回，沒有以SA發布Notice。既有雲端證據不是本輪新交易。現行runtime閉包與既有Linux image相同；本輪變更為測試、工具可攜性及文件，不宣稱已部署新Git commit。

部署或公告真機發送必須另行授權；不能用CORS當Auth。

## STEP 12.3 B 更新

正式 Reader 已按本輪獨立授權部署，Billing 已連結、預算已建立；精確資源與實際／待驗項見 step123b_acceptance.md。合法管理員登入／八頁及三個 SOS 索引仍待補驗／核准；原 Writer／公告門檻不因 Reader 上線而解除。
