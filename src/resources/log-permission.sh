#!/usr/bin/env bash
# PermissionRequest フック: 必要な allow パターンをログに記録する

input=$(cat)

tool_name=$(echo "$input" | jq -r '.tool_name // empty')
command=$(echo "$input" | jq -r '.tool_input.command // empty')

log_file="${CLAUDE_PROJECT_DIR:-.}/.localhub/hooks/permission.log"

if [ "$tool_name" = "Bash" ] && [ -n "$command" ]; then
    prefix=$(echo "$command" | awk '{print $1}')
    echo "$(date +%Y-%m-%dT%H:%M:%S) Bash(${prefix}:*) | ${command}" >> "$log_file"
else
    echo "$(date +%Y-%m-%dT%H:%M:%S) ${tool_name} | (no command)" >> "$log_file"
fi

exit 0
