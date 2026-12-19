# Requests to agents: lh agent ask, lh agent wait and the ask-watch hook. Sourced by e2e.sh.
# shellcheck shell=bash disable=SC2154

new_repo ask
"$lh" init >/dev/null
unset CLAUDECODE LH_AGENT
in_session() { env CLAUDECODE=1 CLAUDE_CODE_SESSION_ID="$1" "${@:2}"; }
# hook <session> <event>: what the hook prints is in $out.
hook() {
    printf '{"session_id":"%s","hook_event_name":"%s","tool_name":"Bash"}' "$1" "$2" | "$lh" hook ask-watch >"$out" 2>&1 ||
        fail "ask-watch must not fail"
    passed=$((passed + 1))
}
silent() { [ ! -s "$out" ] || fail "the hook should print nothing"; }

ok "$lh" issue create "Add login" --body $'One\nTwo'
ok in_session s1 "$lh" issue create "From an agent"
hook s1 PostToolUse
silent

# A request waits until an agent looks; a person does not answer it by looking.
ok "$lh" agent ask 1 "Is this enough?"
has "Asked an agent to look at #1"
ng "$lh" agent ask 1
has "waiting already"
ng "$lh" agent ask 1 --wrong
ok "$lh" issue show 1
has "e2e asks an agent to look: Is this enough?"
ok "$lh" agent wait
has "#1 (Add login): Is this enough?"
has 'Run `lh issue show 1`'
# The older form still works.
ok "$lh" wait
has "#1 (Add login): Is this enough?"

# After a tool, a session hears only about what it worked on; after a prompt, about all. Once.
hook s1 PostToolUse
silent
hook s1 UserPromptSubmit
has '"hookEventName":"UserPromptSubmit"'
has 'Run `lh issue show 1`'
hook s1 UserPromptSubmit
silent
# The older form still works.
ok "$lh" ask 2
hook s1 PostToolUse
has '"hookEventName":"PostToolUse"'
has "lh hook ask-watch: e2e asks an agent to look at #2 (From an agent)"
hook s1 PostToolUse
silent
ok "$lh" agent ask 2 --cancel
ng "$lh" agent ask 2 --cancel
has "no request for #2 is waiting"

# A session is not told about its own request.
ok in_session s1 "$lh" agent ask 2 "Second opinion"
hook s1 PostToolUse
silent
hook s2 UserPromptSubmit
has "claude-code asks an agent to look at #2"

# A request on a proposal tells to show it with lh pr.
ok "$lh" pr create --draft --title "An idea"
ok "$lh" agent ask 3
hook s2 UserPromptSubmit
has 'Run `lh pr show 3`'
ok "$lh" agent ask 3 --cancel

# An agent that looks gets the request and the changes since its last look.
ok in_session s1 "$lh" issue show 1
has "e2e asks an agent to look: Is this enough?"
lacks "Changed since"
ok in_session s1 "$lh" issue show 1
lacks "asks an agent"
ok "$lh" issue show 1
has "claude-code looked at it"
ok "$lh" issue edit 1 --title "Add sign-in" --body $'One\nThree'
ok "$lh" comment add 1 "Please use a form"
ok in_session s1 "$lh" issue show 1 --json
has '"request":null'
has '"oldTitle":"Add login"'
has '"newComments":[1]'
ok "$lh" issue edit 1 --body $'One\nFour'
ok in_session s1 "$lh" issue show 1
has "Changed since you last looked"
has "    +Four"
lacks "No newline"
absent .localhub/tmp/text-before
ok "$lh" issue show 1
lacks "Changed since"

# wait ends when the request comes, for the items it was given.
ng "$lh" agent wait 99
has "there is no #99"
ng "$lh" agent wait x
has "usage: lh agent wait [<id>...]"
"$lh" agent wait 1 >"$work/wait.out" 2>&1 &
wait_pid=$!
ok "$lh" agent ask 1 "Now?"
for _ in $(seq 50); do
    kill -0 "$wait_pid" 2>/dev/null || break
    sleep 0.1
done
if kill -0 "$wait_pid" 2>/dev/null; then kill "$wait_pid"; fail "lh agent wait did not end"; fi
contains "$work/wait.out" "#1 (Add sign-in): Now?"
if grep -qF "#2" "$work/wait.out"; then fail "lh agent wait 1 told about #2"; fi

# Broken input never fails the hook.
printf 'not json' | "$lh" hook ask-watch >"$out" 2>&1 || fail "ask-watch must not fail on bad input"
silent
hook ../../x UserPromptSubmit
silent

# claude install takes out the hooks of older versions.
mkdir -p .claude
printf '{"hooks":{"PreToolUse":[{"hooks":[{"type":"command","command":"lh review-watch check"}]}]}}' >.claude/settings.local.json
ok "$lh" claude install
contains .claude/settings.local.json "lh hook ask-watch"
if grep -qF "review-watch" .claude/settings.local.json; then fail "an old hook is left"; fi
# The older name still works.
ok "$lh" uninstall-claude
absent .claude
clean
cd "$p1" || exit 1
