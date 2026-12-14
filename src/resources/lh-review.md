以下の手順でマルチ視点コードレビューを実行する:

1. `lh review start` を実行してレビューを開始する
2. diff.patch の内容を確認する (`lh review diff <id>`)
3. 3 つの視点でレビューし、結果を lh に記録する。特定の箇所への指摘には `--at <ファイル>:<行>` を付ける（行は変更後のファイルの行番号。ファイル全体なら `--at <ファイル>`）:
   - Security: `lh review add <id> security "指摘内容" --at src/a.zig:42`
   - Performance: `lh review add <id> performance "指摘内容"`
   - Style: `lh review add <id> style "指摘内容"`
   - 指摘の中で別の箇所に触れるときは `@src/b.zig:10-20`（レビュー中のブランチ）、`issue#3`、`review#2` と書く。ブラウザでリンクになる
4. `lh review verdict <id> approve|request-changes` で判定する
5. 人間には `lh review show <id>`（ターミナル）か `lh review show <id> --web`（ブラウザ）で確認できると伝える

$ARGUMENTS
