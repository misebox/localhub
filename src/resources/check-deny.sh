#!/bin/sh
# PreToolUse hook: deny destructive Bash commands. `lh check-deny` does the check.
# Without lh, nothing can be checked, so the command is denied.

if command -v lh >/dev/null 2>&1; then
    exec lh check-deny
fi

cat >/dev/null
printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"lh が PATH にないため check-deny で確認できない"}}'
