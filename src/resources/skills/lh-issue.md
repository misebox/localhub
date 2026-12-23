以下の手順で issue を操作する:

引数が指定されている場合、その内容に基づいて操作を判断する。

- 作成: `lh issue create "タイトル" --body "説明" --type <種類>`（ブランチは作らない。依存は `--depends 3,5`。タイトルが日本語ならブランチ名用に `--slug email-limit` を付ける）
- 種類: 作成時に必ず `--type` を付ける。
  - `bug`: 期待どおりに動かないものを直す。原因を探すことも含む
  - `feature`: 動作を足す、変える。速くすることも含む
  - `refactor`: 動作を変えずにコードを変える
  - `design`: どう作るかを決める
  - `docs`: 決まったことを文章にする
  - `test`: テストを足す、直す
  - `chore`: 依存関係、CI、ビルドスクリプト、環境
  - `research`: 情報を集める（bug の原因を探すのは `bug`）
  - `appearance`: 見た目だけを変える。動作は変えない（色、余白、レイアウト、CSS）
- 種類の変更: `lh issue edit <id> --type <種類>`（`--type ""` で未分類に戻す。誰でも変えられる）
- ラベル: ユーザーが自分の軸で issue をまとめるもの。`lh issue edit <id> --add-label <名前>` / `lh issue edit <id> --remove-label <名前>`（重ねると複数。作成時は `--label <名前>`）。`lh label list` にあるものを使い、頼まれない限り新しいラベルを作らない
- ファイルから作成: `lh issue create --file <path>` / まとめて `lh issue import <file>...`（1 行目の `# タイトル` がタイトル。直後の `type: bug`、`depends: 3,5`、`parent: 3`、`slug: ...` 行は任意。残りが本文。`--dry-run` で作成前に確認）
- 一覧: `lh issue list`（open。blocked も含む）/ `lh issue list --state closed` / `lh issue list --state all` / 種類で絞る: `lh issue list --type bug`（未分類は `--type none`）/ ラベルで絞る: `lh issue list --label UI`（重ねるとすべてを持つもの）
- 表示: `lh issue show <id>`
- 編集: `lh issue edit <id> --title "..." --body "..."`（自分が書いたものだけ）/ 編集前の文章: `lh issue history <id>`
- 依存の追加: `lh issue edit <id> --add-depends 3,5` / 解除: `--remove-depends 3,5`
- 関連 issue（依存はしない）: `lh issue edit <id> --add-related 3,5` / 解除: `--remove-related 3,5`
- parent（大きな issue を sub-issue に分ける）: `lh issue edit <id> --parent 3` / 外す: `--parent ""`。parent の側から: `lh issue edit 3 --add-sub-issue 5,6` / 外す: `--remove-sub-issue 5`（別の parent の下にあれば移る）。作成時は `--parent 3`。parent は 1 つだけ。sub-issue を閉じても parent は閉じない。sub-issue がある issue は削除できない
- 依存、関連、parent、sub-issue、ラベル、`--title`、`--body`、`--type` は 1 回の `lh issue edit` でまとめて変えられる
- 着手: `lh issue start <id>`（ブランチを作って切り替える。依存先が閉じていないと止まる。`--worktree` で `.localhub/worktrees/` に worktree を作る。2 つ目のブランチは `--branch <名前>`）
- 既存ブランチを紐づける: `lh issue link <id> <branch>` / 解除: `lh issue unlink <id> <branch>`（ブランチは消えない）
- ブロック: `lh issue block <id> "理由"` / 解除: `lh issue unblock <id>`
- コメント: `lh comment add <id> "本文"` / 返信: `lh comment reply <id>.<n> "本文"` / リアクション: `lh comment react <id>.<n> ok`
- ファイルの添付: `lh attach <id> <file>...`（出力された Markdown を本文やコメントに貼る）
- 閉じる: `lh issue close <id>` / 開き直す: `lh issue reopen <id>`。proposal を `lh pr merge <id>` でマージすると、紐づく issue も閉じる
- 削除: `lh issue delete <id>` / コメントの削除: `lh comment delete <id>.<n>`（自分が書いたものだけ）

$ARGUMENTS
