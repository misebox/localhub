以下の手順で Issue を操作する:

引数が指定されている場合、その内容に基づいて操作を判断する。

- Issue 作成: `lh issue create "タイトル" --body "説明"`（ブランチは作らない。依存は `--depends 3,5`。タイトルが日本語ならブランチ名用に `--slug email-limit` を付ける）
- ファイルから作成: `lh issue create --file <path>` / まとめて `lh issue import <file>...`（1 行目の `# タイトル` がタイトル。直後の `depends: 3,5` と `slug: ...` 行は任意。残りが本文。`--dry-run` で作成前に確認）
- 編集: `lh issue edit <id> --title "..." --body "..."` / 依存の変更: `lh issue depends <id> 3,5` / 削除: `lh issue delete <id>`
- 着手: `lh issue start <id>`（ブランチを作って切り替える。依存先が閉じていないと止まる。`--worktree` で `.lh-worktrees/` に worktree を作る）
- 既存ブランチを紐づける: `lh issue link <id> <branch>`
- Issue 一覧: `lh issue list` / `lh issue list --all` / `lh issue list --blocked`
- Issue 表示: `lh issue show <id>`
- Issue クローズ: approve 済みのレビューは `lh review merge <review id>`（ブランチを base にマージし、紐づく issue を close する）。マージせずに閉じるなら `lh issue close <id>`
- Issue コメント: `lh issue comment <id> "メッセージ"` / 削除: `lh issue uncomment <id> <番号>`（番号は `lh issue show` に出る）
- 参照の書き方（本文・コメント・レビュー指摘で使える）: `issue#3`、`review#2`、ファイルは `@src/a.zig:10`（その issue のブランチ）、`@main:src/a.zig:10-20`（ブランチ指定）、`issue#3@src/a.zig`（issue #3 のブランチ）
- レビューの紐づけ: `lh review link <review id> <issue id>...`（複数可）/ 外す: `lh review unlink <review id> [<issue id>...]`
- Issue ブロック: `lh issue block <id> "理由"`
- Issue アンブロック: `lh issue unblock <id>`

$ARGUMENTS
