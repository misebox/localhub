以下の手順でマルチ視点コードレビューを実行する:

1. `lh review start` を実行してレビューを開始する
2. diff.patch の内容を確認する (`lh review diff <id>`)。start が「Unresolved findings of earlier reviews」を出したら、同じ issue の前の review の未解決の指摘なので、今回の diff で直っているか確かめ、直っていれば `lh review resolve <前の review id> <指摘 ID> --in <id> --note "どう直ったか"` で resolve する（指摘 ID は `security.2` の形）。直さないと判断した指摘には `lh review reply <前の review id> <指摘 ID> "理由"` で理由を書き、resolve は人間に任せる。指摘の下の返信（`|` で始まる行）も読む
3. 3 つの視点でレビューし、結果を lh に記録する。特定の箇所への指摘には `--at <ファイル>:<行>` を付ける（行は変更後のファイルの行番号。ファイル全体なら `--at <ファイル>`）:
   - Security: `lh review add <id> security "指摘内容" --at src/a.zig:42`
   - Performance: `lh review add <id> performance "指摘内容"`
   - Style: `lh review add <id> style "指摘内容"`
   - 指摘の中で別の箇所に触れるときは `@src/b.zig:10-20`（レビュー中のブランチ）、`issue#3`、`review#2` と書く。ブラウザでリンクになる
4. `lh review verdict <id> approve|request-changes` で判定する
5. 人間には `lh review show <id>`（ターミナル）か `lh review show <id> --web`（ブラウザ）で確認できると伝える

$ARGUMENTS
