以下の手順でマルチ視点コードレビューを実行する:

1. `lh review start` を実行してレビューを開始する
2. diff.patch の内容を確認する (`lh review diff <id>`)
3. 3 つの視点でレビューし、結果を lh に記録する:
   - Security: `lh review add <id> security "指摘内容"`
   - Performance: `lh review add <id> performance "指摘内容"`
   - Style: `lh review add <id> style "指摘内容"`
4. `lh review verdict <id> approve|request-changes` で判定する

$ARGUMENTS
