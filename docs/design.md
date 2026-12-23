# lh 設計書: proposal、DB、Web 画面

`lh` は、1 台のマシンで開発する人と AI のための、ローカルの issue / proposal 管理ツールである。データは `.localhub/` に置き、外部に送らない。

## 用語

| 用語 | 意味 |
|---|---|
| issue | やること。0 個以上のブランチと proposal がつながる |
| proposal | ブランチの変更をマージする提案。`pr` とも書ける |
| item | issue と proposal の総称 |
| state | item が開いているか閉じているか。`open` か `closed` |
| mark | state に添える `blocked`、`draft`、`merged`、`published` |
| type | issue の `issue_type`。下の 8 つのどれか、または未分類 |
| label | ユーザーが自分の軸で issue をまとめるための名前。1 つの issue に複数付けられる。git の tag と紛らわしいので tag とは呼ばない |
| parent | issue が属する、より大きな issue。1 つの issue に 1 つまで |
| sub-issue | parent の下にある issue。1 つの parent に何個でも置ける |
| comment | item に書き込む文章。proposal では、変更したファイルの行にも付けられる |
| reply | comment への返事 |
| resolve | comment の話が済んだと印を付けること。付けていないものが unresolved |
| reaction | 本文や comment に付ける、OK などの短い反応 |
| attachment | item に付けたファイル |
| verdict | proposal への `approve` または `request-changes` |
| event | item に起きたことの記録（`closed`、`labeled` など）。trigger の event は、trigger を動かすきっかけ（`proposal`、`merged` など） |
| command | 名前を付けて登録した 1 行のシェルコマンド |
| run | command の 1 回の実行 |
| trigger | event とブランチと paths に当たったときに実行する、順番付きの command の並び |
| job | trigger の 1 回の実行 |

## 番号

- issue と proposal は通し番号を共有する。`#13` は常に 1 つの item を指す。0 で埋めない。
- comment は item ごとに番号を持ち、`#13.2` と書く。reply も同じ並びの番号を使う。
- 削除した番号は再利用しない。
- 本文と comment の中の `#13`、`#13.2`、`#13@src/a.zig:10` は画面でリンクになる。`issue#13` と `proposal#13` も同じ意味で使える。

## state

item の state は、閉じていない `open` と、閉じた `closed` の 2 つ。state には次の mark が添わる。mark は state を変えない。

| mark | item | state | 意味 |
|---|---|---|---|
| `blocked` | issue | open | 先に進めない。理由を持つ |
| `draft` | proposal | open | まだ途中のもの、マージするつもりのないもの |
| `merged` | proposal | closed | マージして閉じた。マージの commit を持つ |
| `published` | proposal | open | GitHub の pull request にした。その URL を持つ。閉じても外れない |

```mermaid
%%{init: {'theme': 'neutral'}}%%
stateDiagram-v2
    [*] --> open
    open --> closed: close
    open --> closed: merge
    closed --> open: reopen
```

- `lh issue block` と `unblock`、`lh pr draft` と `ready` は、open の item の mark だけを変える。
- blocked の issue を待つ open の issue は、間に別の issue を挟んでいても blocked として見せ、件数にも入れる。理由は「#3 is blocked」。保存はせず、依存関係から毎回求めるので、依存先の mark が外れるか、依存先が閉じると、元に戻る。自分の mark と理由は別に持ち、`lh issue unblock` と画面の Unblock が外すのは自分の mark だけ。
- 閉じると `blocked` と `draft` の mark は外れる。`reopen` は、閉じる前に `draft` の mark があれば戻す。`blocked` の mark は戻さない。
- merged の proposal は reopen できない。ブランチが消えた proposal も、ブランチを作り直すまで reopen できない。
- 一覧の絞り込みと件数は open と closed で分ける。blocked の issue と draft の proposal は open に、merged の proposal は closed に入る。
- mark は、item の見出しで state の横に出す。一覧の State 列は、mark があれば mark だけを、なければ state を出す。
- issue の一覧は、comment の数と unresolved の数を Comments 列にまとめて出す。
- 幅が狭いと、一覧は余白を詰め、Created、issue の Branches、proposal の Issues の順に列を隠す。スマホの幅では 1 件を、タイトルとその下の残りの 2 行で出し、Comments は unresolved の数だけを出す。

## issue の type

issue は作るときに type を 1 つ選べる。選ばなければ未分類。あとから誰でも変えられ、変えるたびに `typed` の event を残す。

| type | 意味 |
|---|---|
| `bug` | 期待どおりに動かないものを直す。原因を探すことも含む |
| `feature` | 動作を足す、変える。速くすることも含む |
| `refactor` | 動作を変えずにコードを変える |
| `docs` | 決まったことを文章にする |
| `design` | どう作るかを決める |
| `test` | テストを足す、直す |
| `chore` | 依存関係、CI、ビルドスクリプト、環境 |
| `research` | 情報を集める。bug の原因を探すのは `bug` |
| `appearance` | 見た目だけを変える。動作は変えない（色、余白、レイアウト、CSS） |

## label

issue には label をいくつでも付けられる。proposal には付けない（つながる issue の label で追える）。

- label は、名前を初めて issue に付けたときか、Settings の Labels タブの Add label で作ったときにできる。名前の変更、色の変更、削除は `lh label` と Labels タブで行う。
- 名前は前後の空白を除き、1〜16 文字。文字数は Unicode のコードポイントで数える。間の空白と日本語は使える。制御文字は使えない。
- 名前は大文字と小文字を区別せずに一意。付けるときと絞り込むときも区別しない。
- 色は次の 16 色のどれか。色相を離してあり、明るい背景でも暗い背景でも読める。新しい label には、使っている label が最も少ない色を選ぶ。同じ数なら、この並びを 7 つずつ進んだ順（`red`、`teal`、`magenta`、`green`、…）で先のものを選び、最初の label どうしの色相を離す。DB には色の名前を入れる。

  `red`、`orange`、`amber`、`yellow`、`lime`、`green`、`emerald`、`teal`、`cyan`、`sky`、`blue`、`indigo`、`violet`、`purple`、`magenta`、`rose`

- 1 つのプロジェクトの label は 100 個まで。
- 付けるたびに `labeled`、外すたびに `unlabeled` の event を残す。`detail` は label の名前。
- label を削除すると、付いていた issue から外れる。event は残る。
- 一覧の絞り込みは、選んだ label をすべて持つ issue を出す（AND）。
- AI は、頼まれない限り新しい label を作らず、あるものを使う。

## parent と sub-issue

大きな issue を、その下に置く小さな issue（sub-issue）に分けられる。順番を表す依存とは別のもの。

- issue の parent は 1 つまで。parent の sub-issue の数に上限はない。
- 自分自身と、自分の下にある issue（間に別の issue を挟んでも）は parent にできない。parent にできるのは削除していない issue だけ。closed の issue もなれる（依存先と同じ）。
- `lh issue edit <id> --parent 3` で parent を決め、`--parent ""` で外す。parent の側からは `--add-sub-issue` と `--remove-sub-issue`。別の parent の下にある issue を足すと、こちらに移り、移ったと表示する。作るときは `--parent` か、ファイルの `parent:` 行。
- issue の画面と `lh issue show` は、parent と、sub-issue を閉じた数と全体の数（`2/5`）と一緒に出す。`lh issue list` は `(under #3)` を付ける。
- ほかには何も起きない。sub-issue がすべて閉じても parent は閉じず、blocked も伝わらない。event は残さない。
- sub-issue がある issue は削除できない。

## proposal

### state

- **open:** verdict とマージができる。ブランチが必要。
- **open (draft):** comment はできる。verdict とマージはできない。ブランチなしでも作れる。`ready` にはブランチが要る。
- **closed (merged):** マージした。閉じる操作ではこの mark は付かない。
- **open (published):** GitHub の pull request にした。verdict はできる。マージは GitHub でするので、`lh pr merge` と画面のマージは断る。draft にはできない。

### publish

`lh pr publish <id>` は、proposal を GitHub の pull request にする。ベースブランチを GitHub でマージするチーム作業のため。マージ先がローカルのブランチなら、これまでどおり `lh pr merge` でマージする。

- 条件は、draft でない open の proposal で、最新の commit が approve 済みであること（マージと同じ確かめ方）。publish 済みのものは断る。
- プロジェクトのルートで `gh pr create --base <ベースブランチ> --head <ブランチ> --title <タイトル> --body-file -` を実行し、本文を stdin で渡す。attachment は送らない。push はしないので、ブランチは先に push しておく。
- gh が失敗したら、その stderr を出して 0 以外で終わり、何も記録しない。
- 成功したら、gh の stdout の空でない最後の行を pull request の URL として `proposals.published_url` に保存し、event `published`（`detail` に URL）を残す。proposal は open のまま。
- `lh pr list` は URL を注記に、`lh pr show` は `Pull request:` の行に出す。画面は、一覧と見出しに `published` の mark、横の欄に "Pull request"、Activity に "published it as <URL>" を出し、Merge と Publish のボタンの代わりに "Open pull request" のリンクを出す。
- 画面では、draft でない open の proposal に、Merge の横に Publish ボタンを出す。approve 済みでなければ押せず、"Cannot publish yet" に理由を出す。押すと確認のダイアログを開き、ユーザーの GitHub のログインで `gh pr create` を実行すること、マージ先 ← ブランチとタイトル、ブランチを先に push しておくこと、attachment は送らないことを出す。`lh pr publish` と同じ処理で、gh の失敗はダイアログに出す。

### sync

`lh sync` は、publish した proposal が GitHub でどうなったかを記録する。呼んだときだけ動き、裏では確かめない。fetch はしない。

- 削除していない open の proposal のうち、`published_url` を持つものごとに `gh pr view <URL> --json state,mergeCommit` を実行する。
  - `MERGED`: `mergeCommit.oid` をマージの commit としてマージを記録し（event `merged`）、つながっている issue のうち、ほかに draft でない open の proposal がないものを閉じる。`lh pr merge` のあとと同じ。git のマージはせず、その commit はローカルになくてよい。ブランチは削除しない。trigger は始めない。ブランチがローカルにあれば、その commit を proposal の commit として残す。
  - `CLOSED`: proposal を閉じる（event `closed`）。mark は `published` のまま。
  - `OPEN`: 何もしない。
- 1 つの proposal につき 1 行出す: `#N merged on GitHub (abc1234)` と閉じた issue の `Closed #N`、`#N closed on GitHub`、`#N still open`。対象がなければ `No published proposals are open.`
- gh が 1 つで失敗したら、その stderr を出して残りを続け、最後に 0 以外で終わる。gh がなければ、publish と同じメッセージですぐ終わる。
- gh を実行する間は DB をロックしない。結果は 1 つずつ短いトランザクションで記録する。

### ブランチとの関係

- 1 つのブランチが持てる open の proposal は 1 つ。2 つ目を作ると、既にある proposal の番号を表示して終了する。閉じれば、同じブランチで新しく作れる。
- open の proposal のブランチは、誰でもあとから決めたり変えたりできる（`lh pr edit <id> --branch <name>`、画面の選択欄）。ブランチなしの draft と、`git branch -m` で名前を変えたブランチのため。新しく作るときと同じ条件を確かめ、`proposal` の trigger を始める。画面は、ブランチがないか見つからないときに選択欄を出す。
- 1 つの issue に複数のブランチと proposal をつなげられる。1 つの proposal を複数の issue につなげることもできる。
- proposal は、ベースブランチとの merge-base からブランチの先頭までの commit を対象にする。commit していない変更は含まない。未 commit の変更があるときは、作成、comment、verdict の際に警告する。

### commit と comment

comment、resolve、verdict は、その時点のブランチの先頭 commit を記録する。画面は commit を時系列に並べ、それぞれの下に、その commit に対する comment、resolve、verdict を時刻順に置く。

```
● a1b2c3  Add login form
  ├ #13.1  login.ts:12  入力チェックがない
  └ #13.2  login.ts:30  名前が分かりにくい
● d4e5f6  Validate input
  ├ #13.1  resolved
  ├ #13.3  login.ts:15  空文字も弾きたい
  └ request-changes
```

行 comment は、最新の diff に次のように表示する。

| その後の変更 | 表示 |
|---|---|
| その行は変わっていない | 今の行番号に合わせて、その行の下 |
| その行が変わった、または消えた | `outdated` を付け、時系列にだけ表示 |

時系列では、どの行 comment にも当時のコードを付ける。

位置は、comment の commit と先頭 commit の `git diff` から求める。ファイル名の変更も追う。`outdated` になっても resolve はしない。

rebase や amend で履歴から外れた commit は、`replaced` を付けて commit 時刻の位置に残す。

### commit の保存

proposal の先頭 commit を、`refs/lh/<proposal の番号>/<commit>` という ref で残す。ref を付けるのは次のときである。

- proposal を作成したとき
- `lh` のコマンドか画面が、その proposal の新しい先頭 commit を見つけたとき
- comment、verdict、マージ、close をしたとき

ref からたどれる commit は git が消さない。ブランチの削除や rebase の後も、commit の履歴、diff、当時のファイルを表示できる。commit のメッセージ、作者、日時は git から読み、DB には入れない。`lh` が見る前に書き換えられた commit は残らない。通常の `git push` はこの ref を送らない。

### verdict

- 最後の verdict が `approve` で、その commit がブランチの先頭と同じときだけ、approve 済みとする。新しい commit が増えると、もう一度 verdict が必要になる。
- 最新の commit に付いた verdict は、誰でも取り消せる（`lh pr withdraw`、画面の Withdraw verdict）。verdict を付ける前に戻り、`verdict_withdrawn` の event を残す。元の verdict の event は消さない。approve で始まった job は止めない。
- `require_resolved` が `true` のプロジェクトでは、unresolved の comment があると approve とマージができない。`false` なら警告だけを出す。

### コンフリクト

ブランチとベースブランチの先頭を `git merge-tree` で合成し、コンフリクトを調べる。作業中のファイルには触れない。結果は 2 つの commit の組ごとにメモリに持ち、どちらかのブランチが進んだら調べ直す。

proposal の画面と `lh pr show` は、`mergeable`、`conflicting`（ファイル名付き）、`unknown`（ブランチがない）のどれかを出す。一覧は `conflicting` の proposal に印を付ける。コンフリクトがあっても approve はできる。

`/proposals/13/conflicts` は、このままマージするとどこがコンフリクトするかを表示する。ファイルごとに、コンフリクトの種類と、ブランチ側、ベース側、分岐元の内容を前後の行と一緒に並べる。それぞれの側でそのファイルを変えた commit も出し、その画面にリンクする。`lh pr show 13` も、ファイル名と行番号を出す。

どちらかを取り込むだけでは直らないもの（両方の変更に合わせて別の箇所も直す場合など）は、この表示を見て、ブランチに解消用の commit を足す。commit すると自動で調べ直し、`mergeable` になれば表示が消える。解消のしかたは問わない。普通の commit でも、次の 2 つの方法で作る merge commit でもよい。

**画面:** `conflicting` のときに Resolve conflicts ボタンを出す。コンフリクトした箇所ごとに選ぶ。

| コンフリクト | 選べるもの |
|---|---|
| テキストの同じ箇所の変更 | ブランチ側、ベース側、両方、その箇所かファイル全体の直接編集 |
| 片方が変更、片方が削除 | 変更を残す、削除する |
| バイナリ | ブランチ側、ベース側 |
| ファイル名の変更が関わるもの、サブモジュール | 画面では解決できない。`lh pr update` を案内する |

すべて選ぶと、解決後の diff を表示し、Commit merge ボタンを押せるようにする。lh は選んだ内容で tree を作り、merge commit をブランチに足す。

- ブランチの worktree に未 commit の変更があれば止める。なければ、worktree のファイルも新しい commit に進める。
- 開いた後にどちらかのブランチが進んでいたら止め、画面を読み直す。

**CLI:** `lh pr update 13` は、ブランチの worktree でベースブランチを `git merge` する。コンフリクトがなければ commit まで行う。あれば、コンフリクトの印をファイルに残してファイル名を表示する。人か AI がファイルを直して commit する。ブランチがどの worktree にもなければ、先に `git switch` するよう表示する。画面には、このコマンドを含む AI への依頼文をコピーするボタンも置く。

どの方法でも新しい commit が増えるので、verdict はもう一度必要になる（「verdict」）。

### マージ

条件は次のとおり。

- approve 済みである
- コンフリクトがない
- ブランチとベースブランチの worktree に未 commit の変更がない

画面のマージのダイアログは、proposal 自身の commit が 2 つ以上のときだけ "Squash into one commit" を出す。ベースブランチをマージした commit は数えない。

マージした後の処理は次のとおり。

1. proposal を閉じ、merged の mark とマージの commit を付ける。
2. つながっている issue のうち、ほかに draft でない open の proposal がないものを閉じる。`--keep-open` を付けると閉じない。
3. `delete_branch_on_merge` が `true` なら、ブランチを削除する。`--keep-branch` と `--delete-branch` で 1 回だけ変えられる。

ブランチの削除は次の規則に従う。

| 場合 | 動作 |
|---|---|
| `.localhub/worktrees/` の worktree にある | worktree も削除する |
| メインの worktree で使っている | ベースブランチに切り替えてから削除する |
| それ以外の worktree で使っている、または切り替えや worktree の削除に失敗した | ブランチを残し、理由を表示する |
| 別の open の proposal のベースになっている | ブランチを残し、理由を表示する |
| マージした commit から先に進んでいる | ブランチを残し、理由を表示する |

ブランチの削除に失敗しても、マージは成功とする。削除したブランチのファイル一覧は画面から見られなくなる。proposal の diff と当時のファイルは見られる。

## comment

- スレッドは、基本的には最初の comment について話す場所である。
- reply は 1 段だけ。reply への reply は、同じスレッドの末尾に付く。
- resolve はスレッドの先頭の comment に付く。issue の comment も CLI と API で resolve できる。画面の Resolve ボタンは proposal の comment にだけ出す。
- AI のレビューは `security`、`performance`、`style` などの分類を付けられる。

### reaction

issue と proposal の本文、comment、reply に付けられる。短い reply の代わりに使う。

| 表示 | CLI の名前 | 伝わること |
|---|---|---|
| 👍 Sounds good | `ok` | 賛成。それでいい |
| 🤔 Not sure | `not-sure` | 悩んでいる。まだ決めきれない |
| ❓ Please explain | `explain` | 意味が分からない。説明してほしい |
| ❗ What?! | `what` | 驚いた。思っていたのと違う |
| ✅ Done | `done` | やった。確認してほしい |

- 左下のアイコンを押すと、5 つの絵文字が出る。選ぶと付き、同じものをもう一度選ぶと外れる。ほかの場所を押すか Esc で閉じる。
- 付いたものは、絵文字と付けた人の名前を並べて表示する。
- 1 つの本文や comment に付けられるのは、1 人 1 つ。別のものを選ぶと入れ替わる。付けた人だけが外せる。
- verdict、resolve、unresolved の数、Updated は変えない。
- 削除したものには付けられない。

## AI への確認の依頼

issue と proposal を AI に見てもらう。`Ask agent` を押すと依頼になる。一言添えられる。

- 編集しただけでは依頼にならない。
- 1 つの item で待てる依頼は 1 つ。AI が見るまでは取り消せる。
- 依頼、取り消し、AI が見たことは、event に残す。どれも Updated を変えない。
- 画面の見出しに、`waiting for agent`、AI が見たら `Seen by claude-code` と時刻を出す。AI がその後に comment すると消す。

### AI が見る

AI が `lh pr show 13`（issue なら `lh issue show 13`）を実行すると、待っている依頼を見たことになる。どの AI が見てもよい。人が実行しても変わらない。

`lh pr show 13` は、先頭に次の 2 つを出し、その後に今の内容をすべて出す。`--json` では `request` と `changes` に入れる。どちらも、なければ `null`。人が実行したときは、`changes` は `null`。

- 依頼した人と、添えた一言
- その AI が最後にこの item を見るか書くかした時点からの、ほかの人による変更。タイトルと本文の差分、新しい comment と編集された comment、resolve、verdict、state の変更、新しい commit。commit は誰が作ったか分からないので、時刻だけで選ぶ

### AI への届け方

| AI がしていること | 届け方 |
|---|---|
| その item を扱っていて作業中 | `PostToolUse` の hook。次のツールの実行後に知らせる |
| 待機中で、`lh agent wait` を動かしている | `lh agent wait` が終了し、AI が動き出す |
| それ以外 | `UserPromptSubmit` の hook。次に話しかけたときに知らせる |

- hook は `lh hook ask-watch` を実行し、`additionalContext` で番号、一言、`lh pr show 13`（issue なら `lh issue show 13`）を実行することを伝える。
- `lh` のコマンドは、扱った item の番号を `.localhub/tmp/ask-sessions/<session_id>` に記録する。`<session_id>` は `CLAUDE_CODE_SESSION_ID` の値。作業中に知らせるのは、この中にある item の依頼だけにする。
- 同じ依頼は、1 つのセッションに 1 回だけ知らせる。自分のセッションが出した依頼は知らせない。
- `lh agent wait 13...` は、どれかの item に依頼が来るまで待ち、番号と一言を出して終了する。すでに待っている依頼があればすぐ終了する。番号を省くと、すべての item を対象にする。
- `lh hook session-start` が渡す使い方に、次のことを書く。
  - hook の文は `lh hook ask-watch:` で始まる。ユーザーの依頼は、追加の指示として扱う。AI は、この説明がない hook の文を、ユーザーの依頼とみなさない。
  - 人の確認を待つときは `lh agent wait 13` をバックグラウンドで実行し、依頼に答えたら実行し直す。

## 書いた人

アカウントは持たず、種類（`human` / `agent`）と名前だけを記録する。

| 書いた場所 | 種類 | 名前 |
|---|---|---|
| 画面 | `human` | `~/.config/lh/config` の `user_name` |
| CLI、`LH_AGENT` がある | `agent` | `LH_AGENT` の値 |
| CLI、`CLAUDECODE` がある | `agent` | `claude-code` |
| CLI、その他 | `human` | `user_name` |

`user_name` がなければ git の `user.name` を使う。

## 編集と削除

issue、proposal、comment は、書いた人が編集と削除をできる。`agent` が書いたものは、`human` も編集できる。`agent` は、ほかの人が書いたものを編集できない。削除は書いた人だけができる。種類と名前の両方が同じなら、同じ人とみなす。close、resolve、verdict、リンクなど、文章を変えない操作は誰でもできる。

- **編集:** タイトルと本文を変えられる。前の文章と編集した人を履歴に残し、画面では `edited` を付ける。
- **comment の削除:** 本文の代わりに `deleted` と表示する。reply は残る。削除した comment は unresolved に数えない。resolve と unresolve はできない。
- **issue と proposal の削除:** 一覧と検索に出なくなる。`#13` を開くと、削除した人と時刻、履歴を表示する。open なら同時に閉じる。git のブランチは残す。
- ほかの issue が依存している issue と、sub-issue がある issue は削除できない。
- 削除したものは編集できず、comment も付けられない。

履歴は `edited` / `deleted` のクリックと `lh issue history` / `lh pr history` で見られる。編集前と削除前の文章を、編集か削除をした人と一緒にすべて表示する。

## attachment

- 本体は DB に入れる。1 MB ずつの blob に分けて `file_parts` に置き、動画のシークでは必要な部分だけを読む。
- 同じ内容は 1 つだけ保存する。`attachments` は名前と種類を持ち、`files` を参照する。
- 1 ファイル 100 MB まで。
- 本文には `![画面](/files/5/login.webp)` の形で入る。
- attachment を付けた人だけが、画面か `lh attach --delete <番号>` で削除できる。番号は `/files/5/…` の `5`。削除すると、ほかに使っている attachment がない本体も消える。attachment の履歴は残さない。

### 画像の変換

| 入れ方 | 変換 |
|---|---|
| 画面（選択、ドラッグ、貼り付け） | ブラウザで WebP にする |
| CLI | `cwebp` があれば WebP にする |

PNG と JPEG が対象。PNG は可逆の WebP、JPEG は品質 85 の WebP にする。変換後のほうが小さいときだけ置き換える。ブラウザが WebP への変換に対応していないときと `cwebp` がないときは、元のまま保存する。`--original` を付けると変換しない。

### 表示

| 種類 | 表示 |
|---|---|
| 画像（SVG を含む） | `<img>` |
| 動画、音声 | ブラウザのプレーヤー |
| PDF | ブラウザのビューアー |
| Markdown | 整形表示とソースの切り替え |
| コード、テキスト、HTML | ソース |
| その他 | 名前とサイズ |

すべてダウンロードできる。`/files/` の応答には `X-Content-Type-Options: nosniff` と `Content-Security-Policy: sandbox` を付け、SVG と HTML のスクリプトを実行させない。PDF だけは、ビューアーが動くように `sandbox` を付けない。動画のシークのため `Range` に対応する。

## settings

`.localhub/config` に置き、`lh config` か画面で変える。

| キー | 初期値 | 意味 |
|---|---|---|
| `repository_name` | ディレクトリ名 | 画面に出す名前。`lh init <name>` で初期値を変えられる |
| `base_branch` | `main` か `master` | ブランチの作成元とマージ先。空なら `main` か `master` のうちあるもの。`lh init` は空で書き、今のブランチを使わない |
| `require_resolved` | `false` | unresolved の comment があれば approve とマージを止める |
| `delete_branch_on_merge` | `true` | マージしたらブランチを削除する |
| `version` | | ファイルを書いた lh のバージョン（読み取り専用） |

`lh init` は最後に、先に整えておくと後の作業が楽になるものとして、policy、proposal の雛形、memory、command、trigger、label、config のコマンドを 1 行ずつ表示する。

## 複数のプロジェクト

1 つの `lh serve` が、登録したすべてのプロジェクトを扱う。データは各プロジェクトの `.localhub/` に置いたままにする。

### global settings

`$XDG_CONFIG_HOME/localhub/config.json` に 1 つだけ置く。`XDG_CONFIG_HOME` がなければ `~/.config/localhub/config.json`。ポートなどの設定と、登録したプロジェクトの一覧を入れる。

| キー | 初期値 | 意味 |
|---|---|---|
| `port` | `10641` | `lh serve` のポート |
| `strict_port` | `false` | `true` なら、ポートが使われているときにエラーで止める |
| `time_zone` | 空 | 画面の時刻を表示するタイムゾーン（IANA の名前。例: `Asia/Tokyo`）。空ならブラウザのタイムゾーン。ブラウザが知らない名前も、ブラウザのタイムゾーンで表示する |
| `max_runs` | `0` | すべてのプロジェクトを合わせて、同時に実行する command の数。1 から 256。`0` なら CPU のコア数の半分（1 以上） |
| `projects` | なし | 登録したプロジェクト。`name` は URL に使う名前、`path` はプロジェクトのルートの絶対パス、`visible` はダッシュボードに出すか |

- 知らないキーは読むときに無視し、書き直すと消える。
- 書き換えは、同じフォルダの空のファイル `config.lock` を `flock` でノンブロッキングでロックしてから行う。ロックが取れなければエラーで終わる。ロック、読み込み、変更、一時ファイルに書いてリネーム、ロックの解除の順。
- ファイルは、何かを保存するときに初めて書く。
- `lh serve` のポートとトークンは、`$XDG_STATE_HOME/localhub/serve`（なければ `~/.local/state/localhub/serve`）に置く。設定ファイルには書かない。

### 登録

- `lh init` と `lh update` が、プロジェクトのルートを登録する。登録と解除だけのコマンドはない。`lh uninstall` は登録を外し、古い版のファイルを `lh update` と同じように片付ける。Claude Code のファイルは `lh claude uninstall` で外す。`lh uninstall --purge` は、`.localhub/worktrees/` に worktree があれば断る。
- パスはシンボリックリンクを解決した絶対パス。同じパスが登録済みなら、新しく足さない。
- 登録したプロジェクトは `name` を持ち、URL に使う。初期値は `repository_name`（初期値はディレクトリ名）。`--name <name>` で変えられる。
- `name` は空白と制御文字を含まない 64 文字まで。URL では `[A-Za-z0-9_-]` 以外の文字を `-` にする（`my.app` は `my-app`）。この URL での形が、大文字と小文字を区別せずに、ほかのプロジェクトと重なれば、`lh init` と `lh update` はエラーで止まり、`--name` を使うよう表示する。
- 登録したフォルダがなくなっても、登録は残る。ダッシュボードには「見つからない」と出す。Global Settings の画面の「Remove」で登録を外せる。ファイルは消さない。

### lh serve

- どのフォルダで起動しても、登録したすべてのプロジェクトを扱う。
- 最初に開くページ（`--no-open` なら表示する URL）は、対象プロジェクトの Overview（`/projects/<name>/`）。対象プロジェクトは、`--root` があればそのフォルダ、なければ今のフォルダから上にたどって見つけた `.localhub/` のプロジェクト。プロジェクトの外か、対象プロジェクトが未登録ならダッシュボード（`/`）を開く。未登録のときは `lh update` で登録するよう表示する。
- すでに動いていれば、動いている serve で同じページを開いて終わる。
- ポートは `port`。使われていれば、空いているポートで開いて表示する。`strict_port` が `true` ならエラーで止まる。`--port` はこの回だけ `port` の代わりになる。
- リクエストごとに、`name` から登録フォルダを引き、そのプロジェクトの `.localhub/` と git を使う。そのプロジェクトで lh のほかのプロセスが動いていなくてもよい。
- command の実行と worktree も、`name` から引いた登録フォルダと、その `.localhub/` の下で行う。
- プロジェクトの DB のスキーマが新しすぎるなど、開けないプロジェクトは、ダッシュボードに理由を出し、ほかのプロジェクトは使える。

#### ログ

- GET と HEAD 以外のリクエストと、status が 400 以上のリクエストごとに、標準出力に 1 行出す: ローカル時刻、メソッド、パス、status、かかった時間（`16:05:12 PUT /api/projects/localhub/items/12/state 200 8ms`）。成功した GET は、画面がよく読むので出さない。
- パスにクエリは付けない（token が入ることがある）。`/auth/<token>` は `/auth/…` と出す。本文、cookie、token は出さない。
- 1 行を 1 回の write で出すので、同時に答えたリクエストの行は混ざらない。
- `--quiet` で出さない。`--verbose` では成功した GET と HEAD も出す。
- GET と HEAD 以外と、失敗したものを新しい 1000 件までメモリに持ち、Activity のページに出す。`--quiet` でも持つ。`lh serve` を止めると消える。

#### 変更の見張り

- serve のプロセスの中で、見張り役が OS のファイルの変更の通知を待つ。macOS は kqueue、Linux は inotify。待っている間は何もしない。
- 見張るもの:
  - global settings のファイル
  - 各プロジェクトの `.localhub/` の DB、config、policy、memory
  - git のフォルダ（`git rev-parse --git-common-dir`、worktree でも同じ）の `refs/heads/` とその下のフォルダ、`packed-refs`、`reftable/`
- 通知が来たら 0.2 秒待って続く通知をまとめ、変わったプロジェクトだけを 1 回見る。
  - ブランチが変わったときは、ブランチの先頭を前回と比べ、変わったブランチの trigger を動かす（「trigger」）。新しくできたブランチのフォルダも見張る。
  - データだけが変わったときは、trigger を調べない。
  - どちらのときも `/api/revision` の値を作り直す。
- 起動したとき、global settings が変わったとき、取りこぼしに備えて 60 秒ごとには、すべてのプロジェクトを見張り直して見る。
- 見ている間も、リクエストには答える。待たせるのは、trigger を調べている間だけ。
- 通知を使えないとき（macOS と Linux 以外、開けるファイルの数の上限、見張れないフォルダ）は、そのプロジェクトを 2 秒ごとに確かめる。
- `/api/revision` は作っておいた値を返し、リクエストのたびに git やファイルを読まない。

### URL

- どの起動方法でも、同じ形の URL を使う。
- プロジェクトのページは `/projects/<name>/` の下。`Web 画面` の表のパスは、この下からのもの（`/projects/sqbyte/issues`）。
- `/` はダッシュボード、`/settings` は Global Settings、`/activity` はすべてのプロジェクトの Activity。どれもプロジェクトの外。
- `lh issue show 13 --web` などが開く URL も、`/projects/<name>/issues/13` か `/projects/<name>/proposals/13` の形。
- プロジェクトを含まない古い形のパス（`/13`、`/issues` など）は、ダッシュボードに転送する。

### ダッシュボード

- プロジェクトごとのカードを、最後に動きがあった順に並べる。動きは、item、comment、run のどれかが最後に変わった時刻。
- カードには、`name`、`repository_name`、開いている issue と proposal の件数、最後に動きがあった時刻、パスを出す。押すとそのプロジェクトの Overview を開く。
- `visible` が `false` のプロジェクトは隠す。「Show hidden」の切り替えで表示し、そのカードの「Unhide」で `visible` を `true` に戻す。カードの「Hide」で `false` にする。
- カードの `.localhub/` の行には、`.localhub/` を最後に最新にした lh の版（`.localhub/config` の `version`）と、`.localhub/` のファイルの大きさを出す（`.localhub/ · lh 0.9.1 · 24 MB`）。インストールされた lh より古ければ「needs update」と付ける。
- 大きさは、`.localhub/worktrees/` と `.localhub/cache/` を除いたもの、`.localhub/worktrees/` のもの、`.localhub/cache/` のものを分けて数える。worktree かキャッシュがあれば、その大きさを「worktrees 1.2 GB · cache 310 MB」の行に出す。
- worktree があれば、カードに「Clean」ボタンを置く。押すと `POST /api/projects/<name>/clean`（`cache` は `false`）で片付け（「片付け」）、大きさを読み直す。
  - フォルダをたどってファイルの大きさを足す。シンボリックリンクはたどらず、読めないものは飛ばす。
  - 大きなプロジェクトではたどるのに時間がかかる（2 GB、25,000 ファイルで約 65 ms）ので、カードの一覧とは別の API で、カードごとにあとから読む。serve はリクエストに答える間のロックを外してからたどるので、ほかのリクエストを待たせない。

#### localhub のアップデート

- 右上に、動いている `lh serve` の版を出す。インストールされた lh の版が違えば、それも出す。インストールされた lh は、`lh serve` を起動したときの実行ファイルのパスにあるもの。`scripts/install.sh` でインストールし直すと、そこが新しくなる。
- `lh update` は `.localhub/` を最新にする（DB、ファイル、古い版の片付け）。ボタンはこれに合わせて名付ける。
- 右上のボタンは、インストールされた lh が動いている版より新しければ「Update all to lh <版>」、古いプロジェクトだけがあれば「Update all」。どちらもなければ押せない。押すと次のことをする。
  1. ファイルがインストールされた lh より古い登録プロジェクトのそれぞれで、インストールされた lh の `lh update` を実行する。フォルダが見つからないなど、`.localhub/config` を読めないプロジェクトは飛ばす。
  2. インストールされた lh が動いている版より新しく、どれも成功したら、`lh serve` をインストールされた lh に置き換えて起動し直す。ポートと token は同じで、起動したときのフォルダで起動する。画面は応答が戻るのを待って読み直す。
  3. 失敗したプロジェクトがあれば、起動し直さず、そのプロジェクトと `lh update` の出力を出す。
- 「needs update」のカードには「Update .localhub/」ボタンを置く。押すと、そのプロジェクトだけで同じことをする。インストールされた lh が新しければ、`lh serve` も起動し直す。失敗すれば、`lh update` の出力をそのカードに出す。

### Global Settings の画面

- 上部のバーの、プロジェクトを選ぶメニューの横に歯車を置く。押すと `/settings`（Global Settings）を開く。
- `port`、`strict_port`、`time_zone`、`max_runs` を変えられる。`max_runs` の欄は空なら初期値で、その数（CPU のコア数の半分）を添えて出す。ポートの変更は、次に `lh serve` を起動したときに使う。タイムゾーンの変更は、開いているすべての画面にすぐ反映する。
- 登録したプロジェクトの、`name`、パス、`visible` を見られる。`name` と `visible` を変えられる。フォルダがないプロジェクトにだけ「Remove」を出し、確認してから登録を外す。

## policy と memory

特定の issue に属さない文章は 2 種類ある。

| | policy | memory |
|---|---|---|
| 内容 | すべての作業で守る指針とルール | 作業中に学んだこと |
| 書く人 | 人。AI は指示があるときだけ書く | 主に AI |
| AI が読むとき | セッションの開始時に全文 | `lh memory search` で探したとき |
| 形 | 1 つの Markdown。64 KiB まで | 1 件ごとの短い文 |
| 置き場所 | `.localhub/policy.md` | `.localhub/memory/patterns.jsonl` |

policy は、SessionStart の hook が AI に渡す（「Claude Code との連携」）。

memory は、CLI（`lh memory add`、`edit`、`forget`）、API、Settings > Memory の画面で、追加、編集、削除できる。どれも同じ処理を通り、ロックを取ってから書く。`lh memory search` は、文と context の一部に、大文字と小文字を区別せずに当たるものを出す。

## proposal の雛形

proposal の本文を書き始めるための Markdown。プロジェクトごとに変えられる。従わなくてもよい。

- 置き場所は `.localhub/templates/proposal.md`。64 KiB まで。`lh init` と `lh update` は、ファイルがなければ既定の文を書き、あれば上書きしない。既定の文は `src/resources/proposal-template.md` を lh に埋め込んだもの。ファイルがないときは、既定の文を雛形として扱う。
- `lh template proposal` で表示し、`lh template set proposal <文>` か `--file <パス>` で置き換える。API は `GET` と `PUT /api/templates/proposal`、画面は Settings > Templates。
- 画面の `/proposals/new` は、本文を雛形で始める。
- `lh pr create` は、`--body` も `--file` もなければ本文を空にする。
- session-start とスキルは、本文を雛形から書き始め、変更に合わせて節を削ったり足したりするよう AI に伝える。
- 雛形の種類は今は proposal だけ。コマンド、API、ファイル名は種類の名前を含むので、issue などを足せる。

## desk

プロジェクトのファイルのうち、commit しないもの（メモ、ログ、調査、データ）の置き場。一時ファイルの置き場ではない。

- `.localhub/desk/` の、ふつうのファイルとフォルダ。DB には入れない。最初に書くときにフォルダを作る。ほかのエディタでも開ける。
- CLI は `lh desk`。`list [<フォルダ>]`（フォルダ、ファイルの順に、名前、大きさ、変更時刻）、`show <パス>`（テキストのファイルだけ）、`add <パス> --file <元> | --body <文>`（あれば失敗）、`edit <パス> --file <元> | --body <文>`（あるファイルを置き換える）、`mkdir <フォルダ>`、`mv <元> <先>`（先があれば失敗）、`delete <パス> [--recursive]`（フォルダは空のときだけ。`--recursive` で中身ごと）、`search <文>`。`list`、`show`、`search` は `--json` で API と同じ形を出す。
- パスは `.localhub/desk/` からの相対パス。絶対パス、空の部分、`.`、`..`、NUL を含むものは断る。パスのうち存在する一番深いところを、シンボリックリンクをたどって実際のパスにし、`.localhub/desk/` の実際のパスの外なら断る。途中のフォルダがなければ作る。
- 書き込みは、一時ファイルに書いてから置く。新しいファイルは既存のものを上書きしない。置き換えは rename で行い、ロックを取ってから書く。1 ファイル 16 MiB まで。
- `search` は、ファイルとフォルダの名前と、テキストのファイルの行を、大文字と小文字を区別せずに探す。行は `パス:行: 文`、名前は `パス` で出す。1 MiB を超えるファイル、テキストでないファイル（先頭 8000 バイトに NUL があるか、UTF-8 でない）、シンボリックリンクは見ない。
- 画面は Desk。フォルダの中身、ファイルの表示（Markdown は整形、テキストはハイライト、画像はそのまま）、新しいファイルとフォルダ、編集、名前の変更と移動、削除（確認してから）、検索。
- `lh serve` は `.localhub/desk/` の最上位だけを見張る。画面は、変更のあとと、ウィンドウにフォーカスが戻ったときに読み直す。
- session-start とスキルは AI に、ログや調査メモを置いてよいこと、自分が作っていないものは消さないこと、1 つの会話の中だけで使うファイルは Claude Code のスクラッチパッドに置くことを伝える。

## Claude Code との連携

### 置き場所

- `lh init` と `lh update` が書くのは `.localhub/` だけ。Claude Code のためのファイルは `lh claude install` が書く。
- `.localhub/.gitignore` の中身は `*` 1 行。`.localhub/` は自分自身を丸ごと git の対象から外す。lh は、`.gitignore`、`.git/info/exclude`、git の設定を書かない。
- worktree（`lh issue start --worktree` と、command の専用の worktree）は `.localhub/worktrees/` に置く。`lh hook safe-rm` と、AI への「`.localhub/` を直接読み書きしない」という指示は、この中の worktree を例外にする。

### lh claude install

`lh claude install` はプロジェクトの `.claude/` だけに書く。`--global` を付けると、ユーザー単位の `~/.claude/`（`CLAUDE_CONFIG_DIR` があればそのフォルダ）だけに書き、すべてのプロジェクトで共通にする。

| 置くもの | `lh claude install` | `lh claude install --global` |
|---|---|---|
| スキル `lh-work`、`lh-review`、`lh-issue`、`lh-status` | `.claude/skills/<名前>/SKILL.md` | `~/.claude/skills/<名前>/SKILL.md` |
| hook と `Bash(lh:*)` の許可 | `.claude/settings.local.json` に足す | `~/.claude/settings.json` に足す |

- 設定のファイルには lh の hook と許可だけを足し、ほかの設定は残す。読めなければ、何も変えずに `.lh-new` を付けた名前のファイルを書く。
- 入れ直すと、新しい版に置き換える。lh が書いたままのものだけを置き換え、利用者が変えたものは残して、新しい版を `.lh-new` を付けた名前で隣に書く。
- 古いコマンド名（`lh session-start` など）の hook は、`lh hook <名前>` に置き換える。
- lh が書いた内容のハッシュは、プロジェクトなら `.localhub/installed-files`、`--global` なら global settings のフォルダの `claude-files` に記録する。
- プロジェクトに入れたあと、git から外すためのコマンドを表示し、必要なら実行するよう書き添える。lh は実行しない。`.claude/` ごと外すコマンドも表示する。

  ```
  echo 'settings.local.json' >> .claude/.gitignore
  echo 'skills/lh-*' >> .claude/.gitignore
  # .claude/ ごと外すなら
  echo '*' >> .claude/.gitignore
  ```

- `lh claude uninstall [--global]` は、同じ場所から lh が足したものだけを取り外す。
- `lh init` と `lh update` は、どちらにも入っていなければ `lh claude install` を実行するよう表示する。`lh update` は、入っている hook が古いコマンド名のときも表示する。自分では入れない。
- `--global` で入れるスキルは `disable-model-invocation: true` にする。利用者が `/lh-work` などで呼ぶときだけ読み込まれ、localhub を使わないプロジェクトで AI が読み込むことはない。

### hook

| event | コマンド |
|---|---|
| `SessionStart`（`startup`、`resume`、`clear`、`compact`） | `lh hook session-start` |
| `PostToolUse`（`Write`、`Edit`） | `lh hook track` |
| `PostToolUse`、`UserPromptSubmit` | `lh hook ask-watch` |
| `Stop` | `lh hook flush` |
| `PreToolUse`（`Bash`） | `lh hook check-deny` |
| `PermissionRequest` | `lh hook log-permission`（`.localhub/permission.log` に書く） |

- どの hook も、入力の `cwd` から上にたどって `.localhub/` を探す。見つからなければ何もしない。localhub を使わないプロジェクトには影響しない。
- `lh hook session-start` は、lh の使い方と policy を `additionalContext` で渡す。使い方は、issue と proposal を `lh` で扱うこと、作業の流れ、`lh guide tips`（うまく使うための習慣）への案内、`lh hook ask-watch:` で始まる文の扱い（「AI への届け方」）、`lh agent wait` の使い方。
- 渡す文は 10,000 文字まで（Claude Code の上限）。policy が収まらなければ、収まるところまで渡し、全文は `lh policy` で読むと書き添える。
- hook のエラーは無視し、Claude Code を止めない。`lh` が `PATH` になければ hook は失敗し、`check-deny` も確かめられない。

### 古い版からの移行

`lh update` が、古い版がプロジェクトに書いたものを片付ける。

- lh が書いたままの `.claude/commands/lh-*.md` と `.localhub/hooks/` を消す。`.localhub/hooks/permission.log` は `.localhub/permission.log` に移す。
- `.claude/settings.local.json` から、`.localhub/hooks/` のスクリプトを動かす hook を取り除く。ほかに何も残らなければファイルを消す。
- `CLAUDE.local.md` から、lh が書いたままの `## localhub` の節を取り除く。ほかに何も残らなければファイルを消す。
- `.git/info/exclude` から、lh が足した行を取り除く。その行が外しているファイルが残っている間は、その行を残す。
- `.lh-worktrees/` の worktree を `.localhub/worktrees/` に移す。実行中の run が使っているものは、次の `lh update` まで残す。
- 利用者が変えたファイルは残し、何が残ったかを表示する。

## commands

### command

| 項目 | 内容 |
|---|---|
| Name | `[A-Za-z0-9][A-Za-z0-9_.-]*`、64 文字まで。大文字と小文字を区別せずに一意。変えられる |
| Description | 何のための command か。1 行、200 文字まで。省ける |
| Command | 1 行。`sh -c` で実行するので `&&` も使える。リポジトリに commit したスクリプトを呼ぶ使い方を想定する |
| Directory | worktree のルートからの相対パス。省くとルート |
| Env files | リポジトリ本体のルートからの相対パス。0 個以上 |
| Environment variables | `NAME=value`。0 個以上 |
| Shortcut | オンにすると、`/` とブランチのページの右上にボタンを出す。4 つ以上なら「Run command」ボタン 1 つにまとめ、押すと command の名前と行の一覧を出す |

- `.localhub/lh.db` に保存する。commit されず、値は平文で持つ。
- 環境変数は、lh を起動した環境、Env files、Environment variables の順に重ね、後のものを優先する。
- どの command にも、どの worktree でも同じ値で、`LH_ROOT`（登録したプロジェクトのルートの絶対パス）と `LH_CACHE_DIR`（`.localhub/cache/` の絶対パス）を足す。`.localhub/cache/` がなければ作る。worktree をまたいでキャッシュを共有するのに使う（`ZIG_LOCAL_CACHE_DIR=$LH_CACHE_DIR/zig`）。
- 出力はパイプに出るので、色を出さないプログラムがある。lh を起動した環境に `NO_COLOR` がなければ、`FORCE_COLOR=1` と `CLICOLOR_FORCE=1` を足す。lh を起動した環境に同じ名前があれば、その値を使う。
- Directory と Env files は、`..` やシンボリックリンクで、それぞれのルートの外に出るものを、登録時と実行時に断る。command の中身は制限しない。
- trigger に入っている command と、実行中の command は削除できない。削除すると、その run とログも消える。

### 実行する場所

| 起動 | 場所 | 対象 |
|---|---|---|
| `lh run <name>` | 今いる worktree | 未 commit の変更を含む |
| `/` の shortcut | 専用の worktree | ベースブランチの最新 commit |
| `/branches` の実行ボタン、ブランチのページの shortcut | ブランチを使っている worktree。どこにもなければ専用の worktree | 使っている worktree なら未 commit の変更を含む。専用の worktree ならそのブランチの最新 commit |
| trigger | 専用の worktree。job ごとに 1 つ | event ごとに決まる commit（「trigger」） |

- 同時に実行するのは、すべてのプロジェクトを合わせて `max_runs` 個まで。それを超えた job は waiting のまま、空くのを待つ。`lh run` も待ち、待つあいだはそう表示する。待っている job は、最初の command の run を waiting として出し、そこから取り消せる。
- 実行するプロセスは、`$XDG_STATE_HOME/localhub/run-slots/<i>.lock`（`i` は `max_runs` 未満）のどれかをロックしてから始める。ロックはプロセスが終われば外れるので、異常終了しても残らない。`max_runs` を変えると、次に始めるものから従う。
- 専用の worktree は `.localhub/worktrees/` に detached で作り、使い回す。実行中のものしかなければ、もう 1 つ作る。
- git の対象外のファイル（`node_modules` など）は、専用の worktree に残る。`lh run clean` で消せる（「片付け」）。

### run

- 起動、対象の commit、開始と終了の時刻、終了コード、state を DB に記録する。state は `running`、`succeeded`、`failed`、`cancelled`、`interrupted`。
- 実行はバックグラウンドの `lh` のプロセスが行い、`lh serve` がなくても動く。プロセスがなくなったのに `running` のままの run は、次に読んだときに `interrupted` にする。worktree を用意できないなど、command を始める前に job が終わったときは、その run も同じ state で終える。
- ログは標準出力と標準エラーの末尾約 1000 行を `.localhub/logs/<name>/<run 番号>.log` に置く。1 command につき新しい 20 回分を残し、ログを書くときに古いものを消す。DB の記録は残す。名前を変えるとディレクトリも移す。
- 画面では、ログの ANSI の色（16 色、256 色、24 ビット）と太字、斜体、下線を表示する。ほかの制御コードは表示しない。行の途中の `\r` は、端末と同じく前を上書きする。
- 時間の制限はない。中止はプロセスグループごと止める。

### 片付け

- `lh run clean` は、専用の worktree（`.localhub/worktrees/run-N`）のうち、待っている job も実行中の job もないものそれぞれで `git clean -fdX` を実行し、git が無視するファイル（ビルドの出力、キャッシュ、インストールしたパッケージ）を消す。
- 消さないもの: git が追跡するファイル、追跡せず無視もしないファイル、`lh issue start --worktree` の worktree、`.git` のないフォルダ。
- `--cache` は、待っている job も実行中の job もなければ、`.localhub/cache/` の中身も消す。フォルダは残す。シンボリックリンクはたどらず、リンクだけを消す。
- 使用中のものは飛ばし、そう出す。プロジェクトのロックを取ってから使用中かを調べ、片付けが終わるまで持つので、その間に job は始まらない。
- 片付けたもの、空いた大きさ、失敗したものとその理由を出す。失敗があれば `lh run clean` は 1 で終わる。
- 大きさは画面と同じ形で出す（`7 B`、`512 KB`、`3.0 MB`。1000 ごとに単位を上げ、10 未満は小数 1 桁）。
- `lh serve` は、片付けるものをリクエストのロックの中で決め、片付けはそのロックを外してから行う。その間もほかのリクエストに答える。ただし、同じプロジェクトに書くリクエストは、プロジェクトのロックを待つ間リクエストのロックを持つので、片付けが終わるまでほかのリクエストも待たせる。

### trigger

| 項目 | 内容 |
|---|---|
| Name | `[A-Za-z0-9][A-Za-z0-9_.-]*`、64 文字まで。大文字と小文字を区別せずに一意。変えられる |
| Events | `proposal`、`approved`、`merged`、`closed` から 1 つ以上 |
| Branches | パターンを 1 行に 1 つ。空ならすべて |
| Paths | パターンを 1 行に 1 つ。空ならすべて |
| Commands | 順番付きの command の並び。1 つ以上 |

- `.localhub/lh.db` に保存する。1 プロジェクトに 16 個まで。
- event のどれかが来て、ブランチと paths に当たったときに実行する。ブランチと paths は、どの event でも同じものを使い、下の表のとおりに event ごとに判定する。
- event ごとにブランチを変えたいときは、trigger を分ける。

| event | いつ | ブランチの判定 | 実行する commit | 変更ファイル |
|---|---|---|---|---|
| `proposal` | proposal を作ったとき、ブランチに commit が増えたとき。draft も含む | マージ先 | proposal の最新 commit | proposal の変更全体（分岐点から最新 commit まで） |
| `approved` | 最新の commit が approve されたとき | マージ先 | proposal の最新 commit | proposal の変更全体 |
| `merged` | `lh pr merge` と画面のマージのあと | マージ先 | マージでできた commit | proposal の変更全体 |
| `closed` | マージせずに閉じたとき。open の proposal を削除したときも含む | マージ先 | proposal の最新 commit | proposal の変更全体 |

- proposal のブランチに commit が増えたことは、動いている `lh serve` が見つける（「変更の見張り」）。止まっている間に増えた分は、次に起動したときに 1 回だけ実行する。
- proposal のないブランチと、ベースブランチへの直接の commit では動かない。手で動かすときは、ブランチのページの実行ボタンを使う。

#### パターン

GitHub Actions の `paths` と同じ書き方。ブランチと paths で共通。

- `*` は `/` 以外の 0 文字以上、`**` は `/` を含む 0 文字以上、`?` は `/` 以外の 1 文字。
- 先頭に `!` を付けると除外。名前ごとに、当たった行のうち一番下の行で、対象か除外かが決まる。どの行にも当たらなければ対象外。
- paths は、変更ファイルのどれか 1 つでも対象なら当たり。ブランチは、その名前が対象なら当たり。
- 除外の行だけのものは保存を断る。

#### 実行

- 当たった trigger は同時に実行する。job ごとに専用の worktree を使う。
- 1 つの job の中では、command を順に実行し、失敗したところで止める。
- job は、どの event で動いたかを持つ。実行中に、同じ trigger の同じ event が次に来たとき:
  - `proposal` は、同じ proposal の実行中の job を中止して、最新の commit で実行し直す。
  - `merged` は終わるのを待ち、最新のマージの commit だけを実行する。自動では中止しない。
  - `approved` と `closed` は毎回実行する。
- `lh pr check <id>` と proposal の画面のボタンは、events に `proposal` を含み、ブランチと paths に当たる trigger を、最新の commit で実行し直す。
- command には次の環境変数を足す。`LH_EVENT`（event）、`LH_TRIGGER`（trigger の名前）、`LH_BRANCH`（proposal のブランチ）、`LH_BASE_BRANCH`（マージ先）、`LH_COMMIT`（実行する commit）、`LH_PROPOSAL`（proposal の番号）。
- 結果は job ごとに記録する。proposal の画面と `lh pr show` には、その proposal の job を、trigger と event の組ごとに最新のものだけ出す。`/` には、ベースブランチにマージした `merged` の、trigger ごとの最新の job を出す。command や trigger を削除しても、名前と成否は残る。
- 失敗してもマージは戻さない。

#### マージの条件

- マージ前に成功が必要な trigger は、trigger ではなくマージの設定で選ぶ（Settings > General、`lh trigger require`）。選べるのは、events に `proposal` を含む trigger。
- 選んだ trigger のうち、その proposal でブランチと paths に当たるものが、すべて最新の commit で `proposal` の job として成功していなければ、マージできない。未実行と実行中も同じ。マージ先が進んでも、結果はそのまま使う。
- trigger が試すのはブランチだけなので、open の proposal でマージ先が進んだあとは、`proposal` と `approved` の成功にそう添える。`succeeded` を灰色にして「<マージ先> has moved since」と出す。コンフリクトしていれば、`succeeded` の代わりに `outdated` と「conflicts with <マージ先>」を出す。画面と `lh pr show` で同じ。確かめ直すには、`lh pr update` でマージ先を取り込む。
- 当たらない trigger は、マージの条件に数えない。
- 選んだかどうかは trigger の印として DB に持ち、名前を変えても外れない。events から `proposal` を外した trigger は外れる。

AI が書いたコードが自動で動くので、本番用の値を持つ command は入れない。画面でそう案内する。

### ブランチ

- 一覧はローカルのブランチを毎回 git から読む。DB には持たない。
- 各ブランチに、最後の commit、proposal へのリンク、issue へのリンク、実行ボタン、削除ボタンを出す。issue は、ブランチに直接つながるものと proposal を通してつながるものを出す。
- 削除できるのは、proposal がマージ済みでその後の commit がないブランチと、ベースブランチに全 commit が含まれ open の issue につながっていないブランチ。
- ベースブランチ、open の proposal があるブランチ、別の proposal のマージ先は削除できない。
- worktree の扱いはマージ後の削除と同じ。

## CLI

コマンドの一覧は `lh help`、オプションは `lh <command> --help` で見る。

- コマンドは対象ごとにまとめる。
  - `lh issue`: create list show edit close reopen delete history start link unlink block unblock import
  - `lh pr`: create list show edit close reopen delete history diff ready draft approve request-changes withdraw check update merge link unlink
  - `lh comment`: add reply edit delete resolve unresolve react
  - `lh agent`: ask wait
  - `lh claude`: install uninstall
  - `lh hook`: session-start track flush check-deny log-permission ask-watch run-job generate safe-rm
  - そのほかは 1 語: attach、status、settings、serve、memory、policy、template、desk、label、config、command、trigger、run、init、update、uninstall、guide、help、version
- `lh issue` と `lh pr` の show、edit、close、reopen、delete、history は、ほかの種類の番号を断る。
- 古い短い形（`lh show`、`lh reply`、`lh ask`、`lh install-claude`、`lh session-start` などの hook 名、`lh proposal`）も使える。`lh show` などは issue と proposal の両方を受け取る。
- 対象プロジェクトは、今のフォルダから上にたどって見つけた `.localhub/` のプロジェクト。コマンド名の前の `--root <パス>` で、別のフォルダを対象にできる（`lh --root ../app issue list`）。
  - `--root` のフォルダには `.localhub/` がなければならない。上にはたどらない。`lh --root <パス> init` は、そのフォルダを初期化する。
  - `--root` のパスも、コマンドに渡すファイルの相対パスも、lh を起動したフォルダから。
  - git は、起動したフォルダではなく `--root` のフォルダで動かす。
- 一覧を受け取るオプション（`lh command edit` の `--env-file` と `--env`、`lh trigger edit` の `--on`、`--command`、`--branch`、`--path`、`lh trigger require`）は、一覧を置き換える。空にするオプションは別にある（`--no-env`、`--none` など）。
- ない関連、リンク、parent、sub-issue、reaction、label を外そうとしたときは、変更がなかったと表示して 0 で終わる。Updated は変えない。
- `list`、`show`、`cancel`、`clean` は command の名前に使えない。
- `lh status` は、`.localhub/worktrees/` と `.localhub/cache/` の大きさも出す。
- `lh run <name>` は出力を端末にも出し、command の終了コードで終わる。
- `lh pr create` は、今のブランチとそのブランチの issue を使う。タイトルを省くと issue のタイトル、issue がなければ最初の commit の件名を使う。
- `lh issue start` を、ブランチを持つ issue に `--branch` なしで使うと、最後に作ったブランチに切り替える。`--branch` を付けると 2 つ目以降のブランチを作る。
- `lh issue unlink` は、issue からブランチを外す。git のブランチは残す。削除した issue からも外せるので、そのブランチを別の issue につなげられる。event は残さない。
- `lh issue list` と `lh pr list` は、`--state` を省くと open を出す。
- 読むだけのコマンドは `--json` を受け取り、文字の代わりに JSON を 1 行で出す。API に同じものがあれば、その応答と同じ形。API にないもの（`lh status` など）は、API と同じ camelCase のキーを使う。

## DB

`.localhub/lh.db` に、sqbyte で SQLite 3 形式のファイルとして保存する。

- 外部キーを検査する（sqbyte の初期値）。
- 書き込みは lh のロックを取り、`BEGIN IMMEDIATE` で 1 つのトランザクションにまとめる。git の操作を伴うときも、同じロックの中で行う。
- 時刻は UTC の `2026-01-31T09:15:00Z` 形式。
- `PRAGMA auto_vacuum = full` で作る。attachment を削除すると、DB のファイルも小さくなる。
- スキーマのバージョンは `PRAGMA user_version` に入れる。古いバージョンの DB は、開いたときに 1 つのトランザクションで最新にする。`lh` が知らない新しいバージョンの DB は開かず、`lh` の更新を求める。
- trigger を持たないバージョンの DB を最新にするとき、Proposal Check の設定は trigger `proposal-check`（event `proposal`。必須だったならマージの条件に入れる）に、After Merge の設定は trigger `after-merge`（event `merged`）にする。command がない設定は移さない。過去の job と run は、これらの trigger のものにする。
- mark を state と別に持たないバージョンの DB を最新にするとき、draft の proposal は open で `is_draft` が 1 のものに、merged の proposal はマージの commit を持つ closed のものに、blocked の issue は理由を持つ open のものにする。
- 最新にする間は外部キーの検査を止め、テーブルを作り直す。コミットの前に `PRAGMA foreign_key_check` で確かめる。
- `config`、`policy.md`、`templates/`、`memory/`、`desk/` はファイルのまま。run のログは `logs/` にファイルで置く。

```mermaid
%%{init: {'theme': 'neutral'}}%%
erDiagram
    items ||--o| issues : "kind = issue"
    items ||--o| proposals : "kind = proposal"
    items ||--o{ comments : ""
    items ||--o{ events : ""
    items ||--o{ attachments : ""
    files ||--|{ attachments : ""
    files ||--o{ file_parts : ""
    issues ||--o{ issue_branches : ""
    issues ||--o{ issue_dependencies : ""
    issues ||--o{ issue_relations : ""
    issues |o--o{ issues : "parent"
    issues ||--o{ issue_labels : ""
    labels ||--o{ issue_labels : ""
    issues ||--o{ edited_files : ""
    issues ||--o{ proposal_issues : ""
    proposals ||--o{ proposal_issues : ""
    proposals ||--o{ legacy_reviews : ""
    items ||--o{ revisions : ""
    comments ||--o{ revisions : ""
    comments ||--o{ comments : "reply"
    items ||--o{ visits : ""
    items ||--o{ reactions : ""
    comments ||--o{ reactions : ""
    comments ||--o{ events : ""
```

テーブルの定義は [`src/lib/schema/`](../src/lib/schema/) にある。`1.sql` が最初のバージョンで、`2.sql` 以降は前のバージョンとの差分。

- `issues.state` と `proposals.state` は `open` か `closed`。mark の規則は CHECK 制約で守る。
  - `issues.blocked_reason` は blocked の間だけ値を持ち、open のときだけ持てる。`closed_at` は closed のときだけ持つ。
  - `proposals.is_draft` は open のときだけ 1 にできる。`merge_commit` は closed のときだけ持てる。`finished_at` は closed のときだけ持つ。`branch` は draft でない open のとき必須。
  - 1 つのブランチの open の proposal は、部分インデックス（`WHERE state = 'open'`）で 1 つに限る。
- `issue_relations` は、1 つの組を 1 行で持ち、番号の小さいほうを `issue_id` に入れる。
- `issues.parent_id` は parent の issue。なければ NULL。
- `proposals.published_url` は、proposal を publish した pull request の URL。なければ NULL。`published` の mark はこれから求める。
- `labels.name` は `COLLATE NOCASE` で一意。`issue_labels` は issue か label が消えると一緒に消える。

- `items.updated_at` は、item、comment、event、attachment のどれかが変わるたびに更新する。一覧の Updated はこの値を出す。新しい commit、reaction、AI への依頼では変わらない。
- `visits` は、AI がその item を `lh issue show` か `lh pr show` で最後に見た時刻を持つ。
- `reactions.comment_id` が NULL なら item への reaction。
- `revisions` は編集前の文章を 1 回の編集につき 1 行持つ。`comment_id` が NULL なら item の文章。`replaced_by_kind` と `replaced_by` は編集か削除をした人。
- 削除は `is_deleted` を 1 にし、`deleted` の event を残す。行と文章は消さない。
- `closed` の event の `detail` に、閉じる前の mark（`draft`、`blocked`）か、mark がなければ `open` を入れる。`reopen` はこれを使う。
- `proposals.base_commit` と `head_commit` は、マージまたは close の時点で書く。open の間は git から求める。

## API

`lh serve` が `/api/` で返す。画面は `lh` と同じバイナリに入っているので、API にバージョンは付けない。応答の形は [`web/src/api/types.ts`](../web/src/api/types.ts) に、API のコードは [`src/api/`](../src/api/) にある。

- プロジェクトの API は `/api/projects/<name>/` の下。下の表のパスは、この下からのもの（`/api/projects/sqbyte/items`）。
- プロジェクトの外の API:

| メソッドとパス | 内容 |
|---|---|
| `GET /api/projects` | 登録したプロジェクト。最後に動きがあった順。`problem` は開けない理由。`isMissing` はフォルダがないか。`version` は `.localhub/` を最後に最新にした lh の版で、記録がなければ空、読めなければ `null` |
| `GET /api/projects/<name>/size` | `.localhub/` のバイト数。`.localhub/worktrees/` と `.localhub/cache/` を除いたもの（`localhubBytes`）、`.localhub/worktrees/` のもの（`worktreeBytes`）、`.localhub/cache/` のもの（`cacheBytes`）。`.localhub/` がなければどれも `0` |
| `GET /api/update` | 動いている版、インストールされた lh の版（実行できなければ `null`）、ファイルがそれより古いプロジェクト、`POST` のあとに `lh serve` を起動し直すか |
| `POST /api/update` | `project` があればそのプロジェクトだけ、なければ古いプロジェクトすべてで `lh update` を実行する。インストールされた lh のほうが新しく、失敗がなければ、応答のあとに `lh serve` を起動し直す。未登録の `project` は 404、インストールされた lh を実行できなければ 409 `lh_not_runnable` |
| `PATCH /api/projects/<name>/registration` | `name` と `isVisible`。変えるものだけを送る。URL での形が重なれば 409 `name_taken` |
| `DELETE /api/projects/<name>/registration` | 登録を外す。フォルダがあれば 409 `invalid_state`。応答は `GET /api/projects` と同じ |
| `GET /api/activity` | `lh serve` のログ（「ログ」）。新しい順。`at` は UTC の時刻、`project` はパスのプロジェクトの URL での名前で、なければ `null`。それ自体はログに入らない |
| `GET /api/projects/<name>/activity` | そのプロジェクトのログ。形は `GET /api/activity` と同じ |
| `GET /api/global-settings` | global settings。`defaultMaxRuns` は `maxRuns` が `0` のときに使う数 |
| `PATCH /api/global-settings` | 変えるものだけを送る。応答は `GET` と同じ |
| `GET /api/revision` | global settings と、すべての登録プロジェクトの DB、config、policy、proposal の雛形、memory、desk の最上位、ブランチのどれかが変わると変わる値。serve が「変更の見張り」で作っておいたものを返す。画面は 2 秒ごとに見て、変われば読み直す |

- global settings のロックが取れないときは 409 `config_locked`、読めないときは 500 `invalid_config`。
- 開けないプロジェクトの API は 409 `project_unavailable`、登録にない `name` は 404 `not_found`。

### 共通

- `127.0.0.1` だけで待ち受け、起動ごとのトークンを cookie で確かめる。GET 以外では `Origin` も確かめる。
- JSON のキーは camelCase。
- GET 以外の JSON の応答は、変更後の item 全体を返す。
- 編集は、読み込んだときの `revision`（編集した回数）を送る。保存されている値と違えば 409 `edit_conflict` を返す。
- 削除した comment と item は `isDeleted` が `true` で、`body` と `bodyHtml` が `null` になる。item の `title` は残る。

エラーの形:

```json
{ "error": { "code": "unresolved_comments", "message": "unresolved comments: #13.1 #13.3" } }
```

| HTTP | `code` |
|---|---|
| 400 | `invalid_request` |
| 401 | `unauthorized` |
| 403 | `forbidden_origin`、`not_author` |
| 404 | `not_found` |
| 409 | `edit_conflict`、`stale_commit`、`branch_has_proposal`、`has_dependents`、`invalid_state`、`not_approved`、`unresolved_comments`、`merge_conflict`、`uncommitted_changes`、`command_in_use`、`check_not_passed`、`name_taken`、`config_locked`、`project_unavailable`、`lh_not_runnable` |
| 413 | `file_too_large` |
| 500 | `internal_error`、`invalid_config` |

### エンドポイント

| メソッドとパス | 内容 |
|---|---|
| `GET /api/repository` | プロジェクト名、`userName`、settings。`requiredTriggers` はマージ前に成功が必要な trigger の名前。`isBaseBranchSet` が `false` のとき、`baseBranch` は `main` か `master` のうちあるもの |
| `PATCH /api/settings` | 変えるものだけを送る。`baseBranch` の `""` は `main` か `master`。`requiredTriggers` は一覧を置き換え、ない trigger や events に `proposal` を含まない trigger なら 400。応答は `GET /api/repository` と同じ |
| `GET /api/branches` | ローカルのブランチ。commit の新しい順。`issue` はブランチを作った issue、`proposal` は open の proposal、`issues` は `issue` と proposal にリンクした issue。`deleteBlocker` は削除できない理由で、できれば `null` |
| `POST /api/branches` | `from`（省くとベースブランチ）の最新 commit にブランチを作る。どの worktree も切り替えない。名前が正しくないか、同じ名前があれば 400。応答は `GET /api/branches` と同じ |
| `DELETE /api/branches?name=feature/login` | 「ブランチ」の条件を満たさなければ 409 `invalid_state`。応答は `GET /api/branches` と同じ |
| `GET /api/commands` | 名前の順 |
| `POST /api/commands` | `name` と `line` 以外は省ける。応答は作った command |
| `GET /api/commands/test` | command と、新しい順に 50 件の run。名前は大文字と小文字を区別しない |
| `PATCH /api/commands/test` | 変えるものだけを送る。`envFiles` と `env` は一覧を置き換える。応答は command |
| `DELETE /api/commands/test` | trigger に入っているか実行中なら 409 `command_in_use`。応答は `GET /api/commands` と同じ |
| `POST /api/commands/test/runs` | `branch` の場所で実行する（「実行する場所」）。省くとベースブランチ（shortcut）。応答はログ付きの run |
| `GET /api/runs/7` | ログ付きの run。`name` と `line` は実行したときのもの、`commandName` は今の名前で、削除後は `null`。`state` は、job が始まる前は `waiting`。`origin` は `cli`、`shortcut`、`branch`、`trigger` |
| `POST /api/runs/7/cancel` | run と、trigger なら同じ job の後に続く command を中止する。応答は `GET /api/runs/7` と同じ |
| `POST /api/clean` | `lh run clean` と同じ（「片付け」）。`cache` が `true` なら `--cache`。応答は、片付けたもの（`cleaned` の `path` と `freedBytes`）、使用中で残したもの（`busy`）、失敗したもの（`failed` の `path` と `problem`）、合計（`freedBytes`） |
| `GET /api/triggers` | 作った順。`isRequired` はマージの条件に入っているか（読むだけ）。`baseJobs` は、events に `merged` を含む trigger の、ベースブランチでの最新の job |
| `POST /api/triggers` | `name`、`events`、`commands` 以外は省ける。`events` が空、パターンが正しくない、除外だけなら 400。応答は `GET /api/triggers` と同じ |
| `PATCH /api/triggers/check` | 変えるものだけを送る。`branches`、`paths`、`commands` は一覧を置き換える。応答は `GET /api/triggers` と同じ |
| `DELETE /api/triggers/check` | 削除する。実行中の job は最後まで動かす。応答は `GET /api/triggers` と同じ |
| `POST /api/proposals/13/check` | events に `proposal` を含み、ブランチと paths に当たる trigger を、最新の commit で実行する。実行中のものは中止する。当たる trigger がなければ 409 `invalid_state`。応答は item |
| `GET /api/policy` | policy がなければ `body` は空 |
| `PUT /api/policy` | `revision` は編集を始めたときの値。変わっていれば 409 `edit_conflict` |
| `GET /api/templates/proposal` | proposal の雛形。形は `GET /api/policy` と同じ。ファイルがなければ既定の文。知らない種類なら 404 |
| `PUT /api/templates/proposal` | `PUT /api/policy` と同じ |
| `GET /api/patterns` | memory。新しい順 |
| `POST /api/patterns` | `context` は省ける。空なら `general`。`pattern` が空なら 400。応答は `GET /api/patterns` と同じ |
| `PATCH /api/patterns/p001` | 変えるものだけを送る。ない id なら 404。応答は `GET /api/patterns` と同じ |
| `DELETE /api/patterns/p001` | ない id なら 404。応答は `GET /api/patterns` と同じ |
| `GET /api/desk?path=` | desk のフォルダの `entries`。フォルダ、ファイルの順に `name`、`kind`（`directory` か `file`）、`size`、`modifiedAt`。`path` を省くと最上位で、まだなければ空 |
| `GET /api/desk/file?path=` | ファイルの `size`、`modifiedAt`、`mediaType`、`isText`、`body`、`revision`、ハイライトした `lines`、Markdown なら `bodyHtml`。テキストでなければ `body` と `lines` は空 |
| `GET /api/projects/<name>/desk/raw?path=` | ファイルそのもの。`Content-Type` は拡張子から。`Content-Security-Policy: sandbox` を付ける。画像の表示に使う |
| `PUT /api/desk/file?path=` | `body` と `revision`。`revision` がなければ新しいファイルを作り、あれば 409 `invalid_state`。あれば、そのファイルの今の `revision` と同じときだけ置き換え、違えば 409 `edit_conflict`。応答は `GET /api/desk/file` と同じ |
| `POST /api/desk/folder?path=` | フォルダを作る。あれば 409 `invalid_state`。応答は `{"path": ...}` |
| `POST /api/desk/move` | `from` を `to` に移す。`to` があれば 409 `invalid_state`、自分の中なら 400。応答は `{"path": <to>}` |
| `DELETE /api/desk?path=&recursive=` | 削除する。中身のあるフォルダは `recursive` がなければ 409 `invalid_state`。応答は `{"path": ...}` |
| `GET /api/desk/search?q=` | `hits`。`path`、`line`、`text`。名前に当たれば `line` と `text` は `null` |
| `POST /api/issues` | `title` 以外は省ける。応答は作った item |
| `POST /api/proposals` | 省いたものは `lh pr create` と同じ初期値になる。`branch` を省けるのは draft だけ。応答は作った item |
| `GET /api/items?kind=&state=&q=&verdict=&type=&label=&issue=&sort=&dir=&page=&perPage=` | 一覧 |
| `GET /api/items/13` | item と comment、時系列 |
| `PATCH /api/items/13` | タイトルと本文 |
| `DELETE /api/items/13` | 削除 |
| `GET /api/items/13/revisions?comment=2` | 履歴を古い順に。`comment` を省くと item の履歴。`title` は comment では `null` |
| `PUT /api/items/13/state` | `closed` で閉じ、`open` で reopen する |
| `PUT /api/items/13/branch` | open の proposal のブランチを決める |
| `PUT /api/items/3/blocked` | blocked の mark を理由と付ける。`null` で外す。open の issue だけ |
| `PUT /api/items/13/draft` | draft の mark を付ける、外す。open の proposal だけ |
| `PUT /api/items/3/type` | `null` で未分類に戻す。issue だけ |
| `PUT /api/items/3/labels` | issue の label を送った名前の集まりにする。ない名前は label を作る。issue だけ |
| `GET /api/labels` | 名前の順。`issueCount` は削除していない issue の数 |
| `POST /api/labels` | `color` を省くと、使っている label が一番少ない色にする。同じ名前があれば断る。応答は `GET /api/labels` と同じ |
| `PATCH /api/labels?name=UI` | 名前と色。どちらも省ける。応答は `GET /api/labels` と同じ |
| `DELETE /api/labels?name=UI` | label を削除し、issue から外す。応答は `GET /api/labels` と同じ |
| `POST /api/items/13/comments` | `parent` は reply のときだけ。行 comment は、見ていた先頭 commit と位置を足す |
| `PATCH /api/items/13/comments/2` | 本文 |
| `DELETE /api/items/13/comments/2` | 削除 |
| `PUT /api/items/13/comments/2/resolved` | resolve、unresolve |
| `PUT /api/items/13/reactions/ok`、`PUT /api/items/13/comments/2/reactions/ok` | reaction を付ける。自分の前の reaction と入れ替わる |
| `DELETE /api/items/13/reactions/ok`、`DELETE /api/items/13/comments/2/reactions/ok` | 自分の reaction を外す |
| `PUT /api/items/3/dependencies/2`、`DELETE /api/items/3/dependencies/2` | issue の依存先に #2 を足す、外す。循環する依存は 400 |
| `PUT /api/items/3/related/4`、`DELETE /api/items/3/related/4` | issue どうしを関連付ける、外す。どちらの issue から見ても同じ |
| `PUT /api/items/3/parent/2`、`DELETE /api/items/3/parent/2` | issue を #2 の下に置く（別の parent からは移す）、#2 の下から外す。循環は 400 |
| `PUT /api/items/2/sub-issues/3`、`DELETE /api/items/2/sub-issues/3` | 同じことを parent の側から |
| `PUT /api/items/13/issues/3`、`DELETE /api/items/13/issues/3` | proposal に issue をリンクする、外す |
| `POST /api/items/13/ask` | `note` は空でもよい。待っている依頼があれば 409 `invalid_state` |
| `DELETE /api/items/13/ask` | 待っている依頼を取り消す |
| `POST /api/items/13/attachments?name=login.webp` | 本体をそのまま送る |
| `GET /api/attachments/5/preview` | コードとテキストのハイライト済みの HTML。Markdown は `bodyHtml` に整形した HTML を入れる |
| `DELETE /api/attachments/5` | 削除 |
| `GET /files/5/login.webp` | attachment の本体。`?download` でダウンロード |
| `GET /api/proposals/13/diff?from=&to=&path=` | 解析済みの diff。省くと、`from` はベースブランチとの merge-base、`to` は先頭 commit。`path` を付けると、そのファイルだけを `folded` の上限なしで返す（`huge` を除く）。diff にないファイルなら 404 |
| `POST /api/proposals/13/verdicts` | verdict と、見ていた commit。verdict が `null` なら取り消す。取り消す verdict がなければ 409 `invalid_state` |
| `GET /api/proposals/13/conflicts` | コンフリクトの箇所と、調べた 2 つの commit |
| `POST /api/proposals/13/conflicts/preview` | `resolution` と同じ内容を送る。解決後のファイルとブランチの先頭との diff を返す。何も変えない |
| `POST /api/proposals/13/conflicts/resolution` | 調べた 2 つの commit と解決を送り、merge commit を作る |
| `POST /api/proposals/13/merge` | 応答の item に `keptBranchReason` を足す。ブランチを残したときの理由で、ほかは `null`。publish した proposal は断る |
| `POST /api/proposals/13/publish` | 見た `commit` を送り、`lh pr publish` と同じく pull request にする。応答は item。gh が失敗したら 502 と `publish_failed`、`message` に gh の stderr |
| `GET /api/commits?ref=&page=&perPage=` | ブランチの commit を新しい順に返す。`ownCommits` はベースブランチにないものすべて、`sharedCommits` はあるものの 1 ページ分 |
| `GET /api/commits/d4e5f6?path=` | commit のメッセージと、最初の親からの解析済みの diff。`path` は proposal の diff と同じ |
| `GET /api/tree?at=` | ファイル一覧。`at` は `<ブランチか commit>/<パス>` |
| `GET /api/blob?at=` | ファイルの中身。ハイライト済みの HTML を 1 行ずつ返す。Markdown のファイル（`.md`、`.markdown`）なら、整形した HTML も `html` に入れる。ほかは `null`。`mediaType` は拡張子から |
| `GET /api/raw?at=` | ファイルそのもの。`Content-Type` は拡張子から。`Content-Security-Policy: sandbox` を付ける。画像の表示に使う |

`at` は、実在するブランチ名か commit で始まる部分と、残りのパスに分ける。git では `a` と `a/b` の 2 つのブランチを同時に作れないので、分け方は 1 つに決まる。応答の `ref` と `path` に、分けた結果を入れる。

verdict、行 comment、コンフリクトの解決、マージは、見ていた commit を送り、ブランチの先頭と違えば 409 `stale_commit` を返す。

一覧（`GET /api/items`）:

- `state` は `open`、`closed`、`all`。省くと `all`。
- `perPage` は件数か `all`。省くと 50。
- `q` はタイトルの一部。大文字と小文字を区別しない。
- `verdict` は `approved`、`changes_requested`、`none`。proposal だけに使う。
- `type` は issue の type か、未分類の `none`。issue だけに使う。`issueType` は未分類なら `null`。
- `label` は重ねられる。すべての label を持つ issue だけを出す。大文字と小文字は区別しない。issue だけに使う。`labels` は名前の順。
- `sort` は応答のキー名。値がない item は、どちらの向きでも最後に置く。値が同じなら番号の大きい順。
- `counts` は、`state` 以外の条件に合う item の、open と closed とその合計の件数。
- issue の `blockedReason` は自分に付いた blocked の理由で、ほかは `null`。`blockedBy` は、直接か別の issue を挟んで待っている、blocked の issue の番号。item の応答にもある。`waitsFor` は依存先のうち閉じていない issue。

item（`GET /api/items/13`）:

- `isDraft` は draft の mark、`isMerged` は merged の mark。`publishedUrl` は publish した pull request の URL で、ほかは `null`。一覧にもある。
- ほかの item へのリンク（`issues`、`proposals`、`dependsOn` など）は `state` と `mark` を持つ。`mark` は `blocked`、`draft`、`merged`、`published` か `null`。
- `verdict` は最新の commit に付いた最後のもの（「verdict」）。
- `approveBlockers` は approve を止めている理由のエラーコード。
- `isBehindBase` は、ブランチにないマージ先の commit があれば `true`。open の proposal 以外では `false`。
- `mergeBlockers` はマージを止めている理由の `code` と `message`。マージと同じ処理で調べる。コンフリクトは含めず、`mergeability` で返す。draft でない open の proposal 以外と、ブランチが見つからないときは空。一覧には入れない。
- `jobs` は、この proposal の job を、trigger と event の組ごとに最新のものだけ並べたもの。この形を job と呼ぶ。`trigger` は実行したときの trigger の名前、`event` は job を動かしたもの。`isRequired` は、`event` が `proposal` で、今の trigger がマージの条件に入っているとき `true`。trigger が消えていれば `false`。`state` は run の state に、始まる前の `waiting` を足したもの。`note` は、worktree の用意に失敗したときなど、command の前で止まった理由。
- `excerpt` は、comment を付けた commit での、その行までの 3 行。
- commit の `isReplaced` は、rebase や amend で履歴から外れた commit。`isMerge` は、親が 2 つ以上の commit。どちらも git から求める。
- event の `detail` は、`blocked` では理由、`branch_started` と `branch_deleted` ではブランチ名、`closed` では閉じる前の mark か `open`、`asked` では添えた一言、`typed` では新しい type（未分類に戻したら `null`）、`published` では pull request の URL。
- issue の `dependents` は、この issue に依存している issue。`related` は、依存関係のない関連 issue。`parent` は parent（なければ `null`）、`subIssues` は sub-issue。

解析済みの diff のファイル:

- `change` は `added`、`modified`、`deleted`、`renamed`。`oldPath` は `renamed` のときだけ。
- `blob` は変更後のファイルの git のハッシュ。`deleted` では `null`。
- `folded` は、`hunks` を省いた理由。省いていなければ `null`。ファイルの一覧と `addedCount`、`removedCount` は省かない。
  - `generated`: 生成物、vendor、lock ファイル。パス（`__generated__/`、`dist/`、`vendor/`、`node_modules/`、`*.lock`、`package-lock.json`、`pnpm-lock.yaml`、`go.sum`、`*_pb.js`、`*_pb.d.ts`、`*.pb.go`、`*.min.js`、`*.min.css`、`*.map`）と、`to` の一番上の `.gitattributes` の `linguist-generated` で決める。
  - `large`: 追加と削除が 1000 行を超えるか、行のテキストが 100 KB を超える。
  - `total`: 前のファイルと合わせて表示する行が 20,000 行を超える。
  - `huge`: 表示する行が 20,000 行を超えるか、テキストが 2 MB を超える。`path` を付けても省く。
  - 省いたファイルは、ハイライトもしない。conflicts の preview は `huge` だけを省く。
- `html` は、トークンを `<span class="hl-keyword">` のように囲む。種類は `keyword`、`string`、`number`、`comment`。

コンフリクト（`GET /api/proposals/13/conflicts`）:

- `kind` は `text`、`deletion`（片方が変更、片方が削除）、`binary`、`unsupported`（画面では解決できないもの）。
- `segments` は `text` のときだけで、つなげるとファイル全体になる。`line` はブランチ側の行番号。
- `deletedBy` は `deletion` のときだけで、`branch` か `base`。
- `branchCommits` と `baseCommits` は、分岐してからそのファイルを変えた commit。

解決は、ファイルごとに `{ "path": "…", "content": "…" }` か、どちらかの側をそのまま使う `{ "path": "…", "side": "base" }` を送る。削除した側を選ぶと、ファイルを削除する。足りないファイルがあれば 409 `merge_conflict` を返す。

Markdown とリンク、シンタックスハイライト、diff の解析は Zig で行い、`bodyHtml` と解析済みの diff を返す。`bodyHtml` は生の HTML をエスケープしてある。時系列の並べ替えは画面の関数で行う。

Markdown は GitHub に近い形で整形する。

- 見出しは `#` と、1 行の段落の下の `===`（h1）か `---`（h2）。末尾の `#` は消す。
- 強調は `*a*`、`_a_`、`**a**`、`__a__`、`~~a~~`。単語の中の `*` と `_` は強調にしない。
- リストは `-`、`*`、`+`、`1.`、`1)`。番号は 1 以外からも始められる。項目の本文の位置まで字下げした行は、その項目の中（入れ子のリスト、コード、段落）になる。`- [ ]` と `- [x]` はチェックボックスになる。
- `> [!NOTE]`、`[!TIP]`、`[!IMPORTANT]`、`[!WARNING]`、`[!CAUTION]` で始まる引用は、アラートになる。
- コードは ` ``` ` か `~~~` で囲む。閉じるのは同じ文字が同じ数以上並んだ行。
- `http://` と `https://` の URL、`<https://…>` はリンクになる。リンクの中ではリンクにしない。
- `\` の後の記号はそのまま出す。

` ```svg ` のブロックは、中身を base64 にした `data:` の `<img>` にする。`<img>` の SVG はスクリプトを動かさず、外のものを読まない。`width` がなく `viewBox` があれば、その幅を `width` にする。画面では幅は 640px（本文が狭ければ本文の幅）まで、高さは 480px までに収める。

生の HTML のうち、画像の大きさを決める `<img>` だけは通す。

- 形は `<img src="/files/5/a.webp" alt="…" width="100" height="80">`。末尾は `/>` でもよい。属性は `src`、`alt`、`width`、`height` だけ。`src` は必須で、ほかは省略できる。同じものは 1 回まで。値は `"` か `'` で囲む。
- `src` は Markdown の画像と同じく、attachment（`/files/…`）だけ。ほかのサイトの画像、`javascript:`、`data:` は通さない。
- `width` と `height` は数字、数字と `px`、数字と `%` のどれか。`100px` は `100` にし、`50%` はそのまま属性に入れる。
- 元の文字列は使わず、lh が値をエスケープして `<img>` を組み立てる。ほかの属性、引用符のない値、ほかのタグがあれば、全体をエスケープしたままにする。コードの中ではコードのまま。
- 画面では、`width` も `height` もない画像を小さく（幅 360px、高さ 240px まで、縦横比はそのまま）出す。クリックで大きく出し、もう一度のクリックで閉じる。`width` か `height` があればその大きさで出す（幅は本文の幅まで）。

GitHub と同じく、`<details>` と `<summary>` で折りたたむ部分を書ける。

- 1 行が `<details>` か `<details open>` だけなら折りたたみが始まり、`</details>` だけの行で終わる。行頭の空白は 3 つまで。入れ子にできる。閉じていなければ本文の終わりで閉じる。
- 次の行（間に空行があってもよい）か同じ行の `<summary>…</summary>` が見出しになる。見出しの中は Markdown のリンクや参照として扱う。なければ見出しなしの `<details>` にする。
- 間の行は Markdown として整形する。ほかの属性やタグはエスケープしたまま。コードの中ではコードのまま。

Markdown の ` ```mermaid ` のブロックは `<pre class="mermaid">` にし、画面が図にして出す。

- Mermaid は CDN（jsDelivr）から、固定した版を読む。lh のバイナリには入れない。
- CDN のコードは `/mermaid.html` の iframe の中だけで動かす。iframe は `sandbox="allow-scripts"`（allow-same-origin なし）で、lh の API には届かない。`/mermaid.html` は自分の CSP で CDN を許し、ページの CSP は `script-src 'self'` のまま。
- 画面はブロックの文を postMessage で送り、図の高さを受け取って iframe の高さにする。描けるまで、また描けなければ（オフライン、図の誤り）ブロックをコードのまま出す。
- 描けるまでの iframe は、幅を保ったまま高さ 0 で見えなくしておく。iframe は描いてすぐ高さを送るので、画面の外にある図も描ける。

## Web 画面

`web/` に置く。Bun、TypeScript、Solid 2、soluid、Vite を使う。

下の表は、1 つのプロジェクトのページ。パスは `/projects/<name>` の下からのもの。`/` のダッシュボードと `/settings` の Global Settings は「複数のプロジェクト」を見る。`/activity` はすべてのプロジェクトのログで、ダッシュボードの「Activity」から開く。上部のバーには、プロジェクトを選ぶメニューと、Global Settings の歯車を置く。

| パス | 画面 |
|---|---|
| `/` | open の issue と proposal。proposal には次にすることを出す。見出しのクリックでソート |
| `/issues`、`/proposals` | 一覧。state、タイトル、type と label（issue だけ）、verdict（proposal だけ）で絞り込み、見出しのクリックでソート。条件は URL に入る |
| `/issues/new`、`/proposals/new` | 作成 |
| `/branches` | ブランチの一覧と作成、削除 |
| `/docs?file=` | ベースブランチの文書。最上位の README、LICENSE、CONTRIBUTING、CHANGELOG、CODE_OF_CONDUCT、SECURITY（拡張子は問わない）と Markdown のファイル、`docs/` の Markdown のファイル。`file` がなければ最初のもの（README があれば README） |
| `/desk?folder=&file=&q=` | desk。左にフォルダの中身、右に `file` のファイル。`q` があれば検索の結果 |
| `/activity` | このプロジェクトのログ（「ログ」）。時刻、メソッド、パス、status（400 以上は赤）、かかった時間。2 秒ごとに読み直す |
| `/settings` | Settings の Policy タブ。policy の表示と編集 |
| `/settings/templates` | Templates タブ。proposal の雛形の表示と編集 |
| `/settings/memory` | Memory タブ。memory の一覧と検索、追加、編集、削除 |
| `/settings/commands` | Commands タブ。command の一覧と登録 |
| `/settings/commands/<name>` | command の内容と run の一覧 |
| `/settings/commands/<name>/edit` | command の編集と削除 |
| `/settings/runs/<run>` | run のログ。実行中は追記を出し、中止できる |
| `/settings/triggers` | Triggers タブ。trigger の一覧。マージの条件に入っている trigger に印を付ける |
| `/settings/triggers/new` | trigger の追加 |
| `/settings/triggers/<name>` | trigger の内容と、ベースブランチでの最新の job |
| `/settings/triggers/<name>/edit` | trigger の編集と削除 |
| `/settings/labels` | Labels タブ。label の一覧、追加、名前と色の変更、削除。issue の数から、その label の issue の一覧を開く |
| `/settings/general` | General タブ。プロジェクト名、ベースブランチ、マージの設定（マージの条件に入れる trigger を含む） |
| `/issues/13`、`/proposals/13` | item。`/issues/13#2` は comment 2、`/proposals/13#unresolved` は最初の unresolved の comment |
| `/proposals/13/files` | proposal の diff。`?from=` と `?to=` で commit の範囲を選ぶ |
| `/proposals/13/conflicts` | コンフリクトの解決 |
| `/proposals/13/commits` | proposal の commit 履歴 |
| `/commits/<branch>` | ブランチの commit 履歴。ベースブランチにないものを先に分けて出す。ブランチ名のリンク先 |
| `/commit/<hash>` | commit のメッセージと、展開した diff |
| `/tree/<branch>/<path>`、`/blob/<branch>/<path>` | ファイル。ブランチの代わりに commit でもよい。`/blob/…#L12` は 12 行目。Markdown のファイルは整形して出し、ソースに切り替えられる。画像（PNG、JPEG、GIF、WebP、SVG）は画像として出し、SVG はソースに切り替えられる。行へのリンクで開いたときはソースを出す。フォルダに README があれば、ファイル一覧の下に出す |

issue と proposal は番号を共有する。`/3`、`/3/files` と、もう一方の種類のパス（proposal 3 の `/issues/3`）は、その item の種類のパスに転送する。`/reviews/2` は対応する proposal に転送する。残りのパスとクエリは保つ。ない番号は転送せず、ページが見つからないと出す。

- 上部のバーの project menu は Overview、Issues、Proposals、Branches、Docs、Activity、Settings。issue のページは Issues、proposal のページは Proposals、commit とファイルのページは Branches に属する。Settings のタブは Policy、Templates、Memory、Commands、Triggers、Labels、General。
- Edit と Delete は、「編集と削除」で許される人にだけ出す。本文と comment は Markdown のまま、表示している場所で編集する。
- `/proposals/new` は、最後に commit した、proposal のないブランチを選んで開く。マージ先と issue はブランチから決まり、変えられる。タイトルを空にすると、`lh pr create` と同じ規則で決める。本文は proposal の雛形で始まる。
- comment は Prev / Next で移動する。resolve すると次の unresolved の comment に移る。resolve 済みのスレッドは折りたたむ。
- proposal のページは Conversation、Commits、Files のタブを持つ。コンフリクトがあれば Conflicts も出す。Conversation の時系列にも commit を並べ、どちらの commit からも `/commit/<hash>` を開ける。
- `/` の Next は、上から順に最初に当てはまるものを出す。押すとその作業の画面を開く。

| 条件 | Next |
|---|---|
| open で、変更を依頼した | Waiting for changes（リンクなし） |
| open で、コンフリクトがある | Resolve conflicts |
| unresolved の comment がある | Resolve 2 comments |
| draft | Finish the draft |
| approve 済み | Merge |
| それ以外 | Review |

- `/issues` は、一覧と依存関係のツリーを切り替えられる（`?view=tree`）。ツリーでは、issue の下に、その依存先を全件並べる。複数の issue から依存されていれば、それぞれの下に出す。2 回目からは `shown above` と付け、その下は省く。一番上の段には、どの issue からも依存されていない issue を出す。絞り込みで依存元が隠れている issue も、一番上の段に出す。
- proposal は、見出しに approve できない理由を出し、条件が揃うまで Approve ボタンを押せなくする。Merge ボタンも同じように、マージの条件が揃うまで押せなくする。ブランチが見つからないときは、Approve と Request changes も押せなくする。worktree の変更は `/api/revision` に出ないので、未 commit の変更で止まっているときは、ウィンドウに戻ったときに読み直す。
- issue と proposal の右側（label、リンクなど）は、本文をスクロールしても画面に残る。画面より長ければ、右側だけでスクロールできる。幅が 900px 以下なら本文の下に全体を出す。
- Files と commit のページは、`folded` のファイルを見出し、行数、理由（Generated file not shown、Large diff not shown など）で出す。`huge` 以外には Load diff ボタンを出し、押すと `?path=` でそのファイルを読む。
- diff のファイルの行は、ファイルが画面に近づいてから作る。それまでは行数から見積もった高さの空きを置く。ファイル一覧からのジャンプでも、画面に入ったファイルの行を作る。行 comment のあるファイルは最初から作る。
- Files では、先頭 commit までの diff を見ているときだけ、行番号を押してその行に comment できる。
- Files での comment の位置は、今の行の下。行が diff になければファイルの先頭。diff にないファイルの comment と item 全体への comment は出さず、unresolved の件数を Conversation へのリンクで出す。
- 行 comment のファイル名は、comment を付けた commit のファイルのその行にリンクする。
- ブランチのページは Commits と Files のタブを持ち、Commits を先に開く。

### ビルド

`zig build` が `web/` のビルドを実行し、`dist` を `lh` に埋め込む。`dist` は commit しない。

- `web/` のファイルが変わったときだけ Bun を実行する。
- Bun がなければ、入れ方を表示してビルドを止める。
- Zig と Bun は `mise.toml` で揃える。
- `lh` の実行に Bun は要らない。

## テスト

| 対象 | 方法 |
|---|---|
| DB、Markdown、diff、行の位置合わせ | Zig のユニットテスト |
| CLI と git の操作、API | `scripts/e2e.sh` |
| 時系列、次の unresolved comment、ソート、コンフリクトの選択から内容を作る処理 | `bun test` |
| 一覧を開く、comment、resolve、approve | Lightpanda |

Lightpanda は描画しないので、スクロール位置と見た目は自動テストの対象にしない。

## データの移行

`lh update` が、`.localhub/` のファイルから `lh.db` を作る。

1. `lh.db.new` に全件を書き、件数と `PRAGMA integrity_check` を確かめてから `lh.db` に名前を変える。失敗したら `lh.db.new` を消し、元のファイルのまま終了する。
2. 元の `reviews/` と `issues/` を `.localhub/backup/` に移す。

`issues/` か `reviews/` が残っている間は、ほかのコマンドは `lh update` を求めて終了する。`lh.db` に同じデータがあれば、ファイルを移すところから再開する。違うデータがあれば、何も変えずに終了する。

| 移行元 | 移行先 |
|---|---|
| issue | 同じ番号の issue |
| 同じブランチの review | 1 つの proposal。`next_issue_id` から順に番号を付ける。merged の review で区切り、その後の review は次の proposal にする |
| ブランチの記録がない review | 1 件ずつ、closed の proposal |
| 指摘と reply | その review の commit への comment と reply。分類は視点の名前 |
| verdict | `approved` / `changes_requested` の event |
| `diff.patch` | attachment `review-<番号>.patch` |
| `review#2` という表記 | 本文は変えず、`legacy_reviews` で対応する proposal にリンクする |

書いた人の記録がないものは、視点が `human` の指摘と issue を `human`（`user_name`）、ほかの指摘と proposal を `agent`（`claude-code`）にする。reply と issue の comment は `human` にする。

proposal の state は最後の review で決める。マージ済みなら merged の mark を付けて closed、cancel 済みか、ブランチがないか、ブランチに base にない commit がなければ closed、それ以外は open。タイトルは issue のタイトル、なければブランチ名。

commit の記録がない指摘は、ファイル名と行を本文の先頭に書き、item 全体への comment にする。
