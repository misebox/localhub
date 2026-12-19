# lh claude install, lh claude uninstall, and what lh update cleans up of older
# versions. Sourced by e2e.sh; CLAUDE_CONFIG_DIR is inside $work.
# shellcheck shell=bash disable=SC2154

back=$PWD
if command -v sha256sum >/dev/null 2>&1; then sha256=(sha256sum); else sha256=(shasum -a 256); fi
hash_of() { "${sha256[@]}" "$1" | cut -d' ' -f1; }
skills="lh-work lh-review lh-issue lh-status"

# ── claude install in a project ───────────────────────────────────────
new_repo claude
"$lh" init >/dev/null
mkdir -p .claude
printf '{"model":"x"}\n' >.claude/settings.local.json
ok "$lh" claude install --dry-run
has "create     .claude/skills/lh-work/SKILL.md"
absent .claude/skills
ok "$lh" claude install
for s in $skills; do
    contains ".claude/skills/$s/SKILL.md" "name: $s"
    contains .localhub/installed-files ".claude/skills/$s/SKILL.md"
done
if grep -qF disable-model-invocation .claude/skills/lh-work/SKILL.md; then fail "a project skill is not for the model"; fi
has "merge      .claude/settings.local.json"
has "echo 'settings.local.json' >> .claude/.gitignore"
has "echo 'skills/lh-*' >> .claude/.gitignore"
has "echo '*' >> .claude/.gitignore"
absent .claude/.gitignore
for c in "lh hook session-start" "lh hook track" "lh hook ask-watch" "lh hook flush" "lh hook check-deny" "lh hook log-permission" \
    "Bash(lh:*)" '"model": "x"'; do
    contains .claude/settings.local.json "$c"
done
ok "$lh" update
lacks "lh claude install"
# The older name still works.
ok "$lh" install-claude
has "unchanged  .claude/skills/lh-work/SKILL.md"
has "unchanged  .claude/settings.local.json"

# Hooks with the older command names: update says so, and install replaces them.
cp .claude/settings.local.json "$work/settings"
printf '%s\n' '{"model":"x","hooks":{"SessionStart":[{"matcher":"startup","hooks":[{"type":"command","command":"lh session-start","timeout":5}]}],"Stop":[{"hooks":[{"type":"command","command":"lh flush","timeout":3}]}]}}' \
    >.claude/settings.local.json
ok "$lh" update
has "lh's hooks in .claude/settings.local.json use the older command names, which still work."
has "and the skills with \`lh claude install\`."
ok "$lh" claude install
has "merge      .claude/settings.local.json"
for c in "lh hook session-start" "lh hook flush" "lh hook check-deny"; do
    contains .claude/settings.local.json "$c"
done
if grep -qE '"lh (session-start|flush)"' .claude/settings.local.json; then fail "older hook names left in settings.local.json"; fi
ok "$lh" update
lacks "older command names"
cp "$work/settings" .claude/settings.local.json

# A skill as an older lh wrote it is replaced; an edited one is kept.
echo "old" >.claude/skills/lh-review/SKILL.md
grep -v lh-review .localhub/installed-files >"$work/record"
echo "$(hash_of .claude/skills/lh-review/SKILL.md) .claude/skills/lh-review/SKILL.md" >>"$work/record"
cp "$work/record" .localhub/installed-files
echo "my note" >>.claude/skills/lh-work/SKILL.md
ok "$lh" claude install
has "update     .claude/skills/lh-review/SKILL.md"
has "keep       .claude/skills/lh-work/SKILL.md"
contains .claude/skills/lh-review/SKILL.md "name: lh-review"
contains .claude/skills/lh-work/SKILL.md "my note"
contains .claude/skills/lh-work/SKILL.md.lh-new "name: lh-work"

# Settings that cannot be read are left as they are.
cp .claude/settings.local.json "$work/settings"
printf 'not json' >.claude/settings.local.json
ok "$lh" claude install
has "keep       .claude/settings.local.json"
[ "$(cat .claude/settings.local.json)" = "not json" ] || fail "unreadable settings changed"
contains .claude/settings.local.json.lh-new "lh hook session-start"
cp "$work/settings" .claude/settings.local.json

# claude uninstall takes out only what lh added.
ok "$lh" claude uninstall --dry-run
exists .claude/skills/lh-review/SKILL.md
ok "$lh" claude uninstall
has "keep       .claude/skills/lh-work/SKILL.md"
absent .claude/skills/lh-review
absent .claude/skills/lh-work/SKILL.md.lh-new
absent .claude/settings.local.json.lh-new
contains .claude/skills/lh-work/SKILL.md "my note"
contains .claude/settings.local.json '"model": "x"'
if grep -qF 'lh' .claude/settings.local.json; then fail "lh settings left in settings.local.json"; fi
ok "$lh" update
has "lh claude install --global"

# A project install needs a project.
mkdir -p "$work/no-project"
cd "$work/no-project" || exit 1
ng "$lh" claude install
has "not a localhub project"
ng "$lh" claude install --nope
has "usage: lh claude install [--global] [--dry-run]"
absent .claude

# ── claude install --global ───────────────────────────────────────────
mkdir -p "$CLAUDE_CONFIG_DIR"
printf '{"theme":"dark"}\n' >"$CLAUDE_CONFIG_DIR/settings.json"
ok "$lh" claude install --global
lacks ".gitignore"
for s in $skills; do
    contains "$CLAUDE_CONFIG_DIR/skills/$s/SKILL.md" "disable-model-invocation: true"
    contains "$XDG_CONFIG_HOME/localhub/claude-files" "$CLAUDE_CONFIG_DIR/skills/$s/SKILL.md"
done
contains "$CLAUDE_CONFIG_DIR/settings.json" "lh hook check-deny"
contains "$CLAUDE_CONFIG_DIR/settings.json" '"theme": "dark"'
absent .claude
cd "$work/claude" || exit 1
ok "$lh" update
lacks "lh claude install"
cd "$work/no-project" || exit 1
ok "$lh" claude uninstall --global
absent "$CLAUDE_CONFIG_DIR/skills/lh-work"
absent "$XDG_CONFIG_HOME/localhub/claude-files"
contains "$CLAUDE_CONFIG_DIR/settings.json" '"theme": "dark"'
if grep -qF 'lh' "$CLAUDE_CONFIG_DIR/settings.json"; then fail "lh settings left in settings.json"; fi
exists "$CLAUDE_CONFIG_DIR"

# Without CLAUDE_CONFIG_DIR, in ~/.claude.
ok env -u CLAUDE_CONFIG_DIR HOME="$work/home" "$lh" claude install --global
contains "$work/home/.claude/skills/lh-status/SKILL.md" "name: lh-status"
contains "$work/home/.claude/settings.json" "lh hook session-start"
ok env -u CLAUDE_CONFIG_DIR HOME="$work/home" "$lh" claude uninstall --global
absent "$work/home/.claude/skills/lh-status"
absent "$work/home/.claude/settings.json"
exists "$work/home/.claude"

# ── update cleans up what older versions wrote ────────────────────────
new_repo legacy-files
"$lh" init >/dev/null
mkdir -p .claude/commands .localhub/hooks
# Commands as lh wrote them, by the record, and by a version with no record.
echo "review" >.claude/commands/lh-review.md
echo "issue" >.claude/commands/lh-issue.md
cat >.claude/commands/lh-work.md <<'EOF'
自律的に issue を処理する:

1. `lh issue list` で open の issue を確認する
2. 最も優先度の高い issue を選び `lh issue show <id>` で内容を把握する
3. issue のブランチに切り替えて実装を行う
4. 実装完了後 `lh review start --issue <id>` でセルフレビューを実行する
5. レビュー OK なら `lh issue close <id>`
6. 行き詰まったら `lh issue block <id> "理由"` で記録し、次の issue へ移る
7. 進捗は `lh issue comment <id> "状況"` で記録する

ルール:
- 3回試行して解決しない問題は block する
- block 時は理由を具体的に記録する
- 各 issue 完了時にコミットする

$ARGUMENTS
EOF
echo "left" >.claude/commands/lh-work.md.lh-new
echo "script" >.localhub/hooks/check-deny.sh
echo "2026-12-14T13:05:09 Bash(git:*) | git push" >.localhub/hooks/permission.log
section=$'## localhub\n\nold text'
printf '# My notes\n\n%s\n' "$section" >CLAUDE.local.md
echo "x" >CLAUDE.local.md.lh-new
{
    echo "$(hash_of .claude/commands/lh-review.md) .claude/commands/lh-review.md"
    echo "0000 .claude/commands/lh-issue.md"
    echo "$(hash_of .localhub/hooks/check-deny.sh) .localhub/hooks/check-deny.sh"
    echo "$(printf '%s' "$section" | "${sha256[@]}" | cut -d' ' -f1) CLAUDE.local.md#localhub"
} >.localhub/installed-files
cat >.claude/settings.local.json <<'EOF'
{
  "permissions": {"allow": ["Bash(lh:*)"]},
  "hooks": {
    "PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "$CLAUDE_PROJECT_DIR/.localhub/hooks/check-deny.sh"}]}],
    "PermissionRequest": [{"hooks": [{"type": "command", "command": "$CLAUDE_PROJECT_DIR/.localhub/hooks/log-permission.sh"}]}],
    "Stop": [{"hooks": [{"type": "command", "command": "lh flush", "timeout": 3}]}]
  }
}
EOF
printf 'build/\n/.localhub/\n/CLAUDE.local.md\n/.claude/settings.local.json\n/.claude/commands/lh-*.md\n/.claude/commands/lh-*.md.lh-new\n/.lh-worktrees/\n' >>.git/info/exclude
git worktree add -q .lh-worktrees/issue-9-x -b feature/issue-9-x

ok "$lh" update --dry-run
has "move       .lh-worktrees/issue-9-x (to .localhub/worktrees/issue-9-x)"
exists .claude/commands/lh-review.md
exists .lh-worktrees/issue-9-x
contains .git/info/exclude "/.localhub/"

ok "$lh" update
has "remove     .claude/commands/lh-review.md"
has "remove     .claude/commands/lh-work.md"
has "remove     .claude/commands/lh-work.md.lh-new"
has "keep       .claude/commands/lh-issue.md (edited"
has "remove     .localhub/hooks/check-deny.sh"
has "edit       CLAUDE.local.md"
has "edit       .claude/settings.local.json"
has "lh claude install --global"
absent .claude/commands/lh-review.md
absent .claude/commands/lh-work.md
contains .claude/commands/lh-issue.md "issue"
absent .localhub/hooks
contains .localhub/permission.log "git push"
[ "$(cat CLAUDE.local.md)" = "# My notes" ] || fail "CLAUDE.local.md is: $(cat CLAUDE.local.md)"
absent CLAUDE.local.md.lh-new
if grep -qF '.localhub/hooks' .claude/settings.local.json; then fail "a hook of .localhub/hooks/ is left"; fi
contains .claude/settings.local.json "Bash(lh:*)"
contains .claude/settings.local.json "lh flush"
if grep -qE 'lh-review|check-deny|localhub' .localhub/installed-files; then fail "records of removed files are left"; fi
contains .localhub/installed-files ".claude/commands/lh-issue.md"
# The worktree moved, with git knowing.
absent .lh-worktrees
exists .localhub/worktrees/issue-9-x/a.txt
git worktree list >"$out"
has "/.localhub/worktrees/issue-9-x"
# Lines for files that are left stay in .git/info/exclude.
for line in build/ /CLAUDE.local.md /.claude/settings.local.json "/.claude/commands/lh-*.md"; do
    grep -qxF -- "$line" .git/info/exclude || fail ".git/info/exclude lost $line"
done
for line in /.localhub/ "/.claude/commands/lh-*.md.lh-new" /.lh-worktrees/; do
    if grep -qxF -- "$line" .git/info/exclude; then fail ".git/info/exclude still has $line"; fi
done
clean
ok "$lh" update
lacks "remove"
lacks "move"

# Settings with only the hooks of .localhub/hooks/ go.
new_repo legacy-settings
"$lh" init >/dev/null
mkdir -p .claude
printf '{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"$CLAUDE_PROJECT_DIR/.localhub/hooks/check-deny.sh"}]}]}}\n' >.claude/settings.local.json
ok "$lh" update
has "remove     .claude/settings.local.json"
absent .claude

cd "$back" || exit 1
