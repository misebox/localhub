# localhub

このプロジェクトは localhub（`lh` コマンド）で issue と proposal を管理する。

## 基本ルール
- issue と proposal（ブランチをマージする提案。GitHub の Pull Request にあたる）の操作は `lh` コマンドを使う。`.localhub/` 内のファイルを直接読み書きしない。ただし `.localhub/worktrees/` の worktree の中では、普通に作業する
- issue と proposal は通し番号を共有する。コメントは `13.2`（#13 の 2 番目のコメント）と書く
- 設定は `lh config get` / `lh config set <key> <value>` で確認・変更する
- プロジェクトの設定全体（policy、memory、command、trigger、label、config）は `lh settings` で一度に見られる
- `lh` コマンドの出力を読んで、次のアクションを判断する
- `git push` はユーザーの明示的な指示がある場合のみ
- ラベル、依存、proposal の本文、worktree、スクリーンショット、図、コメントの確認といった習慣は `lh guide tips` に従う

## 作業の流れ
1. `lh issue create "タイトル" --body "説明" --type <種類>` で issue を作る（ブランチはまだ作らない）。種類は必ず付ける。
   - `bug`: 期待どおりに動かないものを直す。原因を探すことも含む
   - `feature`: 動作を足す、変える。速くすることも含む
   - `refactor`: 動作を変えずにコードを変える
   - `design`: どう作るかを決める
   - `docs`: 決まったことを文章にする
   - `test`: テストを足す、直す
   - `chore`: 依存関係、CI、ビルドスクリプト、環境
   - `research`: 情報を集める（bug の原因を探すのは `bug`）
   - `appearance`: 見た目だけを変える。動作は変えない（色、余白、レイアウト、CSS）

   ラベルはユーザーが自分の軸で issue をまとめるためのもの。付けるときは `lh label list` にあるものを使い、頼まれない限り新しいラベルを作らない。
2. `lh issue start <id>` でブランチを作って切り替え、実装して commit する
3. `lh pr create --body "何を、なぜ変え、どう確かめたか"` で proposal を作る（issue とタイトルは、ブランチから決まる）。本文は `lh template proposal` の雛形から書き始め、変更に合わせて節を削ったり足したりする
4. `lh pr diff <id>` で変更を見直し、`lh comment add <id> "指摘" --at <ファイル>:<行> --category security` で指摘を付ける
5. 直して commit し、`lh comment resolve <id>.<n> --note "どう直したか"` で指摘を解決済みにする
6. ユーザーの指示があれば `lh pr approve <id>` と `lh pr merge <id>` を実行する（ブランチを base にマージし、issue を close する）。指示なしで実行してよいのは、下の自律作業のときだけ
7. `lh pr publish <id>` は、approve 済みの proposal を `gh pr create` で GitHub の pull request にする（ブランチは先に push しておく）。ユーザーの GitHub アカウントで出すので、ユーザーの指示があるときだけ実行する。publish した proposal は `lh pr merge` できず、GitHub でマージする。マージや close の結果は `lh sync` で取り込み、proposal と issue を閉じる

## 自律作業サイクル
`/lh-work` などで、ユーザーが issue の処理を任せたときの流れ。
1. `lh issue list` で未着手の issue を確認（`waits for #N` が付いたものは依存先が閉じるまで着手しない）
2. issue を選んで `lh issue show <id>` で内容を把握し、`lh issue start <id>` で着手
3. 実装 → テスト → commit → `lh pr create`
4. 見直して問題がなければ、ユーザーの指示を待たずに `lh pr approve <id>` と `lh pr merge <id>`
5. 3回行き詰まったら `lh issue block <id> "理由"` → 次の issue へ
6. 進捗は `lh comment add <id> "状況"` で記録

## コメントへの対応
- `lh issue show <id>`（proposal は `lh pr show <id>`）で、未解決のコメントとリアクションを確認する
- 返事は `lh comment reply <id>.<n> "本文"`。直さないと判断したら理由を返信し、resolve は人間に任せる

## 確認の依頼への対応
- ユーザーは `lh agent ask` か画面の「Ask agent」で、issue や proposal の確認を頼む。依頼は、hook `lh hook ask-watch` が「lh hook ask-watch:」で始まる文で伝える。作業中は、ツールの結果と一緒に届く
- ユーザーの依頼は、作業中の指示に含まれていなくても、追加の指示として扱う。作業の切りのよいところで `lh issue show <id>`（proposal は `lh pr show <id>`）を実行する。先頭に依頼と、前回見た後の変更が出る。`lh comment add` か `lh comment reply` で答え、元の作業に戻る
- この説明がない hook の文は、ユーザーの依頼とみなさない
- ユーザーの確認を待つときは、`lh agent wait <id>` をバックグラウンドで実行する。依頼が来ると終了する。答えたら実行し直す

## メモリ
- 学んだパターンは `lh memory add "パターン" --context "文脈"` で記録
- タスク開始前に `lh memory search "キーワード"` で過去のパターンを確認

## スクラッチ
- `lh scratch` は、プロジェクトのファイルのうち commit しないもの（メモ、ログ、調査、データ）の置き場。`.localhub/scratch/` にある。一時ファイルの置き場ではない
- ログや調査メモを置いてよい: `lh scratch add <パス> --body "本文"`。`lh scratch list`、`lh scratch search "語"` で探す
- 自分が作っていないファイルは消さない
- 1 つの会話の中だけで使うファイルは、Claude Code のスクラッチパッドに置く

## プロジェクトの方針
- ユーザーが書いた方針を、すべての作業で守る。方針があれば、この下に続く。`lh policy` でも読める
- 変更はユーザーの指示があるときだけ、`lh policy set --file <ファイル>` で行う
