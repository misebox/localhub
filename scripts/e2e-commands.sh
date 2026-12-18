# Commands, runs, Proposal Check, After Merge and branches. Sourced by e2e.sh,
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
# Waits until no run of lh runs, so the work directory can be deleted.
settle() {
    for _ in $(seq 100); do
        "$lh" run list --all >"$out" 2>&1
        grep -qF "running" "$out" || return 0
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
ok "$lh" command add fail 'echo bad; exit 3'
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
ok "$lh" command show HELLO
has "env file:  vars.env"
has "env:       BOTH=var"
# Runs on a branch need sub/ in the commit.
touch sub/.keep && git add sub/.keep vars.env && git commit -qm "Add sub"

# ── lh run ────────────────────────────────────────────────────────────
ok "$lh" run hello
has "hi file var"
has "$work/commands/sub"
ng "$lh" run fail
has "bad"
has "fail exited with 3"
ok "$lh" run list
has "failed      fail  here on main"
# When the reader of the output goes away, lh stops quietly.
"$lh" run list --all 2>"$out" | head -c 1 >/dev/null
lacks "WriteFailed"
ok "$lh" run show 1
has "Run 1: hello (succeeded)"
has "hi file var"
exists .localhub/logs/hello/1.log
ok "$lh" command edit hello --name greet --no-shortcut
exists .localhub/logs/greet/1.log
absent .localhub/logs/hello
ok "$lh" run show 1
has "Run 1: hello"
ng "$lh" run hello
has "there is no command hello"

# ── Proposal Check ────────────────────────────────────────────────────
ok "$lh" trigger check greet fail --required
has "Proposal Check: greet, fail (required to merge)"
ng "$lh" command remove fail
has "take it out of Proposal Check first"
git switch -qc feature/check && echo b >b.txt && git add b.txt && git commit -qm "Add b"
ok "$lh" pr create --title Checked
has "Proposal Check started"
wait_for "Proposal Check: failed" "$lh" show 1
has "fail failed: \`lh run show"
ok "$lh" pr approve 1
ng "$lh" pr merge 1
has "Proposal Check is required"
ok "$lh" trigger check greet
ok "$lh" pr check 1
has "Proposal Check of #1 started"
wait_for "Proposal Check: succeeded" "$lh" show 1
ok "$lh" show 1 --json
has '"check":{"id":'
has '"isCheckRequired":true'

# A new commit makes the check of the old one count no more.
echo c >c.txt && git add c.txt && git commit -qm "Add c"
ok "$lh" pr approve 1
ng "$lh" pr merge 1
has "Proposal Check is required"
ok "$lh" pr check 1
wait_for "Proposal Check: succeeded" "$lh" show 1
lacks "not the newest commit"

# ── After Merge ───────────────────────────────────────────────────────
ok "$lh" command add slow 'echo start; sleep 5; echo never'
ok "$lh" trigger after-merge slow
ok "$lh" pr merge 1
has "After Merge started"
wait_for "running" "$lh" run list
run=$(awk '/running/ { print $1; exit }' "$out")
ng "$lh" command remove slow
has "take it out of After Merge first"
ok "$lh" run cancel "$run"
wait_for "After Merge: cancelled" "$lh" show 1
ok "$lh" trigger after-merge greet
ok "$lh" trigger check --none
ok "$lh" trigger show
has "Proposal Check: nothing (required to merge)"
has "After Merge: greet"
ok "$lh" command remove slow
absent .localhub/logs/slow
settle

# ── the API ───────────────────────────────────────────────────────────
start_serve
http 200 GET $api/commands
has '"name":"greet"'
has '"maxCount":16'
http 200 POST $api/commands '{"name":"web","line":"echo from web"}'
http 200 GET $api/commands/web
has '"line":"echo from web"'
http 400 POST $api/commands '{"name":"WEB","line":"true"}'
has "there is a command web already"
http 200 PATCH $api/commands/web '{"isShortcut":true}'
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
http 200 PUT $api/triggers/proposal-check '{"commands":["greet"],"isRequired":false}'
has '"proposalCheck":{"commands":["greet"],"isRequired":false}'
http 404 PUT $api/triggers/after-merge '{"commands":["none"]}'
http 409 DELETE $api/commands/greet
has "command_in_use"
http 200 DELETE $api/commands/web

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
stop_serve
settle
cd "$p1" || exit 1
