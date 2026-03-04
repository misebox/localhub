## localhub ワークフロー

### 基本ルール
- Issue/Review の操作は `lh` コマンドを使う。`.localhub/` 内のファイルを直接読み書きしない
- `lh` コマンドの出力を読んで、次のアクションを判断する
- `git push` はユーザーの明示的な指示がある場合のみ

### Issue フロー
1. `lh issue create "タイトル"` で Issue 作成 + ブランチ切り替え
2. 修正作業
3. `lh review start --issue N` でレビュー開始
4. レビュー結果を確認
5. ユーザーの指示で `lh issue close N`

### レビューフロー
1. `lh review start` でレビュー開始 (diff 保存)
2. `lh review add <id> security "指摘内容"` で各視点の指摘を追加
3. `lh review verdict <id> approve` で完了

### メモリ
- 学んだパターンは `lh memory add "パターン" --context "文脈"` で記録
- タスク開始前に `lh memory search "キーワード"` で過去のパターンを確認
