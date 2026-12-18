# Registration of projects in the global config. Sourced by e2e.sh.
# shellcheck shell=bash disable=SC2154

back=$(pwd)
global="$XDG_CONFIG_HOME/localhub/config.json"

new_repo my.app
ok "$lh" init
has "create     $global (project my.app)"
contains "$global" "{\"name\":\"my.app\",\"path\":\"$(pwd -P)\",\"visible\":true}"
ok "$lh" update
lacks "$global"

# The same name in URLs, in other letters, is taken.
new_repo My-App
ng "$lh" init
has "the project my.app has the same name in URLs as My-App: choose another name with --name"
absent .localhub
ng "$lh" init --name "a b"
has "has a space"
ok "$lh" init --name second
has "project second"
ok "$lh" update --name third
has "update     $global (project third)"
contains "$global" '"name":"third"'
ng "$lh" update --name MY.APP --dry-run
has "--name"
ok "$lh" uninstall
has "edit       $global (project third)"
if grep -qF '"third"' "$global"; then fail "uninstall left the project in $global"; fi
contains "$global" '"name":"my.app"'

# --root: the project in that folder, from anywhere; git runs there too.
cd "$work" || exit 1
ok "$lh" --root my.app issue create "Via root"
ok "$lh" --root "$work/my.app" issue list
has "Via root"
ok "$lh" --root my.app status
has "main"
# A file named on the command line is taken from where lh was started.
echo "Rules from here" >rules-here.md
ok "$lh" --root my.app policy set --file rules-here.md
ok "$lh" --root my.app policy
has "Rules from here"
mkdir -p my.app/sub
ng "$lh" --root my.app/sub status
has "not a localhub project"
ng "$lh" --root nowhere status
ng "$lh" --root
new_repo rooted
cd "$work" || exit 1
ok "$lh" --root rooted init
exists rooted/.localhub
contains "$global" '"name":"rooted"'
ok "$lh" --help
has "--root <path>"

cd "$back" || exit 1
