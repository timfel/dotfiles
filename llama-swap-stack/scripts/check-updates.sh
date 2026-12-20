#!/usr/bin/env bash
# Read-only update checker for the llama-swap + gufo + Open WebUI stack.
# Never installs anything. Prints one line per component; exits 0 even on
# network hiccups (a failed check is logged, not fatal).
# Driven by update-check.timer (weekly) or by hand: ./scripts/check-updates.sh
set -uo pipefail

KIT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
gh_latest() {  # repo → latest release tag, empty on failure
  curl -fsSL --max-time 20 "https://api.github.com/repos/$1/releases/latest" \
    | sed -n 's/.*"tag_name": *"\([^"]*\)".*/\1/p' | head -1
}

updates=()

# Every probe runs under `timeout` — uv/notify-send can block on locks or a
# missing dbus session, and a weekly checker must never hang.
cur=$(timeout 15 ~/.local/bin/llama-swap -version 2>/dev/null | sed -n 's/^version: \(v[0-9]*\).*/\1/p')
new=$(gh_latest mostlygeek/llama-swap)
if [ -n "$cur" ] && [ -n "$new" ] && [ "$cur" != "$new" ]; then
  updates+=("llama-swap $cur -> $new   (rerun ./install.sh with the new LLAMA_SWAP_VERSION)")
elif [ -z "$cur" ] || [ -z "$new" ]; then updates+=("llama-swap: check failed (installed='$cur' latest='$new')"); fi

# gufo: kit binary (ICU sidecar on LD_LIBRARY_PATH) vs release tag
# highest version wins — a plain glob would pick the alphabetically-oldest dir
gufobin=$(ls -d "$KIT"/gufo-v*/gufo 2>/dev/null | sort -V | tail -1)
if [ -x "$gufobin" ]; then
  cur=$(LD_LIBRARY_PATH="${gufobin%/*}/icu76-lib" timeout 15 "$gufobin" --version 2>/dev/null \
        | sed -n 's/^gufo version \([0-9][0-9.]*\).*/\1/p' | head -1)
  new=$(gh_latest gufo-org/gufo | sed 's/^v//')
  if [ -n "$cur" ] && [ -n "$new" ] && [ "$cur" != "$new" ]; then
    updates+=("gufo $cur -> $new   (scripts/update-gufo.sh, then point config.yaml at the new dir)")
  elif [ -z "$cur" ] || [ -z "$new" ]; then updates+=("gufo: check failed (installed='$cur' latest='$new')"); fi
fi

# open-webui: uv tool venv vs PyPI (parse uv/PyPI — works even while the app
# itself is busy serving)
if command -v uv >/dev/null; then
  cur=$(timeout 15 uv tool list 2>/dev/null | sed -n 's/^open-webui v\([0-9.]*\).*/\1/p' | head -1)
  new=$(curl -fsSL --max-time 20 https://pypi.org/pypi/open-webui/json \
        | sed -n 's/.*"version": *"\([0-9][0-9.]*\)".*/\1/p' | head -1)
  if [ -n "$cur" ] && [ -n "$new" ] && [ "$cur" != "$new" ]; then
    updates+=("open-webui $cur -> $new   (uv tool upgrade open-webui && sudo systemctl restart open-webui)")
  elif [ -z "$cur" ] || [ -z "$new" ]; then updates+=("open-webui: check failed (installed='$cur' latest='$new')"); fi
fi

STATE_FILE="$HOME/.ai-stack-updates"
if [ ${#updates[@]} -eq 0 ]; then
  echo "stack up to date (checked $(date +%F))"
  echo "up to date ($(date +%F))" > "$STATE_FILE"
else
  echo "UPDATES AVAILABLE:"; printf '  %s\n' "${updates[@]}"
  printf '%s\n' "${updates[@]}" > "$STATE_FILE"
  # best-effort desktop ping; harmless no-op in a headless session
  timeout 5 notify-send -t 0 "AI stack updates" "$(printf '%s\n' "${updates[@]}")" 2>/dev/null || true
fi
exit 0
