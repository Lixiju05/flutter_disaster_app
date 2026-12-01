# 通訊組公開合成向量
來源 cares-mesh-app-android main 8967e912，tools/admin-notice/gen_test_vectors.py、notice_format.py。
admin_notice_vectors.json 是該版本函式原樣產生的附錄資料，沒有讀取正式私鑰。
全部固定 seed／nonce／contentKey 都是公開測試輸入，不能用來簽署正式公告。
正式公鑰表來源 tools/admin-notice/admin_public_keys.json，與公開向量公鑰不同。
admin_notice_peer.rules 是相同提交的原始 Rules，只供隔離 Emulator 專案測試；未部署正式環境。
