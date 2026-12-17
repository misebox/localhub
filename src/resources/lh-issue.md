以下の手順で issue を操作する:

引数が指定されている場合、その内容に基づいて操作を判断する。

- 作成: `lh issue create "タイトル" --body "説明"`（ブランチは作らない。依存は `--depends 3,5`。タイトルが日本語ならブランチ名用に `--slug email-limit` を付ける）
- ファイルから作成: `lh issue create --file <path>` / まとめて `lh issue import <file>...`（1 行目の `# タイトル` がタイトル。直後の `depends: 3,5` と `slug: ...` 行は任意。残りが本文。`--dry-run` で作成前に確認）
- 一覧: `lh issue list` / `lh issue list --all` / `lh issue list --blocked`
- 表示: `lh show <id>`
- 編集: `lh edit <id> --title "..." --body "..."`（自分が書いたものだけ）/ 編集前の文章: `lh history <id>`
- 依存の変更: `lh issue depends <id> 3,5`
- 関連 issue（依存はしない）: `lh issue relate <id> <id>...` / 解除は `lh issue unrelate <id> <id>...`
- 着手: `lh issue start <id>`（ブランチを作って切り替える。依存先が閉じていないと止まる。`--worktree` で `.lh-worktrees/` に worktree を作る。2 つ目のブランチは `--branch <名前>`）
- 既存ブランチを紐づける: `lh issue link <id> <branch>`
- ブロック: `lh issue block <id> "理由"` / 解除: `lh issue unblock <id>`
- コメント: `lh comment <id> "本文"` / 返信: `lh reply <id>.<n> "本文"` / リアクション: `lh react <id>.<n> ok`
- ファイルの添付: `lh attach <id> <file>...`（出力された Markdown を本文やコメントに貼る）
- 閉じる: `lh close <id>` / 開き直す: `lh reopen <id>`。proposal を `lh pr merge <id>` でマージすると、紐づく issue も閉じる
- 削除: `lh delete <id>` / コメントの削除: `lh delete <id>.<n>`（自分が書いたものだけ）

$ARGUMENTS
