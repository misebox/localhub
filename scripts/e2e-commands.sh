# Commands, runs, triggers and branches. Sourced by e2e.sh,
# after e2e-serve.sh, whose start_serve and http it uses.
# shellcheck shell=bash disable=SC2154

# wait_for <text> <command>...: runs the command until its output has the text.
wait_for() {
    local text=$1
    shift
    for _ in $(seq 100); do
        "$@" >"$out" 2>&1
        grep -qF -- "$text" "$out" && { passed=$((passed + 1)); return 0; }
        sleep 0.05
    done
    fail "never got \"$text\" from: $*"
}
# wait_long <text> <command>...: wait_for, for what lh serve does every 2 seconds.
wait_long() {
    local text=$1
    shift
    for _ in $(seq 200); do
        "$@" >"$out" 2>&1
        grep -qF -- "$text" "$out" && { passed=$((passed + 1)); return 0; }
        sleep 0.05
    done
    fail "never got \"$text\" from: $*"
}
# Waits until no run of lh runs, so the work directory can be deleted.
settle() {
    for _ in $(seq 100); do
        "$lh" run list --all >"$out" 2>&1
        grep -qE "running|waiting" "$out" || return 0
        sleep 0.05
    done
    fail "runs did not end"
}

new_repo commands
api=/api/projects/commands
unset CLAUDECODE LH_AGENT
ok "$lh" init

# ── commands ──────────────────────────────────────────────────────────
mkdir -p sub
printf '# note\nFROM_FILE=file\nexport BOTH="from file"\n' >vars.env
ok "$lh" command add hello 'echo "hi $FROM_FILE $BOTH"; pwd' --dir sub --env-file vars.env --env BOTH=var --shortcut
has "Added hello"
ok "$lh" command add fail 'echo bad; exit 3' --description 'Fails on purpose'
ng "$lh" command add up 'true' --description "$(printf 'a\nb')"
has "a description is one line"
ng "$lh" command add up 'true' --description "$(printf 'x%.0s' $(seq 201))"
has "up to 200 characters"
ng "$lh" command add Hello 'true'
has "already"
ng "$lh" command add 'a b' 'true'
ng "$lh" command add list 'true'
ng "$lh" command add up 'true' --dir ../x
ng "$lh" command add up 'true' --env-file ../x.env
ln -s ../.. sub/out
ng "$lh" command add up 'true' --dir sub/out
has "outside"
ok "$lh" command list
has "hello  echo"
has "(shortcut)"
has "       Fails on purpose"
ok "$lh" command show fail
has "about:     Fails on purpose"
ok "$lh" command edit fail --description ''
ok "$lh" command show fail
lacks "about:"
ok "$lh" command edit fail --description 'Fails on purpose'
ok "$lh" command show HELLO
has "env file:  vars.env"
has "env:       BOTH=var"
ok "$lh" command list --json
has_json '"name":"fail","description":"Fails on purpose"'
ok "$lh" command show hello --json
has_json '"envFiles":["vars.env"],"env":[{"name":"BOTH","value":"var"}]'
# Runs on a branch need sub/ in the commit.
touch sub/.keep && git add sub/.keep vars.env && git commit -qm "Add sub"

# ── lh run ────────────────────────────────────────────────────────────
ok "$lh" run hello
has "hi file var"
has "$work/commands/sub"
ng "$lh" run fail
has "bad"
has "fail exited with 3"
# Programs see that they may print colors, unless NO_COLOR says otherwise.
ok "$lh" command add colors 'echo "force=$FORCE_COLOR clicolor=$CLICOLOR_FORCE"'
no_color=(env -u NO_COLOR -u FORCE_COLOR -u CLICOLOR_FORCE)
ok "${no_color[@]}" "$lh" run colors
has "force=1 clicolor=1"
ok "${no_color[@]}" NO_COLOR=1 "$lh" run colors
has "force= clicolor="
ok "${no_color[@]}" FORCE_COLOR=0 "$lh" run colors
has "force=0 clicolor=1"
ok "$lh" command remove colors
ok "$lh" run list
has "failed      fail  here on main"
# When the reader of the output goes away, lh stops quietly.
"$lh" run list --all 2>"$out" | head -c 1 >/dev/null
lacks "WriteFailed"
ok "$lh" run list --json
has_json '"name":"fail","line":"echo bad; exit 3","commandName":"fail","state":"failed","exitCode":3,"origin":"cli"'
ok "$lh" run show 1
has "Run 1: hello (succeeded)"
has "hi file var"
ok "$lh" run show 1 --json
has_json '{"id":1,"name":"hello",'
has '"log":"hi file var'
exists .localhub/logs/hello/1.log
ok "$lh" command edit hello --name greet --no-shortcut
exists .localhub/logs/greet/1.log
absent .localhub/logs/hello
ok "$lh" run show 1
has "Run 1: hello"
ng "$lh" run hello
has "there is no command hello"
ng "$lh" command add clean 'true'
has "list, show, cancel and clean are words of \`lh run\`"
# Every command gets the project's root and the shared cache, made if missing.
rmdir .localhub/cache
ok "$lh" command add where 'echo "root=$LH_ROOT cache=$LH_CACHE_DIR"; test -d "$LH_CACHE_DIR" && echo made'
ok "$lh" run where
has "root=$work/commands cache=$work/commands/.localhub/cache"
has "made"
ok "$lh" command remove where

# newest_run <name>: the number of the newest run of a command.
newest_run() {
    "$lh" run list "$1" >"$out" 2>&1
    awk 'NR == 1 { print $1 }' "$out"
}
# has_line <line>: the output has the line as it is.
has_line() {
    grep -qxF -- "$1" "$out" || fail "expected the line \"$1\""
    passed=$((passed + 1))
}

# ── triggers ──────────────────────────────────────────────────────────
ok "$lh" trigger list
has "No triggers"
ng "$lh" trigger add check --on proposal --command nothing
has "there is no command nothing"
ng "$lh" trigger add check --on someday --command greet
has "there is no event someday"
ng "$lh" trigger add check --on proposal
has "a trigger needs a command"
ng "$lh" trigger add check --command greet
has "a trigger needs an event"
ng "$lh" trigger add 'a b' --on proposal --command greet
has "a name has only letters"
ng "$lh" trigger add check --on pushed --command greet
has "there is no event pushed"
ng "$lh" trigger add check --on proposal --command greet --required
has "unexpected argument: --required"
ng "$lh" trigger add check --on proposal --command greet --path '!docs/**' --path '!*.md'
has "paths: a list with only ! patterns matches nothing"
ng "$lh" trigger add check --on proposal --command greet --branch ''
has "branches: a pattern is empty"
ng "$lh" trigger add check --on proposal --command greet --branch '!'
has "! needs a pattern after it"
ng "$lh" trigger add check --on proposal --command greet greet
has "greet is in the commands twice"
ok "$lh" trigger add check --on proposal --command greet fail
has "commands:  greet, fail"
has "branch:    all"
lacks "required to merge"
ng "$lh" trigger require
has "usage: lh trigger require"
ng "$lh" trigger require nothing
has "there is no trigger nothing"
ok "$lh" trigger require check
has "Required to merge: check"
ok "$lh" trigger show check
has "required to merge"
ng "$lh" trigger add CHECK --on merged --command greet
has "there is a trigger check already"
ng "$lh" command remove fail
has "the trigger check runs fail: take it out of check first"
ok "$lh" command add envs 'env | grep "^LH_" | sort'
ok "$lh" trigger add docs --on proposal --command envs --path 'docs/**' --path '!docs/**/*.tmp'
ok "$lh" trigger add elsewhere --on proposal --command envs --branch 'release/*'
ok "$lh" trigger list
has "check      on proposal: greet, fail (required)"
has "docs       on proposal: envs"
ok "$lh" trigger show DOCS
has "path:      docs/**"
has "path:      !docs/**/*.tmp"
ok "$lh" trigger list --json
has_json '"name":"check","events":["proposal"],"branches":[],"paths":[],"commands":["greet","fail"],"isRequired":true}'
ok "$lh" trigger show docs --json
has_json '{"trigger":{"id":'
has '"paths":["docs/**","!docs/**/*.tmp"]'
ok "$lh" command list
has "(trigger check)"

# A proposal runs the triggers on proposal whose branches and paths match.
git switch -qc feature/check && echo b >b.txt && git add b.txt && git commit -qm "Add b"
ok "$lh" pr create --title Checked
has "Started check;"
lacks "docs"
lacks "elsewhere"
wait_for "Trigger check on proposal (required): failed" "$lh" pr show 1
has "fail failed: \`lh run show"
ok "$lh" pr approve 1
ng "$lh" pr merge 1
has "the trigger check is required and is failed"
ok "$lh" trigger edit check --command greet
has "commands:  greet"
ng "$lh" pr merge 1
has "the trigger check is required and is failed"
ok "$lh" pr check 1
has "Started check on #1"
wait_for "Trigger check on proposal (required): succeeded" "$lh" pr show 1
ok "$lh" pr show 1 --json
has '"jobs":[{"id":'
has '"trigger":"check","event":"proposal","isRequired":true,'
has '"branch":"feature/check"'

# A change in docs/ matches docs, which sees the variables of the job.
mkdir docs && echo d >docs/d.md && git add docs && git commit -qm "Add docs"
head=$(git rev-parse HEAD)
ok "$lh" pr approve 1
ng "$lh" pr merge 1
has "the trigger check is required and is not run at the newest commit"
ok "$lh" pr show 1 --json
has '"mergeBlockers":[{"code":"check_not_passed","message":"#1: the trigger check is required and is not run at the newest commit"}]'
ok "$lh" pr check 1
has "Started check, docs on #1"
wait_for "Trigger docs on proposal: succeeded" "$lh" pr show 1
lacks "Trigger elsewhere"
ok "$lh" run show "$(newest_run envs)"
has "trigger docs of #1 at ${head:0:10}"
has_line "LH_EVENT=proposal"
has_line "LH_TRIGGER=docs"
has_line "LH_BRANCH=feature/check"
has_line "LH_BASE_BRANCH=main"
has_line "LH_COMMIT=$head"
has_line "LH_PROPOSAL=1"
wait_for "Trigger check on proposal (required): succeeded" "$lh" pr show 1
lacks "not the newest commit"
lacks "moved since"

# The job ran without what main got later, which its success says.
main=$(git rev-parse main)
git update-ref refs/heads/main "$(git commit-tree -p main -m Moved 'main^{tree}')"
ok "$lh" pr show 1
has "Trigger check on proposal (required): succeeded at ${head:0:7}, main has moved since"
blob=$(echo other | git hash-object -w --stdin)
tree=$({ git ls-tree main; printf '100644 blob %s\tb.txt\n' "$blob"; } | git mktree)
git update-ref refs/heads/main "$(git commit-tree -p main -m "Add another b" "$tree")"
ok "$lh" pr show 1
has "Trigger check on proposal (required): outdated at ${head:0:7}, conflicts with main"
ok "$lh" pr show 1 --json
has '"isBehindBase":true'
git update-ref refs/heads/main "$main"

# Another base branch runs the triggers on proposal that match it again, also
# those that ran at the newest commit.
git branch release/1 main
ok "$lh" pr edit 1 --base release/1
has "Started check, docs, elsewhere;"
wait_for "Trigger elsewhere on proposal: succeeded" "$lh" pr show 1
wait_for "Trigger check on proposal (required): succeeded" "$lh" pr show 1
wait_for "Trigger docs on proposal: succeeded" "$lh" pr show 1
ok "$lh" pr edit 1 --base main
has "Started check, docs;"
wait_for "Trigger check on proposal (required): succeeded" "$lh" pr show 1
wait_for "Trigger docs on proposal: succeeded" "$lh" pr show 1

# A required trigger that does not match does not count.
echo c >c.txt && git add c.txt && git commit -qm "Add c"
ok "$lh" trigger edit check --path 'src/**'
ok "$lh" pr check 1
has "Started docs on #1"
ok "$lh" trigger edit check --no-paths --on approved
lacks "required to merge"
ng "$lh" trigger require check
has "check is not on proposal: only a trigger on proposal can be required"
ok "$lh" trigger edit check --on proposal approved --path 'src/**'
ok "$lh" trigger require check
ok "$lh" trigger edit check --name checked
has "required to merge"
ok "$lh" trigger require --none
has "No trigger is required to merge"
ok "$lh" trigger edit checked --name check --on proposal
ok "$lh" trigger require check
has "Required to merge: check"

# approved and merged; a merge waits for nothing that does not match.
ok "$lh" command add slow 'echo start; sleep 5; echo never'
ok "$lh" trigger add after --on merged --command slow --branch main
ok "$lh" trigger add nod --on approved --on closed --command envs
has "on:        approved, closed"
ok "$lh" trigger add after-elsewhere --on merged --command envs --branch 'release/**'
ok "$lh" pr approve 1
has "Started nod; \`lh pr show 1\` shows how they end"
wait_for "Trigger nod on approved: succeeded" "$lh" pr show 1
ok "$lh" run show "$(newest_run envs)"
has_line "LH_EVENT=approved"
ok "$lh" pr merge 1
has "Started after;"
wait_for "running" "$lh" run list
run=$(awk '/running/ { print $1; exit }' "$out")
has "trigger after of #1"
# Clean leaves what a job uses.
ok "$lh" run clean --cache
has "Skipped .localhub/worktrees/run-"
has "Skipped .localhub/cache: a job uses it"
ng "$lh" command remove slow
has "take it out of after first"
ok "$lh" trigger edit after --command greet
ng "$lh" command remove slow
has "slow is running"
ok "$lh" run cancel "$run"
wait_for "Trigger after on merged: cancelled" "$lh" pr show 1
lacks "after-elsewhere"
ok "$lh" command remove slow
absent .localhub/logs/slow
settle

# closed, on a proposal closed without a merge.
ok "$lh" trigger add bye --on closed --command envs
git switch -qc feature/dropped && echo e >e.txt && git add e.txt && git commit -qm "Add e"
ok "$lh" pr create --title Dropped
lacks "bye"
ok "$lh" pr close 2
has "Started nod, bye"
wait_for "Trigger bye on closed: succeeded" "$lh" pr show 2
wait_for "Trigger nod on closed: succeeded" "$lh" pr show 2
ok "$lh" run show "$(newest_run envs)"
has_line "LH_EVENT=closed"
has_line "LH_PROPOSAL=2"
ng "$lh" pr check 2
has "#2 is closed"
ok "$lh" trigger remove bye
has "Removed bye"
ng "$lh" trigger show bye
has "there is no trigger bye"
ok "$lh" pr show 2
has "Trigger bye on closed: succeeded"
git switch -q main
settle

# ── lh run clean ──────────────────────────────────────────────────────
# Only what git ignores goes, and only from the run worktrees.
wt=.localhub/worktrees/run-1
exists "$wt/.git"
echo '*.out' >>.git/info/exclude
echo x >"$wt/build.out"
echo x >"$wt/note.txt"
mkdir -p .localhub/worktrees/other && echo x >.localhub/worktrees/other/keep.out
echo cached >.localhub/cache/c.txt
ok "$lh" status
has "Worktrees: "
has "cache 7 B in .localhub/cache/"
ok "$lh" run clean
has "Cleaned .localhub/worktrees/run-1: "
has "Freed "
lacks "Skipped"
absent "$wt/build.out"
exists "$wt/note.txt"
exists "$wt/vars.env"
exists .localhub/worktrees/other/keep.out
exists .localhub/cache/c.txt
ok "$lh" run clean --cache
has "Cleaned .localhub/cache: 7 B"
absent .localhub/cache/c.txt
exists .localhub/cache
ok "$lh" status --json
has '"worktreeBytes":'
has '"cacheBytes":0}'
ng "$lh" run clean --all
has "unexpected argument: --all"

# ── the API ───────────────────────────────────────────────────────────
start_serve
http 200 GET $api/commands
has '"name":"greet"'
http 200 POST $api/commands '{"name":"web","line":"echo from web"}'
http 200 GET $api/commands/web
has '"line":"echo from web"'
http 400 POST $api/commands '{"name":"WEB","line":"true"}'
has "there is a command web already"
http 200 PATCH $api/commands/web '{"isShortcut":true}'
has '"isShortcut":true'
has '"description":""'
http 200 PATCH $api/commands/web '{"description":"Say where it runs"}'
has '"description":"Say where it runs"'
has '"isShortcut":true'
http 200 POST $api/commands/web/runs '{}'
has '"origin":"shortcut"'
has '"branch":"main"'
run=$(grep -o '"id":[0-9]*' "$out" | head -1 | cut -d: -f2)
for _ in $(seq 100); do
    send GET "$api/runs/$run" ""
    grep -qF '"state":"succeeded"' "$out" && break
    sleep 0.05
done
has '"log":"from web\n"'
# On a branch that is checked out, it runs there, with what is not committed.
echo "not committed" >note.txt
http 200 PATCH $api/commands/web '{"line":"cat note.txt"}'
http 200 POST $api/commands/web/runs '{"branch":"main"}'
has '"origin":"branch"'
has '"commit":null'
run=$(grep -o '"id":[0-9]*' "$out" | head -1 | cut -d: -f2)
for _ in $(seq 100); do
    send GET "$api/runs/$run" ""
    grep -qF '"state":"succeeded"' "$out" && break
    sleep 0.05
done
has '"log":"not committed\n"'
mv note.txt "$work/note.txt"
# With max_runs 1, a run waits while another runs, in any project.
http 200 PATCH /api/global-settings '{"maxRuns":1}'
has '"maxRuns":1'
http 200 PATCH $api/commands/web '{"line":"sleep 1; echo first"}'
http 200 POST $api/commands/web/runs '{}'
first=$(grep -o '"id":[0-9]*' "$out" | head -1 | cut -d: -f2)
# The second starts once the first has the slot; started together, either may get it.
for _ in $(seq 100); do
    send GET "$api/runs/$first" ""
    grep -qF '"state":"running"' "$out" && break
    sleep 0.05
done
has '"state":"running"'
http 200 POST $api/commands/greet/runs '{}'
second=$(grep -o '"id":[0-9]*' "$out" | head -1 | cut -d: -f2)
send GET "$api/runs/$second" ""
has '"state":"waiting"'
ok "$lh" run greet
has "Waiting for a free slot (max_runs: 1, in the global settings)"
send GET "$api/runs/$first" ""
has '"state":"succeeded"'
for _ in $(seq 100); do
    send GET "$api/runs/$second" ""
    grep -qF '"state":"succeeded"' "$out" && break
    sleep 0.05
done
has '"state":"succeeded"'
# A job of a trigger that waits for the slot can be cancelled.
http 200 PATCH $api/commands/web '{"line":"sleep 30"}'
http 200 POST $api/commands/web/runs '{}'
first=$(grep -o '"id":[0-9]*' "$out" | head -1 | cut -d: -f2)
wait_for "running" "$lh" run list web
ok "$lh" pr reopen 2
ok "$lh" pr close 2
has "Started nod"
ok "$lh" pr show 2
has "Trigger nod on closed: waiting"
waiting=$(newest_run envs)
ok "$lh" run show "$waiting"
has "Run $waiting: envs (waiting)"
ok "$lh" run cancel "$waiting"
ok "$lh" run show "$waiting"
has "Run $waiting: envs (cancelled)"
ok "$lh" pr show 2
has "Trigger nod on closed: cancelled"
ok "$lh" run cancel "$first"
http 200 PATCH /api/global-settings '{"maxRuns":0}'
# A run whose worktree cannot be prepared ends, and its command can be deleted.
settle
touch .git/worktrees/run-1/index.lock
http 200 POST $api/commands '{"name":"blocked","line":"true"}'
http 200 POST $api/commands/blocked/runs '{}'
wait_for "failed" "$lh" run list blocked
mv .git/worktrees/run-1/index.lock "$work/index.lock"
http 200 DELETE $api/commands/blocked
http 200 GET $api/commands
has '"triggers":["check","after"]'
http 200 GET $api/triggers
has '"maxCount":16'
has '{"id":1,"name":"check","events":["proposal"],"branches":[],"paths":["src/**"],"commands":["greet"],"isRequired":true}'
has '"baseJobs":[{"id":'
has '"trigger":"after","event":"merged","isRequired":false,"state":"cancelled","proposal":1,"branch":"feature/check"'
http 200 POST $api/triggers '{"name":"api","events":["approved","proposal"],"commands":["greet"],"branches":["main"],"paths":["src/**","!src/**/*.test.ts"]}'
has '"name":"api","events":["proposal","approved"],"branches":["main"],"paths":["src/**","!src/**/*.test.ts"],"commands":["greet"],"isRequired":false}'
# The merge settings choose the required triggers.
http 200 GET $api/repository
has '"requiredTriggers":["check"]'
http 200 PATCH $api/settings '{"requiredTriggers":["API","check"]}'
has '"requiredTriggers":["check","api"]'
http 400 PATCH $api/settings '{"requiredTriggers":["none"]}'
has "there is no trigger none"
http 400 PATCH $api/settings '{"requiredTriggers":["after"]}'
has "after is not on proposal"
http 200 GET $api/triggers
has '"name":"api","events":["proposal","approved"],"branches":["main"],"paths":["src/**","!src/**/*.test.ts"],"commands":["greet"],"isRequired":true}'
http 400 POST $api/triggers '{"name":"bad","events":["proposal"],"commands":["greet"],"paths":["!src/**"]}'
has "only ! patterns"
http 400 POST $api/triggers '{"name":"bad","events":["proposal"],"commands":["greet"],"branches":[""]}'
http 400 POST $api/triggers '{"name":"bad","events":["someday"],"commands":["greet"]}'
http 400 POST $api/triggers '{"name":"bad","events":["pushed"],"commands":["greet"]}'
http 400 POST $api/triggers '{"name":"bad","events":[],"commands":["greet"]}'
has "a trigger needs an event"
http 400 POST $api/triggers '{"name":"bad","events":["merged"],"commands":[]}'
http 400 POST $api/triggers '{"name":"API","events":["merged"],"commands":["greet"]}'
has "there is a trigger api already"
http 404 POST $api/triggers '{"name":"bad","events":["merged"],"commands":["none"]}'
http 200 PATCH $api/triggers/API '{"events":["merged"],"paths":[]}'
has '"name":"api","events":["merged"],"branches":["main"],"paths":[],"commands":["greet"],"isRequired":false}'
http 404 PATCH $api/triggers/none '{}'
http 200 DELETE $api/triggers/api
lacks '"name":"api"'
http 200 GET $api/repository
has '"requiredTriggers":["check"]'
http 409 POST $api/proposals/2/check
has "invalid_state"
http 200 GET "$api/runs/$(newest_run envs)"
has '"origin":"trigger","trigger":"'
http 409 DELETE $api/commands/greet
has "command_in_use"
http 200 DELETE $api/commands/web

# proposal: lh serve sees new commits of a proposal, also those made while it
# was stopped.
git switch -qc pushed-work && echo g >g.txt && git add g.txt && git commit -qm "Add g"
ok "$lh" pr create --title Pushed
mkdir -p docs && echo j >docs/j.md && git add docs && git commit -qm "Add j"
wait_long "Trigger docs on proposal: succeeded at $(git rev-parse HEAD | cut -c1-7)" "$lh" pr show 3
ok "$lh" run show "$(newest_run envs)"
has_line "LH_EVENT=proposal"
has_line "LH_BRANCH=pushed-work"
has_line "LH_COMMIT=$(git rev-parse HEAD)"
has_line "LH_PROPOSAL=3"
stop_serve
echo k >docs/k.md && git add docs && git commit -qm "Add k"
start_serve
wait_long "Trigger docs on proposal: succeeded at $(git rev-parse HEAD | cut -c1-7)" "$lh" pr show 3
git switch -q main

# ── branches ──────────────────────────────────────────────────────────
git switch -q main
git branch done-work
git switch -qc open-work && echo d >d.txt && git add d.txt && git commit -qm "Add d"
git switch -q main
http 200 GET $api/branches
has '"name":"main"'
has '"deleteBlocker":"it is the base branch"'
has '"name":"open-work"'
has '"deleteBlocker":"it has commits that are not merged"'
http 409 DELETE "$api/branches?name=main"
http 409 DELETE "$api/branches?name=open-work"
http 200 DELETE "$api/branches?name=done-work"
lacks '"name":"done-work"'
ok git branch --list open-work
has "open-work"
http 200 POST $api/branches '{"name":"from-open","from":"open-work"}'
has '"name":"from-open"'
ok git rev-parse from-open open-work
[ "$(uniq "$out" | wc -l | tr -d ' ')" = 1 ] || fail "from-open starts at open-work"
http 200 POST $api/branches '{"name":"next-work"}'
ok git rev-parse next-work main
[ "$(uniq "$out" | wc -l | tr -d ' ')" = 1 ] || fail "next-work starts at main"
http 400 POST $api/branches '{"name":"next-work"}'
has "there is a branch next-work already"
http 400 POST $api/branches '{"name":"bad name"}'
has "is not a valid branch name"
http 404 POST $api/branches '{"name":"other","from":"none"}'
ok git branch --show-current
has "main"

# Deleting an open proposal closes it, which runs the triggers on closed; one
# that is closed already runs nothing.
git switch -q open-work
ok "$lh" pr create --title Unwanted --no-issue
id=$(sed -n 's/^Created proposal #\([0-9]*\):.*/\1/p' "$out")
ok "$lh" pr delete "$id"
has "Started nod"
wait_for "Trigger nod on closed: succeeded" "$lh" pr show "$id"
ok "$lh" run show "$(newest_run envs)"
has_line "LH_EVENT=closed"
has_line "LH_PROPOSAL=$id"
ok "$lh" pr delete 2
lacks "Started"
ng "$lh" pr delete 2
has "#2 is deleted"
# The same through the API, by the one who wrote it.
http 200 POST $api/proposals '{"branch":"open-work","title":"Unwanted again","issues":[]}'
id=$(grep -o '"id":[0-9]*' "$out" | head -1 | cut -d: -f2)
http 200 DELETE "$api/proposals/$id"
wait_for "Trigger nod on closed: succeeded" "$lh" pr show "$id"
git switch -q main
stop_serve
settle
cd "$p1" || exit 1
