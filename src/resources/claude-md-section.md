## localhub ワークフロー

### 基本ルール
- Issue/Review の操作は `lh` コマンドを使う。`.localhub/` 内のファイルを直接読み書きしない
- 設定は `lh config get` / `lh config set <key> <value>` で確認・変更する
- `lh` コマンドの出力を読んで、次のアクションを判断する
- `git push` はユーザーの明示的な指示がある場合のみ

### Issue フロー
1. `lh issue create "タイトル" --body "説明"` で Issue 作成（ブランチはまだ作らない）
2. `lh issue start N` でブランチを作って切り替え、修正作業
3. `lh review start --issue N` でレビュー開始
4. レビュー結果を確認
5. ユーザーの指示で `lh review merge <review id>`（approve 済みのレビューのブランチをマージし、issue を close する）

### 自律作業サイクル
1. `lh issue list` で未着手の issue を確認（`waits for #N` が付いたものは依存先が閉じるまで着手しない）
2. issue を選んで `lh issue show <id>` で内容把握し、`lh issue start <id>` で着手
3. 実装 → テスト → `lh review start --issue N`
4. レビューが approve なら `lh review merge <review id>`
5. 3回行き詰まったら `lh issue block <id> "理由"` → 次の issue へ
6. 進捗は `lh issue comment <id> "状況"` で記録

### レビューフロー
1. `lh review start` でレビュー開始 (diff 保存)
2. `lh review add <id> security "指摘内容"` で各視点の指摘を追加
3. 前の review の未解決の指摘（start と `lh review show` が出す）が直っていれば `lh review resolve <前の id> <指摘 ID> --in <id>`
4. `lh review verdict <id> approve` で完了

### メモリ
- 学んだパターンは `lh memory add "パターン" --context "文脈"` で記録
- タスク開始前に `lh memory search "キーワード"` で過去のパターンを確認
