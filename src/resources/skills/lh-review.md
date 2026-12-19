以下の手順で proposal を複数の視点からレビューする:

1. 引数で番号が指定されていなければ、今のブランチの proposal を使う。なければ `lh pr create` で作る（変更は commit しておく）
2. `lh pr show <id>` で、これまでのコメントを読む。未解決の指摘が直っていれば `lh comment resolve <id>.<n> --note "どう直ったか"` で解決済みにする。直さないと判断した指摘には `lh comment reply <id>.<n> "理由"` で理由を書き、resolve は人間に任せる
3. `lh pr diff <id>` で変更を読む
4. 3 つの視点でレビューし、指摘をコメントで残す。`--at` の行は変更後のファイルの行番号。全体への指摘なら `--at` を付けない:
   - Security: `lh comment add <id> "指摘内容" --at src/a.zig:42 --category security`
   - Performance: `lh comment add <id> "指摘内容" --at src/a.zig:42 --category performance`
   - Style: `lh comment add <id> "指摘内容" --at src/a.zig:42 --category style`
5. `lh pr approve <id>` か `lh pr request-changes <id>` で判定する
6. 人間には `lh pr show <id>` で確認できると伝える

$ARGUMENTS
