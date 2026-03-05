#!/usr/bin/env bash
# PreToolUse フック: 破壊的コマンドをブロックする

input=$(cat)

tool_name=$(echo "$input" | jq -r '.tool_name // empty')
command=$(echo "$input" | jq -r '.tool_input.command // empty')

deny() {
    jq -n --arg reason "$1" '{
        hookSpecificOutput: {
            hookEventName: "PreToolUse",
            permissionDecision: "deny",
            permissionDecisionReason: $reason
        }
    }'
    exit 0
}

# Bash コマンドのチェック
if [ "$tool_name" = "Bash" ]; then
    case "$command" in
        # git 破壊系
        *"git reset --hard"*)  deny "git reset --hard は禁止" ;;
        *"git rebase"*)        deny "git rebase は禁止" ;;
        *"git merge"*)         deny "git merge は禁止" ;;
        *"git branch -D"*)     deny "git branch -D は禁止" ;;
        *"git commit --amend"*)deny "git commit --amend は禁止" ;;
        *"git push --force"*)  deny "git push --force は禁止" ;;
        *"git push -f"*)       deny "git push -f は禁止" ;;
        *"git clean -f"*)      deny "git clean -f は禁止" ;;
        *"git checkout -- "*)  deny "git checkout -- は禁止 (変更破棄)" ;;
        *"git restore ."*)     deny "git restore . は禁止 (変更破棄)" ;;
        # 権限
        *"chown "*)            deny "chown は禁止" ;;
        *"sudo "*)             deny "sudo は禁止" ;;
        # プロセス
        *"killall "*)          deny "killall は禁止" ;;
        *"pkill "*)            deny "pkill は禁止" ;;
    esac

    # chmod は +x のみ許可
    if echo "$command" | grep -qE '\bchmod\b' && ! echo "$command" | grep -qE '\bchmod\s+\+x\b'; then
        deny "chmod +x 以外の chmod は禁止"
    fi

    # パイプ先がシェル実行 (curl|sh, wget|bash 等)
    if echo "$command" | grep -qE '\|\s*(sh|bash|zsh)\b'; then
        deny "パイプ先のシェル実行は禁止"
    fi

    # rm -r / rm -rf は lh safe-rm を使うこと
    if echo "$command" | grep -qE '\brm\s+(-[a-zA-Z]*r|--recursive)'; then
        deny "rm -r は禁止 (lh safe-rm を使用してください)"
    fi
fi

exit 0
