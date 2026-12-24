# lh serve and its API. Sourced by e2e.sh.
# shellcheck shell=bash disable=SC2154

new_repo serve
unset CLAUDECODE LH_AGENT
ok "$lh" init
printf 'one\ntwo\nthree\nfour\nfive\n' >list.txt
printf 'const x = 1; // <b>\n' >code.ts
printf '# Notes\n\nSome **bold** text.\n' >notes.md
git add -A && git commit -qm "Add files"

ng "$lh" status --web --no-open
has "lh serve is not running"
ng "$lh" status --no-open
start_serve() {
    "$lh" serve --no-open "$@" >"$work/serve.log" 2>&1 &
    serve_pid=$!
    for _ in $(seq 50); do
        "$lh" status --web --no-open >/dev/null 2>&1 && break
        sleep 0.1
    done
    kill -0 "$serve_pid" 2>/dev/null || fail "lh serve did not start: $(cat "$work/serve.log")"
    read -r port token _ <"$XDG_STATE_HOME/localhub/serve"
    cookie="lh_$port=$token"
    host="127.0.0.1:$port"
    origin="http://$host"
    # Its first look, which notes the heads of the branches, makes the revision.
    for _ in $(seq 50); do
        send GET /api/revision ""
        grep -qF '"revision":"0"' "$out" || return 0
        sleep 0.05
    done
    fail "lh serve did not look at the projects"
}
# send <method> <path> [<body>]: the answer of the running server goes to $out.
send() {
    local LC_ALL=C
    exec 3<>"/dev/tcp/127.0.0.1/$port" || fail "cannot connect to lh serve"
    printf '%s %s HTTP/1.1\r\nHost: %s\r\nCookie: %s\r\nOrigin: %s\r\nContent-Length: %d\r\n%sConnection: close\r\n\r\n%s' \
        "$1" "$2" "$host" "$cookie" "$origin" "${#3}" "${more_headers:-}" "${3:-}" >&3
    cat <&3 >"$out"
    exec 3<&-
}
# Send a request; the answer must have the status.
http() {
    local status=$1
    shift
    send "$1" "$2" "${3:-}"
    head -n 1 "$out" | grep -qF "HTTP/1.1 $status" || fail "expected $status: $*"
    passed=$((passed + 1))
    show "answers $status" "$@"
}

api=/api/projects/serve
start_serve
ok "$lh" status --web --no-open
has "http://127.0.0.1:"
grep -qF "/auth/$token?next=/projects/serve/" "$work/serve.log" || fail "lh serve did not show the project's page"
# The running one opens the page of the project, or the dashboard outside one.
ok "$lh" serve --no-open
has "lh serve is already running: http://127.0.0.1:$port/auth/$token?next=/projects/serve/"
(cd "$work" && "$lh" serve --no-open) >"$out" 2>&1 || fail "a second lh serve failed"
has "lh serve is already running: http://127.0.0.1:$port/auth/$token"$'\n'
(cd "$work" && "$lh" --root serve serve --no-open) >"$out" 2>&1 || fail "lh --root serve failed"
has "next=/projects/serve/"

# ── access ────────────────────────────────────────────────────────────
http 200 GET /
has "referrer-policy: same-origin"
has "content-security-policy: default-src 'none'"
has '<div id="app">'
http 200 GET /projects/serve/issues
has '<div id="app">'
http 200 GET /settings
# A page of an older lh, outside the projects, goes to the dashboard.
http 303 GET /issues
has "location: /"
http 303 GET /issues/1
has "location: /"$'\r'
http 200 GET /app.js
has "content-type: text/javascript"
http 200 GET /app.css
# The Mermaid frame may load the CDN; the page may not.
http 200 GET /mermaid.html
has "script-src 'self' https://cdn.jsdelivr.net"
http 200 GET /mermaid.js
has "mermaid@"
http 200 GET /
lacks "cdn.jsdelivr.net"
good_cookie=$cookie
cookie=""
http 401 GET /
http 401 GET $api/issues
has '"code":"unauthorized"'
http 303 GET "/auth/$token?next=/issues"
has "location: /issues"
has "set-cookie: lh_$port=$token; Path=/; HttpOnly; SameSite=Strict"
http 404 GET "/auth/wrong?next=/issues"
http 404 GET "/auth/$token?next=//evil.example"
cookie="lh_$port=wrong"
http 401 GET /
cookie=$good_cookie
# A page whose host name points at 127.0.0.1 is refused, and so is another site.
host="evil.example:$port"
http 403 GET /
host="127.0.0.1:$port"
origin="http://evil.example"
http 403 POST $api/issues/1/ask "{}"
has '"code":"forbidden_origin"'
origin="http://$host"

# ── issues ────────────────────────────────────────────────────────────
ok "$lh" issue create "First" --body "See \`code\` and #2"
ok "$lh" issue create "Second" --depends 1
http 200 GET $api/repository
has '"name":"serve","userName":"e2e","settings":{"baseBranch":"main"'
http 200 GET "$api/issues?sort=title&dir=asc&perPage=1"
has '"title":"First"'
lacks '"title":"Second"'
has '"total":2,"counts":{"open":2,"closed":0,"all":2}'
http 400 GET "$api/issues?page=x"
http 400 GET "$api/issues?state=blocked"
http 200 GET $api/issues/1
has '"bodyHtml":"<p>See <code>code</code> and <a href=\"/projects/serve/issues/2\">#2</a></p>"'
has '"dependents":[{"id":2,"title":"Second","state":"open","mark":null}]'
http 404 GET $api/issues/99
has '{"error":{"code":"not_found","message":"there is no #99"}}'
http 404 GET $api/nothing

http 200 PATCH $api/issues/1 '{"title":"Renamed","body":"New","revision":0}'
has '"title":"Renamed"'
ok "$lh" issue show 1 --json
has '"title":"Renamed"'
ok "$lh" issue list --json
has '"total":2,"counts":{"open":2,"closed":0,"all":2}'
ok "$lh" pr list --state all --json
has '"items":[]'
ok "$lh" issue show 1 --web --no-open
has "/auth/$token?next=/projects/serve/issues/1"
ok "$lh" issue list --web --no-open
has "next=/projects/serve/issues%3Fstate%3Dopen"
ng "$lh" issue show 99 --web --no-open
http 409 PATCH $api/issues/1 '{"title":"Again","body":"New","revision":0}'
has '"code":"edit_conflict"'
http 400 PATCH $api/issues/1 '{"title":'
http 200 GET $api/issues/1/revisions
has '"title":"First"'
http 200 PUT $api/issues/1/blocked '{"blockedReason":"waiting"}'
has '"state":"open"'
has '"blockedReason":"waiting"'
http 200 GET "$api/issues?state=open&perPage=all"
has '"blockedReason":"waiting","blockedBy":[]'
has '"blockedReason":null,"blockedBy":[1]'
http 404 PUT $api/issues/1/draft '{"isDraft":true}'
has "no such page"
http 409 PUT $api/issues/1/state '{"state":"open"}'
http 400 PUT $api/issues/1/state '{"state":"blocked"}'
http 200 PUT $api/issues/1/blocked '{"blockedReason":null}'
has '"blockedReason":null'
http 409 DELETE $api/issues/1
has '"code":"has_dependents"'
http 400 PUT $api/issues/1/dependencies/2
has "already depends on #1"
http 200 DELETE $api/issues/2/dependencies/1
has '"dependsOn":[]'
http 200 PUT $api/issues/2/dependencies/1
has '"dependsOn":[{"id":1,'
http 404 PUT $api/issues/2/dependencies/99
http 200 GET "$api/issues?perPage=all"
has '"dependsOn":[1],"waitsFor":[1]'
http 200 PUT $api/issues/2/related/1
has '"related":[{"id":1,'
http 200 GET $api/issues/1
has '"related":[{"id":2,'
http 200 DELETE $api/issues/1/related/2
has '"related":[]'
# A refused change leaves nothing behind, not even the lock.
ok "$lh" issue show 1
has "open issue"

http 200 POST $api/issues/1/comments '{"body":"**Hi** あ"}'
has '"bodyHtml":"<p><strong>Hi</strong> あ</p>"'
http 200 POST $api/issues/1/comments '{"body":"Reply","parent":1}'
has '"number":2,"parent":1'
http 400 POST $api/issues/1/comments '{"body":" "}'
http 200 PATCH $api/issues/1/comments/1 '{"body":"Edited","revision":0}'
http 200 GET "$api/issues/1/revisions?comment=1"
has '"title":null,"body":"**Hi** あ"'
http 200 PUT $api/issues/1/comments/1/resolved '{"resolved":true}'
has '"isResolved":true'
http 200 DELETE $api/issues/1/comments/2
has '"body":null,"bodyHtml":null'
http 200 PUT $api/issues/1/reactions/ok
has '"reactions":[{"kind":"ok","authors":[{"kind":"human","name":"e2e"}]}]'
http 200 DELETE $api/issues/1/reactions/ok
http 400 PUT $api/issues/1/reactions/nope
http 200 POST $api/issues/1/ask '{"note":"look"}'
has '"kind":"asked"'
http 409 POST $api/issues/1/ask '{"note":""}'
http 200 DELETE $api/issues/1/ask
# The pages edit what an agent wrote, but only the author deletes it.
ok env LH_AGENT=helper "$lh" comment add 1 "From an agent"
http 200 PATCH $api/issues/1/comments/3 '{"body":"x","revision":0}'
http 200 GET "$api/issues/1/revisions?comment=3"
has '"replacedBy":{"kind":"human","name":"e2e"}'
http 403 DELETE $api/issues/1/comments/3
has '"code":"not_author"'
http 200 POST $api/issues/1/comments '{"body":"<img src=\"/files/1/a.webp\" width=\"100\"> <img src=\"/files/1/a.webp\" onerror=\"x\">"}'
has '"bodyHtml":"<p><img src=\"/projects/serve/files/1/a.webp\" alt=\"\" width=\"100\"> &lt;img src=&quot;/files/1/a.webp&quot; onerror=&quot;x&quot;&gt;</p>"'

# changes_revision <what> <command>...: the revision changes soon after the
# command, when lh serve has seen its change of files.
changes_revision() {
    local what=$1 before now same=0
    shift
    # Earlier changes are seen once the revision stays the same longer than lh serve settles.
    send GET /api/revision ""
    before=$(tail -n 1 "$out")
    while [ "$same" -lt 3 ]; do
        sleep 0.1
        send GET /api/revision ""
        now=$(tail -n 1 "$out")
        if [ "$now" = "$before" ]; then same=$((same + 1)); else same=0 before=$now; fi
    done
    "$@" >/dev/null 2>&1 || fail "failed: $*"
    for _ in $(seq 60); do
        send GET /api/revision ""
        if [ "$(tail -n 1 "$out")" != "$before" ]; then
            passed=$((passed + 1))
            return
        fi
        sleep 0.05
    done
    fail "the revision did not change with $what"
}
# The revision changes with the data and with the branches.
changes_revision "a comment" "$lh" comment add 1 "Seen by the watcher"
changes_revision "a new branch" git branch other
changes_revision "a deleted branch" git branch -q -d other
git switch -qc deeper/other
changes_revision "a commit in a new folder of branches" git commit -q --allow-empty -m "Empty"
git switch -q -
changes_revision "a deleted branch in a folder" git update-ref -d refs/heads/deeper/other

# ── attachments ───────────────────────────────────────────────────────
http 200 POST "$api/issues/1/attachments?name=a%20b.md" '# Title'
has '"url":"/projects/serve/files/1/a%20b.md"'
http 200 GET $api/attachments/1/preview
has '"sourceHtml":"# Title","bodyHtml":"<h1>Title</h1>"'
http 200 GET /projects/serve/files/1/a%20b.md
has "content-type: text/markdown; charset=utf-8"
has "content-security-policy: sandbox"
more_headers=$'Range: bytes=2-4\r\n'
http 206 GET "/projects/serve/files/1/a%20b.md?download"
has "content-range: bytes 2-4/7"
has "content-disposition: attachment"
[ "$(tail -c 3 "$out")" = "Tit" ] || fail "wrong range"
more_headers=""
http 200 HEAD /projects/serve/files/1/a%20b.md
has "content-length: 7"
! grep -qF "# Title" "$out" || fail "HEAD sent the content"
http 200 DELETE $api/attachments/1
http 404 GET /projects/serve/files/1/a%20b.md

# ── proposals ─────────────────────────────────────────────────────────
git checkout -q -b work
printf 'one\nBRANCH\nthree\nfour\nfive\nsix\n' >list.txt
git commit -qam "Change the list"
git mv code.ts renamed.ts
mkdir __generated__ && printf 'export type A = 1;\n' >__generated__/schema.ts
git add __generated__ && git commit -qm "Rename"
ok "$lh" pr create --title "Work"
id=$("$lh" pr list | sed -n 's/.*#\([0-9]*\).*/\1/p' | head -n 1)
head=$(git rev-parse work)
http 200 PUT "$api/proposals/$id/issues/1"
has '"issues":[{"id":1,'
http 200 DELETE "$api/proposals/$id/issues/1"
has '"issues":[]'
http 200 GET "$api/proposals/$id"
has "\"headCommit\":\"$head\""
has '"mergeability":{"status":"mergeable","paths":[]}'
http 200 GET "$api/proposals/$id/diff"
has '"path":"renamed.ts","oldPath":"code.ts","change":"renamed"'
has '"addedCount":2,"removedCount":1'
has '"addedCount":1,"removedCount":0,"folded":"generated","hunks":[]'
http 200 GET "$api/proposals/$id/diff?path=__generated__%2Fschema.ts"
has '"files":[{"path":"__generated__/schema.ts"'
has '"folded":null,"hunks":[{'
http 404 GET "$api/proposals/$id/diff?path=nothing"
# An id is found only under its own kind, and so are the routes of one kind.
for request in "GET issues/$id" "GET issues/$id/revisions" "PUT issues/$id/state" "PUT issues/$id/type" "DELETE issues/$id"; do
    http 404 "${request% *}" "$api/${request#* }" '{}'
    has "{\"error\":{\"code\":\"not_found\",\"message\":\"#$id is a proposal, not an issue\"}}"
done
for request in "GET proposals/1" "GET proposals/1/diff" "PUT proposals/1/draft" "POST proposals/1/comments" "POST proposals/1/merge" "POST proposals/1/check"; do
    http 404 "${request% *}" "$api/${request#* }" '{}'
    has '{"error":{"code":"not_found","message":"#1 is an issue, not a proposal"}}'
done
for request in "PUT proposals/$id/type" "PUT proposals/$id/dependencies/1" "PUT issues/1/base" "POST issues/1/verdicts" "GET items" "GET items/1" "PUT items/1/state"; do
    http 404 "${request% *}" "$api/${request#* }" '{}'
    has "no such page"
done
http 200 GET "$api/proposals?perPage=all"
has "\"items\":[{\"id\":$id,\"kind\":\"proposal\""
has '"total":1,'
http 200 POST "$api/proposals/$id/comments" "{\"body\":\"Why?\",\"commit\":\"$head\",\"position\":{\"path\":\"list.txt\",\"line\":4}}"
has '"currentLine":4,"isOutdated":false,"excerpt":[{"number":2,"html":"BRANCH"}'
http 400 POST "$api/proposals/$id/comments" "{\"body\":\"Why?\",\"commit\":\"$head\",\"position\":{\"path\":\"list.txt\",\"line\":40}}"
http 409 POST "$api/proposals/$id/comments" '{"body":"Why?","commit":"0000000","position":{"path":"list.txt","line":4}}'
has '"code":"stale_commit"'

http 200 GET $api/commits/"$head"
has '"subject":"Rename"'
http 200 GET "$api/commits?ref=work"
has '"ownCommits":[{'
has '"baseBranch":"main"'
http 200 GET $api/tree?at=main
has '{"name":"code.ts","kind":"file"}'
http 200 GET $api/blob?at=main/code.ts
has '<span class=\"hl-comment\">// &lt;b&gt;</span>'
has '"html":null'
http 200 GET $api/blob?at=main/notes.md
has '"html":"<h1>Notes</h1>'
has '<strong>bold</strong>'
has '"mediaType":"text/markdown"'
http 404 GET $api/blob?at=main/nope.ts
http 200 GET $api/raw?at=main/notes.md
has "content-type: text/markdown; charset=utf-8"
has "content-security-policy: sandbox"
has "x-content-type-options: nosniff"
has "Some **bold** text."
http 404 GET $api/raw?at=main/nope.ts
http 404 GET $api/tree?at=--all

# The base branch adds a line before the conflict: the line is the branch's.
git checkout -q main
printf 'zero\none\nMAIN\nthree\nfour\nfive\n' >list.txt
git commit -qam "Change the list on main"
base=$(git rev-parse main)
http 200 GET "$api/proposals/$id"
has '"mergeability":{"status":"conflicting","paths":["list.txt"]}'
http 200 GET "$api/proposals/$id/conflicts"
has "\"headCommit\":\"$head\",\"baseCommit\":\"$base\""
has '"path":"list.txt","kind":"text"'
has '"branch":"BRANCH\n"'
has '"subject":"Change the list on main"'
http 200 POST "$api/proposals/$id/verdicts" "{\"verdict\":\"approved\",\"commit\":\"$head\"}"
has '"verdict":"approved"'
http 200 POST "$api/proposals/$id/verdicts" "{\"verdict\":null,\"commit\":\"$head\"}"
has '"verdict":null'
http 409 POST "$api/proposals/$id/verdicts" "{\"verdict\":null,\"commit\":\"$head\"}"
has '"code":"invalid_state"'
http 200 POST "$api/proposals/$id/verdicts" "{\"verdict\":\"approved\",\"commit\":\"$head\"}"
merge="{\"commit\":\"$head\",\"squash\":false,\"keepOpen\":false,\"deleteBranch\":true}"
http 409 POST "$api/proposals/$id/merge" "$merge"
has '"code":"merge_conflict"'
sides="\"headCommit\":\"$head\",\"baseCommit\":\"$base\""
http 409 POST "$api/proposals/$id/conflicts/preview" "{$sides,\"files\":[]}"
has "list.txt is not resolved"
resolution="{$sides,\"files\":[{\"path\":\"list.txt\",\"content\":\"zero\\none\\nBOTH\\nthree\\nfour\\nfive\\nsix\\n\"}]}"
http 200 POST "$api/proposals/$id/conflicts/preview" "$resolution"
has '"html":"BOTH"'
[ "$(git rev-parse work)" = "$head" ] || fail "a preview changed the branch"
http 200 POST "$api/proposals/$id/conflicts/resolution" "$resolution"
has '"status":"mergeable"'
has '"verdict":null'
[ "$(git show work:list.txt | sed -n 3p)" = "BOTH" ] || fail "the resolution is not in the branch"
[ "$(git rev-parse work^2)" = "$base" ] || fail "the resolution is not a merge"
http 409 POST "$api/proposals/$id/conflicts/resolution" "$resolution"
has '"code":"stale_commit"'

head=$(git rev-parse work)
http 200 GET "$api/proposals/$id"
has '"isReplaced":false,"isMerge":false'
has '"isReplaced":false,"isMerge":true'
has '"mergeBlockers":[{"code":"not_approved",'
merge="{\"commit\":\"$head\",\"squash\":false,\"keepOpen\":false,\"deleteBranch\":true}"
http 409 POST "$api/proposals/$id/merge" "$merge"
has '"code":"not_approved"'
http 200 POST "$api/proposals/$id/verdicts" "{\"verdict\":\"approved\",\"commit\":\"$head\"}"
has '"mergeBlockers":[]'
echo dirty >>list.txt
http 200 GET "$api/proposals/$id"
has '"mergeBlockers":[{"code":"uncommitted_changes","message":"main has uncommitted changes in '
http 409 POST "$api/proposals/$id/merge" "$merge"
has '"code":"uncommitted_changes"'
printf 'zero\none\nMAIN\nthree\nfour\nfive\n' >list.txt
# The page publishes as lh pr publish does; gh's error comes back, and nothing is recorded.
cp "$work/gh-fail/gh" "$work/bin/gh"
http 502 POST "$api/proposals/$id/publish" "{\"commit\":\"$head\"}"
has '"code":"publish_failed","message":"the branch is not pushed"'
http 200 GET "$api/proposals/$id/remote-branches"
has '{"remote":null,"branches":[]}'
# The base on GitHub is a branch of the remote, without HEAD.
git init -q --bare "$work/serve-origin.git"
git remote add origin "$work/serve-origin.git"
git push -q origin main main:release
git remote set-head origin main
http 200 GET "$api/proposals/$id/remote-branches"
has '{"remote":"origin","branches":["main","release"]}'
http 400 POST "$api/proposals/$id/publish" "{\"commit\":\"$head\",\"base\":\"nowhere\"}"
has '"message":"nowhere is not a branch of the remote origin"'
http 502 POST "$api/proposals/$id/publish" "{\"commit\":\"$head\",\"base\":\"release\",\"isDraft\":true}"
has '"code":"publish_failed"'
git remote remove origin
mv "$work/bin/gh" "$work/gh-fail/gh.used"
http 200 GET "$api/proposals/$id"
has '"publishedUrl":null'
http 200 POST "$api/proposals/$id/merge" "$merge"
has '"state":"closed"'
has '"isMerged":true'
has '"keptBranchReason":null'
git rev-parse -q --verify refs/heads/work >/dev/null && fail "the merged branch is still there"
[ "$(sed -n 3p list.txt)" = "BOTH" ] || fail "the merge did not update the files"
http 200 GET "$api/proposals/$id/diff"
has '"path":"renamed.ts"'
clean

# ── updating ──────────────────────────────────────────────────────────
# An update merges the base branch into the branch, with or without its worktree.
# It refuses uncommitted changes and changes nothing when they conflict.
upd="$work/serve-update"
git worktree add -q -b update "$upd"
printf 'update\n' >"$upd/update.txt"
git -C "$upd" add update.txt && git -C "$upd" commit -qm "Add update.txt"
ok "$lh" pr create --title Update --branch update
uid=$("$lh" pr list | sed -n 's/^#\([0-9]*\).*Update.*/\1/p')
update_branch() { http "$1" POST "$api/proposals/$uid/update" "{\"commit\":\"$(git rev-parse update)\"}"; }
update_branch 200
has '"outcome":"up_to_date","commit":null,"paths":[]'
http 409 POST "$api/proposals/$uid/update" '{"commit":"0000000"}'
has '"code":"stale_commit"'
printf 'main\n' >main.txt && git add main.txt && git commit -qm "Add main.txt"
http 200 GET "$api/proposals/$uid"
has '"isBehindBase":true'
echo dirty >>"$upd/update.txt"
before=$(git rev-parse update)
update_branch 409
has '"code":"uncommitted_changes"'
[ "$(git rev-parse update)" = "$before" ] || fail "a refused update changed the branch"
printf 'update\n' >"$upd/update.txt"
update_branch 200
has '"outcome":"merged","commit":"'"$(git rev-parse update)"'"'
[ "$(git rev-parse update^2)" = "$(git rev-parse main)" ] || fail "the update is not a merge of main"
[ -f "$upd/main.txt" ] || fail "the update did not change the files of the worktree"
[ -z "$(git -C "$upd" status --porcelain)" ] || fail "the update left changes in the worktree"
http 200 GET "$api/proposals/$uid"
has '"isBehindBase":false'
update_branch 200
has '"outcome":"up_to_date"'
git worktree remove "$upd"
printf 'more\n' >more.txt && git add more.txt && git commit -qm "Add more.txt"
update_branch 200
has '"outcome":"merged"'
[ "$(git rev-parse update^2)" = "$(git rev-parse main)" ] || fail "the update without a worktree is not a merge of main"
git worktree add -q "$upd" update
printf 'MAIN\n' >>list.txt && git commit -qam "Change the list again on main"
printf 'UPDATE\n' >>"$upd/list.txt" && git -C "$upd" commit -qam "Change the list on update"
before=$(git rev-parse update)
update_branch 200
has '"outcome":"conflicts","commit":null,"paths":["list.txt"]'
[ "$(git rev-parse update)" = "$before" ] || fail "an update with conflicts changed the branch"
git -C "$upd" rev-parse -q --verify MERGE_HEAD >/dev/null && fail "an update with conflicts left a merge"
[ -z "$(git -C "$upd" status --porcelain)" ] || fail "an update with conflicts changed the files"
ok "$lh" pr close "$uid"
git worktree remove "$upd"
clean

# ── creating ──────────────────────────────────────────────────────────
http 200 POST $api/issues '{"title":"Add a form","body":"**Text**","dependsOn":[2],"related":[1]}'
has '"state":"open"'
has '"dependsOn":[{"id":2,'
has '"related":[{"id":1,'
has '"issueType":null'
http 400 POST $api/issues '{"title":" "}'
http 404 POST $api/issues '{"title":"Lost","related":[99]}'
http 400 POST $api/issues '{"title":"Odd","issueType":"task"}'
has "there is no issue type task"
ok "$lh" issue list
has "Add a form"
lacks "Lost"
lacks "Odd"
issue=$("$lh" issue list | sed -n 's/.*#\([0-9]*\).*Add a form.*/\1/p')
http 200 PUT "$api/issues/$issue/type" '{"issueType":"feature"}'
has '"issueType":"feature"'
http 200 GET "$api/issues?type=feature&perPage=all"
has '"title":"Add a form"'
http 200 GET "$api/issues?type=none&perPage=all"
lacks '"title":"Add a form"'
http 200 PUT "$api/issues/$issue/type" '{"issueType":null}'
has '"issueType":null'
http 200 PUT "$api/issues/$issue/labels" '{"labels":["web","設計"]}'
has '"labels":[{"name":"web","color":"red"},{"name":"設計","color":"teal"}]'
http 200 GET "$api/issues?label=WEB&label=%E8%A8%AD%E8%A8%88&perPage=all"
has '"title":"Add a form"'
http 200 GET "$api/issues?label=web&label=other&perPage=all"
lacks '"title":"Add a form"'
http 200 PATCH "$api/labels?name=%E8%A8%AD%E8%A8%88" '{"name":"design","color":"teal"}'
has '"name":"design","color":"teal","issueCount":1'
has '"maxCount":100'
http 400 PATCH "$api/labels?name=design" '{"name":"WEB"}'
has "there is a label web already"
http 200 DELETE "$api/labels?name=design"
lacks '"design"'
http 200 PUT "$api/issues/$issue/labels" '{"labels":[]}'
has '"labels":[]'
http 200 GET $api/labels
has '"name":"web","color":"red","issueCount":0'
http 200 DELETE "$api/labels?name=web"
http 200 POST $api/labels '{"name":" docs ","color":"sky"}'
has '"name":"docs","color":"sky","issueCount":0'
http 400 POST $api/labels '{"name":"DOCS"}'
has "there is a label docs already"
http 200 DELETE "$api/labels?name=docs"
http 200 DELETE "$api/issues/$issue/dependencies/2"
ok "$lh" issue start "$issue"
branch=$(git branch --show-current)
http 200 GET $api/branches
has "\"name\":\"$branch\",\"baseBranch\":\"main\",\"issue\":{\"id\":$issue,\"title\":\"Add a form\",\"state\":\"open\",\"mark\":null},\"proposal\":null"
http 400 POST $api/proposals "{\"branch\":\"$branch\"}"
has "has no commits that main does not have"
http 400 POST $api/proposals '{"title":"No branch"}'
has "must be a draft"
http 200 POST $api/proposals '{"title":"No branch","isDraft":true}'
has '"state":"open"'
has '"isDraft":true'
draft=$(sed -n 's/^{"id":\([0-9]*\).*/\1/p' "$out")
http 409 PUT "$api/proposals/$draft/draft" '{"isDraft":false}'
has "has no branch"
http 200 PUT "$api/proposals/$draft/state" '{"state":"closed"}'
http 200 PUT "$api/proposals/$draft/state" '{"state":"open"}'
has '"isDraft":true'
git commit -q --allow-empty -m "Make the form"
http 200 POST $api/proposals "{\"branch\":\"$branch\"}"
has '"title":"Add a form"'
has "\"issues\":[{\"id\":$issue,"
http 409 POST $api/proposals "{\"branch\":\"$branch\"}"
has '"code":"branch_has_proposal"'
http 409 PUT "$api/proposals/$draft/branch" "{\"branch\":\"$branch\"}"
has '"code":"branch_has_proposal"'
git branch idea "$branch"
http 200 PUT "$api/proposals/$draft/branch" '{"branch":"idea"}'
has "\"headCommit\":\"$(git rev-parse idea)\""
http 200 PUT "$api/proposals/$draft/state" '{"state":"closed"}'
git branch -qD idea
http 409 PUT "$api/proposals/$draft/state" '{"state":"open"}'
has "the branch idea is gone"
git branch idea "$branch"
http 200 PUT "$api/proposals/$draft/state" '{"state":"open"}'
# The page gives a renamed branch with the checks of `lh pr edit --branch`.
http 400 PUT "$api/proposals/$draft/branch" '{"branch":"main"}'
has "#$draft merges into main"
http 409 PUT "$api/proposals/$draft/branch" '{"branch":"idea"}'
has "nothing to change"
git branch -m idea idea-renamed
http 200 PUT "$api/proposals/$draft/branch" '{"branch":"idea-renamed"}'
has '"branch":"idea-renamed"'
ok "$lh" pr show "$draft"
has "Branch: idea-renamed into main"
git checkout -q main

# ── project ───────────────────────────────────────────────────────────
http 200 PATCH $api/settings "{\"name\":\"New name\",\"baseBranch\":\"$branch\",\"requireResolved\":true}"
has "\"name\":\"New name\",\"userName\":\"e2e\",\"settings\":{\"baseBranch\":\"$branch\",\"isBaseBranchSet\":true,\"requireResolved\":true,\"deleteBranchOnMerge\":true,\"requiredTriggers\":[]}"
ok "$lh" config get require_resolved
has "true"
http 400 PATCH $api/settings '{"name":"Other","baseBranch":"nope"}'
has "branch nope does not exist"
http 400 PATCH $api/settings '{"name":"a\nversion = 9"}'
http 200 PATCH $api/settings '{"baseBranch":"","requireResolved":false}'
has '"name":"New name"'
has '"isBaseBranchSet":false'

ok "$lh" policy
has "No policy"
http 200 GET $api/policy
has '"body":""'
revision=$(sed -n 's/.*"revision":"\([0-9a-f]*\)".*/\1/p' "$out")
http 200 PUT $api/policy "{\"body\":\"- Write **tests**\",\"revision\":\"$revision\"}"
has '<strong>tests</strong>'
http 409 PUT $api/policy "{\"body\":\"- Other\",\"revision\":\"$revision\"}"
has '"code":"edit_conflict"'
ok "$lh" policy
has "- Write **tests**"
printf '# Rules\n' >"$work/rules.md"
changes_revision "the policy" "$lh" policy set --file "$work/rules.md"
http 200 GET $api/policy
has '"body":"# Rules\n"'
ng "$lh" policy set --file
ng "$lh" policy nope

http 200 GET $api/templates/proposal
revision=$(sed -n 's/.*"revision":"\([0-9a-f]*\)".*/\1/p' "$out")
http 200 PUT $api/templates/proposal "{\"body\":\"## Changes\",\"revision\":\"$revision\"}"
has '"body":"## Changes\n"'
http 409 PUT $api/templates/proposal "{\"body\":\"## Other\",\"revision\":\"$revision\"}"
has '"code":"edit_conflict"'
http 404 GET $api/templates/issue
ok "$lh" template proposal
has "## Changes"

# Desk files.
http 200 GET "$api/desk"
has '"entries":[]'
http 200 PUT "$api/desk/file?path=notes/plan.md" '{"body":"# Plan\nship"}'
has '"bodyHtml":"<h1>Plan</h1>'
revision=$(sed -n 's/.*"revision":"\([0-9a-f]*\)".*/\1/p' "$out")
http 409 PUT "$api/desk/file?path=notes/plan.md" '{"body":"other"}'
has '"code":"invalid_state"'
http 200 PUT "$api/desk/file?path=notes/plan.md" "{\"body\":\"# Plan\\nship it\",\"revision\":\"$revision\"}"
http 409 PUT "$api/desk/file?path=notes/plan.md" "{\"body\":\"# Old\",\"revision\":\"$revision\"}"
has '"code":"edit_conflict"'
ok "$lh" desk show notes/plan.md
has "ship it"
http 200 GET "$api/desk?path=notes"
has '"name":"plan.md","kind":"file","size":14'
http 200 GET "$api/desk/search?q=SHIP"
has '{"path":"notes/plan.md","line":2,"text":"ship it"}'
http 200 POST "$api/desk/folder?path=research"
http 200 POST "$api/desk/move" '{"from":"notes/plan.md","to":"research/plan.md"}'
has '{"path":"research/plan.md"}'
http 200 GET "$api/desk/raw?path=research/plan.md"
has "content-type: text/markdown; charset=utf-8"
has "content-security-policy: sandbox"
http 400 GET "$api/desk/file?path=../config"
has "invalid path"
http 404 GET "$api/desk/file?path=notes/plan.md"
# A reference goes to the page of the item's kind; an unknown number stays as it is.
http 200 PUT "$api/desk/file?path=research/refs.md" "{\"body\":\"#1 #$id.2 #99\"}"
has "<a href=\\\"/projects/serve/issues/1\\\">#1</a> <a href=\\\"/projects/serve/proposals/$id#2\\\">#$id.2</a> <a href=\\\"/projects/serve/99\\\">#99</a>"
http 409 DELETE "$api/desk?path=research"
http 200 DELETE "$api/desk?path=research&recursive=1"
absent .localhub/desk/research
printf '{"cwd":"%s"}' "$PWD" | "$lh" hook session-start >"$out" || fail "session-start failed"
has "# Rules"

http 200 GET $api/patterns
has '{"patterns":[]}'
ok "$lh" memory add "Old one" --context zig
ok "$lh" memory add "New one"
http 200 GET $api/patterns
has '{"patterns":[{"id":"p002","context":"general","pattern":"New one","addedOn":"'
http 200 POST $api/patterns '{"pattern":"Third","context":"web"}'
has '{"patterns":[{"id":"p003","context":"web","pattern":"Third","addedOn":"'
http 400 POST $api/patterns '{"pattern":"  "}'
has '"code":"invalid_request"'
http 200 PATCH $api/patterns/p001 '{"pattern":"Old one, edited"}'
has '"id":"p001","context":"zig","pattern":"Old one, edited"'
http 404 PATCH $api/patterns/p009 '{"context":"x"}'
has '"message":"pattern p009 not found"'
http 200 DELETE $api/patterns/p003
lacks '"p003"'
http 404 DELETE $api/patterns/p003

# ── all projects ──────────────────────────────────────────────────────
global="$XDG_CONFIG_HOME/localhub/config.json"
# Item pages are by kind, and "/1" goes to the page of the item's kind. The page of
# the other kind stays, and shows the error of the API.
http 200 GET /projects/serve/issues/1
has '<div id="app">'
http 200 GET "/projects/serve/proposals/$id/files"
has '<div id="app">'
http 303 GET /projects/serve/1
has "location: /projects/serve/issues/1"$'\r'
http 303 GET "/projects/serve/$id/files?from=a"
has "location: /projects/serve/proposals/$id/files?from=a"$'\r'
http 200 GET /projects/serve/proposals/1
has '<div id="app">'
http 200 GET "/projects/serve/issues/$id"
has '<div id="app">'
http 200 GET /projects/serve/issues/99
has '<div id="app">'
ok "$lh" pr show "$id" --web --no-open
has "next=/projects/serve/proposals/$id"
http 200 GET /api/projects
has '{"name":"serve","urlName":"serve","path":"'
has '"repositoryName":"New name","isVisible":true,"openIssues":3,"openProposals":2,"lastActivityAt":"'
has '{"name":"my.app","urlName":"my-app"'
http 200 PATCH /api/projects/serve/registration '{"isVisible":false}'
has '{"name":"serve","urlName":"serve","isVisible":false}'
contains "$global" '"name":"serve","path":"'"$(pwd -P)"'","visible":false}'
http 409 PATCH /api/projects/serve/registration '{"name":"MY.APP"}'
has '"code":"name_taken"'
http 400 PATCH /api/projects/serve/registration '{"name":"a b"}'
http 404 PATCH /api/projects/nope/registration '{"isVisible":true}'
http 200 PATCH /api/projects/serve/registration '{"isVisible":true}'
http 404 GET /api/projects/nope/issues
has "there is no project nope"
http 200 GET /api/global-settings
has '{"port":10641,"strictPort":false,"timeZone":"","maxRuns":0,"defaultMaxRuns":'
has ',"path":"'"$global"'"}'
http 400 PATCH /api/global-settings '{"maxRuns":257}'
http 200 PATCH /api/global-settings '{"maxRuns":3}'
contains "$global" '"max_runs": 3'
http 200 PATCH /api/global-settings '{"maxRuns":0}'
http 200 PATCH /api/global-settings '{"strictPort":true}'
has '"strictPort":true'
contains "$global" '"strict_port": true'
http 400 PATCH /api/global-settings '{"port":0}'
http 200 PATCH /api/global-settings '{"timeZone":"Asia/Tokyo"}'
has '"timeZone":"Asia/Tokyo"'
contains "$global" '"time_zone": "Asia/Tokyo"'
http 400 PATCH /api/global-settings '{"timeZone":"../etc/passwd"}'
http 200 PATCH /api/global-settings '{"strictPort":false,"timeZone":""}'
# A project whose folder is gone shows why; the others still work.
mv "$work/my.app" "$work/my.app.moved"
http 200 GET /api/projects
has '"problem":"its folder is not found","isMissing":true'
# Only then can the pages take it out; lh update registers it again.
http 409 DELETE /api/projects/serve/registration
has '"code":"invalid_state"'
contains "$global" '"name":"serve"'
http 404 DELETE /api/projects/nope/registration
mv "$work/rooted" "$work/rooted.moved"
http 200 DELETE /api/projects/rooted/registration
lacks '"name":"rooted"'
if grep -qF '"rooted"' "$global"; then fail "the project is still in $global"; fi
mv "$work/rooted.moved" "$work/rooted"
exists "$work/rooted/.localhub/config"
ok "$lh" --root "$work/rooted" update
contains "$global" '"name":"rooted"'
http 409 GET /api/projects/my-app/issues
has '"code":"project_unavailable"'
http 200 GET $api/issues/1
mv "$work/my.app.moved" "$work/my.app"
# The size of .localhub/, read apart from the list.
http 200 GET /api/projects/serve/size
has '{"localhubBytes":'
lacks '"localhubBytes":0,'
has ',"worktreeBytes":'
has ',"cacheBytes":'
http 404 GET /api/projects/nope/size
http 405 POST /api/projects/serve/size
# Clean: the files git ignores in the idle run worktrees, and the cache.
echo cached >.localhub/cache/c.txt
http 200 POST /api/projects/serve/clean '{"cache":true}'
has '"path":".localhub/cache","freedBytes":7'
has '"busy":[],"failed":[]'
absent .localhub/cache/c.txt
http 400 POST /api/projects/serve/clean 'nope'
# Update all and Update .localhub/: lh update where the files are older. lh
# serve starts again only when the installed lh is newer than it.
version=$("$lh" version | cut -d' ' -f2)
sed 's/^version = .*/version = 0.1.0/' .localhub/config >"$work/config" && mv "$work/config" .localhub/config
http 200 GET /api/projects
has '"name":"serve","urlName":"serve"'
has '"version":"0.1.0"'
http 200 GET /api/update
has '{"version":"'"$version"'","installedVersion":"'"$version"'","path":"'
has '"outdated":["serve"],"restarts":false}'
http 405 PUT /api/update
http 400 POST /api/update '{"project":1}'
http 404 POST /api/update '{"project":"nope"}'
has "there is no project nope"
# A project that is up to date: nothing runs, and lh serve goes on.
http 200 POST /api/update '{"project":"my-app"}'
has '{"restarts":false,"failures":[]}'
contains .localhub/config "version = 0.1.0"
http 200 POST /api/update '{"project":"serve"}'
has '{"restarts":false,"failures":[]}'
contains .localhub/config "version = $version"
http 200 GET /api/update
has '"outdated":[],"restarts":false}'
[ "$(grep -c '^Serving ' "$work/serve.log")" = 1 ] || fail "lh serve started again: $(cat "$work/serve.log")"
# A newer installed lh: lh serve runs from a copy, which a script that tells a
# newer version replaces. Update .localhub/ in one project starts lh serve
# again, with the script, which runs this lh.
sed 's/^version = .*/version = 0.1.0/' .localhub/config >"$work/config" && mv "$work/config" .localhub/config
stop_serve
mkdir -p "$work/installed" && cp "$lh" "$work/installed/lh"
built_lh=$lh
lh="$work/installed/lh"
start_serve
lh=$built_lh
# shellcheck disable=SC2016 # the script expands them
printf '#!/bin/sh\n[ "$1" = version ] && { echo "lh 99.0.0"; exit 0; }\nexec "%s" "$@"\n' "$lh" >"$work/lh.new"
chmod +x "$work/lh.new" && mv "$work/lh.new" "$work/installed/lh"
http 200 GET /api/update
has '"installedVersion":"99.0.0"'
has ',"restarts":true}'
http 200 POST /api/update '{"project":"serve"}'
has '{"restarts":true,"failures":[]}'
for _ in $(seq 50); do
    sleep 0.1
    (exec 3<>"/dev/tcp/127.0.0.1/$port") 2>/dev/null && break
done
kill -0 "$serve_pid" 2>/dev/null || fail "lh serve did not come back: $(cat "$work/serve.log")"
contains .localhub/config "version = $version"
http 200 GET /api/update
has '"installedVersion":"'"$version"'"'
has '"outdated":[],"restarts":false}'
[ "$(grep -c '^Serving ' "$work/serve.log")" = 2 ] || fail "lh serve did not start again: $(cat "$work/serve.log")"
# It finds new commits in every project.
clean
stop_serve

# ── without a token ───────────────────────────────────────────────────
start_serve --no-auth
grep -q "every user of this machine" "$work/serve.log" || fail "--no-auth did not warn"
cookie=""
http 200 GET /
ok "$lh" status --web --no-open
lacks "auth"
# A read that succeeds gets a line only with --verbose.
http 200 GET /api/projects
if grep -q " GET /api/projects 200 " "$work/serve.log"; then fail "a read got a line without --verbose"; fi
stop_serve
start_serve --no-auth --verbose
http 200 GET /api/projects
grep -q " GET /api/projects 200 " "$work/serve.log" || fail "--verbose did not print a read: $(cat "$work/serve.log")"
stop_serve
ng "$lh" serve --quiet --verbose
has "--quiet and --verbose do not go together"
ng "$lh" status --web --no-open
cd "$p1" || exit 1
