#!/bin/bash
# Lightweight safety net for --dangerously-skip-permissions mode.
# Exit 0 = allow, Exit 2 = block (with reason on stderr).

INPUT=$(cat)
COMMAND=$(echo "$INPUT" | jq -r '.tool_input.command // empty')

[ -z "$COMMAND" ] && exit 0

# --- Blocked patterns (case-insensitive where it matters) ---

# Destructive filesystem
if echo "$COMMAND" | grep -qE 'rm\s+(-[a-zA-Z]*r[a-zA-Z]*f|--force\s+--recursive|-[a-zA-Z]*f[a-zA-Z]*r)\s+(/|~|\$HOME|\.\.)'; then
  echo "BLOCKED: recursive force-remove on sensitive path" >&2
  exit 2
fi

# Privilege escalation
if echo "$COMMAND" | grep -qE '^\s*sudo\s'; then
  echo "BLOCKED: sudo" >&2
  exit 2
fi

# Pipe-to-shell (curl/wget piped into bash/sh/zsh)
if echo "$COMMAND" | grep -qE '(curl|wget)\s.*\|\s*(ba)?sh'; then
  echo "BLOCKED: pipe-to-shell pattern" >&2
  exit 2
fi

# Fork bomb
if echo "$COMMAND" | grep -qF ':(){ :|:&};'; then
  echo "BLOCKED: fork bomb" >&2
  exit 2
fi

# dd targeting disks
if echo "$COMMAND" | grep -qE 'dd\s+.*of=/dev/'; then
  echo "BLOCKED: dd write to device" >&2
  exit 2
fi

# chmod 777 on broad paths
if echo "$COMMAND" | grep -qE 'chmod\s+(-R\s+)?777\s+/'; then
  echo "BLOCKED: chmod 777 on absolute path" >&2
  exit 2
fi

exit 0
