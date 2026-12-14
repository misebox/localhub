#!/bin/sh
# PermissionRequest hook: log permission prompts. `lh log-permission` writes the log.
# Without lh, nothing is logged; the prompt itself is not affected.

if command -v lh >/dev/null 2>&1; then
    exec lh log-permission
fi
cat >/dev/null
