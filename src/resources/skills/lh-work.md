自律的に issue を処理する:

1. `lh issue list` で open の issue を確認する
2. `waits for #N` が付いていない issue から最も優先度の高いものを選び、`lh issue show <id>` で内容を把握する
3. `lh issue start <id>` で issue のブランチに切り替えて実装し、commit する
4. `lh pr create --body "何を、なぜ変え、どう確かめたか"` で proposal を作る。本文は `lh template proposal` の雛形から書き始め、変更に合わせて節を削ったり足したりする
5. `lh pr diff <proposal id>` でセルフレビューし、問題は `lh comment add <proposal id> "指摘" --at <ファイル>:<行>` で残す。直して commit したら `lh comment resolve <proposal id>.<n>` で解決済みにする
6. 問題がなければ、ユーザーの指示を待たずに `lh pr approve <proposal id>` と `lh pr merge <proposal id>` を実行する（ブランチを base にマージし、issue を close する）。コンフリクトで止まったら `lh pr update <proposal id>` で base を取り込んで直す
7. 行き詰まったら `lh issue block <id> "理由"` で記録し、次の issue へ移る
8. 進捗は `lh comment add <id> "状況"` で記録する

ルール:
- 3回試行して解決しない問題は block する
- block 時は理由を具体的に記録する
- `published` の proposal は `lh pr merge` できない。GitHub でマージするので、approve まででよい。GitHub でマージされたら `lh sync` で proposal と issue を閉じる
- `lh pr publish` はユーザーの指示があるときだけ実行する
- 残しておくログや調査メモは `lh scratch add <パス> --body "本文"` で置いてよい（commit しないプロジェクトのファイル）。自分が作っていないものは消さない。この会話の中だけで使うファイルは Claude Code のスクラッチパッドに置く

$ARGUMENTS
