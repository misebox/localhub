自律的に issue を処理する:

1. `lh issue list` で open の issue を確認する
2. `waits for #N` が付いていない issue から最も優先度の高いものを選び、`lh issue show <id>` で内容を把握する
3. `lh issue start <id>` で issue のブランチに切り替えて実装を行う
4. 実装完了後 `lh review start --issue <id>` でセルフレビューを実行する
5. レビューが approve なら `lh review merge <review id>`（ブランチを base にマージし、issue を close する）
6. 行き詰まったら `lh issue block <id> "理由"` で記録し、次の issue へ移る
7. 進捗は `lh issue comment <id> "状況"` で記録する

ルール:
- 3回試行して解決しない問題は block する
- block 時は理由を具体的に記録する
- 各 issue 完了時にコミットする

$ARGUMENTS
