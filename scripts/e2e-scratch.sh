# lh scratch: the files of a project that are not committed. Sourced by e2e.sh.
# shellcheck shell=bash disable=SC2154

scratch_from=$PWD
new_repo scratch
ok "$lh" init
ok "$lh" scratch list
has "No scratch files"
ok "$lh" scratch list --json
has_json '{"path":"","entries":[]}'

# add makes the folders on the way and never writes over a file.
ok "$lh" scratch add notes/plan.md --body "# Plan
Ship the SEARCH page"
has "Added notes/plan.md"
contains .localhub/scratch/notes/plan.md "Ship the SEARCH page"
ng "$lh" scratch add notes/plan.md --body "other"
has "notes/plan.md exists already"
contains .localhub/scratch/notes/plan.md "Ship the SEARCH page"
printf 'run 1\nall passed\n' >"$work/test.log"
ok "$lh" scratch add logs/test.log --file "$work/test.log"
ng "$lh" scratch add notes/a.md
ng "$lh" scratch add notes/a.md --body a --file "$work/test.log"
ng "$lh" scratch add notes/a.md --file "$work/missing"
has "cannot read"

ok "$lh" scratch show notes/plan.md
has "Ship the SEARCH page"
ok "$lh" scratch show notes/plan.md --json
has_json '"bodyHtml":"<h1>Plan</h1>'
printf 'PNG\0\1' >.localhub/scratch/notes/image.png
ng "$lh" scratch show notes/image.png
has "not a text file"
ng "$lh" scratch show notes
has "notes is a folder"
ng "$lh" scratch show notes/missing.md
has "there is no notes/missing.md"

ok "$lh" scratch edit notes/plan.md --body "# Plan
Ship the search page first"
has "Saved notes/plan.md"
contains .localhub/scratch/notes/plan.md "first"
ng "$lh" scratch edit notes/new.md --body "x"
has "there is no notes/new.md"

ok "$lh" scratch mkdir research/cache
has "Made research/cache/"
ng "$lh" scratch mkdir research
has "research exists already"

# Folders first, then files.
ok "$lh" scratch list
first=$(head -n 1 "$out")
case "$first" in *"logs/") ;; *) fail "folders come first: $first" ;; esac
ok "$lh" scratch list notes
has "image.png"
has "plan.md"
ok "$lh" scratch list research/cache
has "research/cache/ is empty"

ok "$lh" scratch search search
has "notes/plan.md:2: Ship the search page first"
ok "$lh" scratch search PLAN
has "notes/plan.md"
lacks "image.png"
ok "$lh" scratch search CACHE --json
has_json '{"path":"research/cache","line":null,"text":null}'
ok "$lh" scratch search nothing-has-this
has "No matches."
ng "$lh" scratch search

ok "$lh" scratch mv notes/plan.md research/plan.md
has "Moved notes/plan.md to research/plan.md"
exists .localhub/scratch/research/plan.md
absent .localhub/scratch/notes/plan.md
ng "$lh" scratch mv logs/test.log research/plan.md
has "research/plan.md exists already"
ng "$lh" scratch mv research research/cache/inner
has "cannot go inside itself"

ng "$lh" scratch delete research
has "research is not empty"
ok "$lh" scratch delete research/cache
absent .localhub/scratch/research/cache
ok "$lh" scratch delete research --recursive
absent .localhub/scratch/research
ok "$lh" scratch delete logs/test.log
ng "$lh" scratch delete logs/test.log

# Paths stay inside .localhub/scratch/.
echo secret >"$work/secret.txt"
ln -s "$work" .localhub/scratch/out
for path in ../secret.txt /etc/hosts notes//a.md notes/./a.md notes/../a.md; do
    ng "$lh" scratch show "$path"
    has "invalid path"
done
ng "$lh" scratch show out/secret.txt
has "leads outside .localhub/scratch/"
ng "$lh" scratch add out/new.md --body x
absent "$work/new.md"
ng "$lh" scratch delete ""
has "not the folder itself"
ng "$lh" scratch delete out
exists "$work/secret.txt"

ng "$lh" scratch nope
has "unknown scratch subcommand"
clean
cd "$scratch_from" || exit 1
