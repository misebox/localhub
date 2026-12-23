# lh desk: the files of a project that are not committed. Sourced by e2e.sh.
# shellcheck shell=bash disable=SC2154

desk_from=$PWD
new_repo desk
ok "$lh" init
ok "$lh" desk list
has "No desk files"
ok "$lh" desk list --json
has_json '{"path":"","entries":[]}'

# add makes the folders on the way and never writes over a file.
ok "$lh" desk add notes/plan.md --body "# Plan
Ship the SEARCH page"
has "Added notes/plan.md"
contains .localhub/desk/notes/plan.md "Ship the SEARCH page"
ng "$lh" desk add notes/plan.md --body "other"
has "notes/plan.md exists already"
contains .localhub/desk/notes/plan.md "Ship the SEARCH page"
printf 'run 1\nall passed\n' >"$work/test.log"
ok "$lh" desk add logs/test.log --file "$work/test.log"
ng "$lh" desk add notes/a.md
ng "$lh" desk add notes/a.md --body a --file "$work/test.log"
ng "$lh" desk add notes/a.md --file "$work/missing"
has "cannot read"

ok "$lh" desk show notes/plan.md
has "Ship the SEARCH page"
ok "$lh" desk show notes/plan.md --json
has_json '"bodyHtml":"<h1>Plan</h1>'
printf 'PNG\0\1' >.localhub/desk/notes/image.png
ng "$lh" desk show notes/image.png
has "not a text file"
ng "$lh" desk show notes
has "notes is a folder"
ng "$lh" desk show notes/missing.md
has "there is no notes/missing.md"

ok "$lh" desk edit notes/plan.md --body "# Plan
Ship the search page first"
has "Saved notes/plan.md"
contains .localhub/desk/notes/plan.md "first"
ng "$lh" desk edit notes/new.md --body "x"
has "there is no notes/new.md"

ok "$lh" desk mkdir research/cache
has "Made research/cache/"
ng "$lh" desk mkdir research
has "research exists already"

# Folders first, then files.
ok "$lh" desk list
first=$(head -n 1 "$out")
case "$first" in *"logs/") ;; *) fail "folders come first: $first" ;; esac
ok "$lh" desk list notes
has "image.png"
has "plan.md"
ok "$lh" desk list research/cache
has "research/cache/ is empty"

ok "$lh" desk search search
has "notes/plan.md:2: Ship the search page first"
ok "$lh" desk search PLAN
has "notes/plan.md"
lacks "image.png"
ok "$lh" desk search CACHE --json
has_json '{"path":"research/cache","line":null,"text":null}'
ok "$lh" desk search nothing-has-this
has "No matches."
ng "$lh" desk search

ok "$lh" desk mv notes/plan.md research/plan.md
has "Moved notes/plan.md to research/plan.md"
exists .localhub/desk/research/plan.md
absent .localhub/desk/notes/plan.md
ng "$lh" desk mv logs/test.log research/plan.md
has "research/plan.md exists already"
ng "$lh" desk mv research research/cache/inner
has "cannot go inside itself"

ng "$lh" desk delete research
has "research is not empty"
ok "$lh" desk delete research/cache
absent .localhub/desk/research/cache
ok "$lh" desk delete research --recursive
absent .localhub/desk/research
ok "$lh" desk delete logs/test.log
ng "$lh" desk delete logs/test.log

# Paths stay inside .localhub/desk/.
echo secret >"$work/secret.txt"
ln -s "$work" .localhub/desk/out
for path in ../secret.txt /etc/hosts notes//a.md notes/./a.md notes/../a.md; do
    ng "$lh" desk show "$path"
    has "invalid path"
done
ng "$lh" desk show out/secret.txt
has "leads outside .localhub/desk/"
ng "$lh" desk add out/new.md --body x
absent "$work/new.md"
ng "$lh" desk delete ""
has "not the folder itself"
ng "$lh" desk delete out
exists "$work/secret.txt"

ng "$lh" desk nope
has "unknown desk subcommand"
clean
cd "$desk_from" || exit 1
