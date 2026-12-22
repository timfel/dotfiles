#!/usr/bin/env bash
# One-shot installer for the llama-swap + gufo + Open WebUI stack.
# Run as the user who should own the services, from this folder:
#   ./install.sh            # install binaries + services
#   ./install.sh --models   # also download the ~242 GB of gufo weights
#   ./install.sh --upgrade  # newest llama-swap + Open WebUI (gufo: manual,
#                           #   see scripts/update-gufo.sh — model pins matter)
#   ./install.sh --no-start # everything except enable --now
# Idempotent: safe to re-run (units are re-rendered; existing binaries updated).
# Requires: curl, systemd host, uv (https://docs.astral.sh/uv/), sudo.
set -euo pipefail

KIT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
LLAMA_SWAP_VERSION=284                     # bump with releases at your pace
GUFO_DIR="$KIT/gufo-v0.44.0"
ME="$(id -un)"; MYHOME="$HOME"
GET_MODELS=0 START=1 UPGRADE=0
RESTART_LLAMA=0 RESTART_OWUI=0
for a in "$@"; do case "$a" in
  --models) GET_MODELS=1 ;;
  --upgrade) UPGRADE=1 ;;
  --no-start) START=0 ;;
  *) echo "unknown option: $a" >&2; exit 1 ;;
esac; done

say() { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }

# --- preflight -------------------------------------------------------------
say "Preflight"
[ -x "$GUFO_DIR/gufo" ] || { echo "missing $GUFO_DIR — copy the kit first" >&2; exit 1; }
command -v curl >/dev/null || { echo "curl required" >&2; exit 1; }
command -v uv >/dev/null || { echo "uv required: https://docs.astral.sh/uv/" >&2; exit 1; }
sudo -v
LD_LIBRARY_PATH="$GUFO_DIR/icu76-lib" "$GUFO_DIR/gufo" diagnose || {
  echo "gufo diagnose failed — check ROCm + kernel params (README §0)" >&2; exit 1; }

# --- llama-swap -------------------------------------------------------------
say "llama-swap v$LLAMA_SWAP_VERSION → ~/.local/bin"
mkdir -p "$HOME/.local/bin"
ver_before=$(llama-swap -version 2>/dev/null | head -1 | tr -dc 0-9)
if [ "$UPGRADE" = 1 ]; then
  LLAMA_SWAP_VERSION=$(curl -fsSL --max-time 20 \
    https://api.github.com/repos/mostlygeek/llama-swap/releases/latest \
    | sed -n 's/.*"tag_name": *"v\([0-9]*\)".*/\1/p')
  echo "llama-swap latest release: v$LLAMA_SWAP_VERSION"
fi
if [ "$ver_before" != "$LLAMA_SWAP_VERSION" ]; then
  curl -fL -o /tmp/llama-swap.tgz \
    "https://github.com/mostlygeek/llama-swap/releases/download/v${LLAMA_SWAP_VERSION}/llama-swap_${LLAMA_SWAP_VERSION}_linux_amd64.tar.gz"
  tar -xzf /tmp/llama-swap.tgz -C "$HOME/.local/bin" llama-swap
  rm /tmp/llama-swap.tgz
fi
llama-swap -version

# --- Open WebUI --------------------------------------------------------------
say "Open WebUI (uv tool, python 3.12)"
uv tool install --python 3.12 open-webui    # no-op when already installed
uv tool list | grep '^open-webui' || { echo "open-webui tool missing after install" >&2; exit 1; }
owui_ver() { uv tool list 2>/dev/null | sed -n 's/^open-webui v\([0-9.]*\).*/\1/p' | head -1; }
ver_owui_before=$(owui_ver)
if [ "$UPGRADE" = 1 ]; then uv tool upgrade open-webui; fi

# OWUI's default RAG embedding model, fetched once into ~/.cache/huggingface
# (the OFFLINE_MODE unit can then load it without ever going online)
EMBD="$HOME/.cache/huggingface/hub/models--sentence-transformers--all-MiniLM-L6-v2"
if [ ! -d "$EMBD" ]; then
  say "Open WebUI embedding model (one-time, ~90 MB)"
  "$HOME/.local/share/uv/tools/open-webui/bin/python" -c \
    'from huggingface_hub import snapshot_download as d; d("sentence-transformers/all-MiniLM-L6-v2")' \
    || echo "embedding download failed (offline?) — chat is unaffected, RAG will retry"
fi

# --- weights (optional) ------------------------------------------------------
if [ "$GET_MODELS" = 1 ]; then
  say "gufo model weights (~242 GB total, resumable)"
  export LD_LIBRARY_PATH="$GUFO_DIR/icu76-lib" GUFO_EXTENSION_PATH="$GUFO_DIR/lib"
  for m in flash-next-q4 inkling-2-mini nemochonk-nano-95b-a7b-q4 qwen3-asr qwen3-tts qwen-image-2.1; do
    "$GUFO_DIR/gufo" model install "$m" --connections 16
  done
  "$GUFO_DIR/gufo" model list
fi

# --- SELinux: system-labelled launchers ---------------------------------------
# systemd's INITIAL exec runs before the SELinuxContext= transition and must
# target a system-labelled binary — exec'ing ~/.local/bin (gconf_home_t here)
# dies with status=203/EXEC "Permission denied". Once inside
# unconfined_service_t, home files may be exec'd only if labelled cache_home_t
# (~/.cache) or user_home_t; ~/.local is data_home_t = denied (all verified
# with runcon(1) on this host). Same pattern as /usr/local/bin/lemonade-router-uv.
say "system launchers (/usr/local/bin) + venv relabel"
sudo install -m 0755 "$HOME/.local/bin/llama-swap" /usr/local/bin/llama-swap
sudo semanage fcontext -a -t cache_home_t "$HOME/\.local/share/uv(/.*)?" 2>/dev/null || \
  sudo semanage fcontext -m -t cache_home_t "$HOME/\.local/share/uv(/.*)?"
sudo restorecon -R "$HOME/.local/share/uv"
sudo tee /usr/local/bin/strix-open-webui >/dev/null <<EOF
#!/bin/bash
# starter launcher — Open WebUI venv lives under \$HOME (kit README §5)
exec $MYHOME/.local/share/uv/tools/open-webui/bin/open-webui "\$@"
EOF
sudo chmod 0755 /usr/local/bin/strix-open-webui
mkdir -p "$HOME/.local/share/open-webui"   # OWUI WorkingDirectory/DATA_DIR

# --- systemd ------------------------------------------------------------------
say "systemd units (rendered for $ME @ $MYHOME)"
SECRET_FILE="$KIT/.webui-secret"
[ -f "$SECRET_FILE" ] || (umask 077 && openssl rand -hex 32 > "$SECRET_FILE")
render() {  # $1 = unit name; rewrite kit paths/user, inject the OWUI secret
  sed -e "s|/home/tim|$MYHOME|g" \
      -e "s|^User=tim$|User=$ME|" -e "s|^Group=tim$|Group=$(id -gn)|" \
      -e "s|<generated>|$(cat "$SECRET_FILE")|" "$KIT/$1" \
    | sudo tee "/etc/systemd/system/$1" >/dev/null
}
render llama-swap.service
render open-webui.service
sudo systemctl daemon-reload
if [ "$START" = 1 ]; then
  # give an old stack up to 3 min to release :8080 (big-model unload is slow)
  for i in $(seq 1 90); do
    ss -tln 'sport = :8080' 2>/dev/null | grep -q ':8080' || break
    echo "waiting for :8080 to be released… ($i)"; sleep 2
  done
  sudo systemctl reset-failed llama-swap.service 2>/dev/null || true
  sudo systemctl enable --now llama-swap.service open-webui.service
  # --upgrade: restart only what actually changed (a restart unloads models)
  if [ "$ver_before" != "$LLAMA_SWAP_VERSION" ] && [ -n "$ver_before" ]; then
    echo "llama-swap $ver_before -> v$LLAMA_SWAP_VERSION: restarting"; RESTART_LLAMA=1
  fi
  if [ "$(owui_ver)" != "$ver_owui_before" ] && [ -n "$ver_owui_before" ]; then
    echo "open-webui $ver_owui_before -> $(owui_ver): restarting"; RESTART_OWUI=1
  fi
  if [ "$RESTART_LLAMA" = 1 ]; then sudo systemctl restart llama-swap.service; fi
  if [ "$RESTART_OWUI" = 1 ]; then sudo systemctl restart open-webui.service; fi
  sleep 3
  curl -s localhost:8080/health && echo " <- llama-swap" || \
    echo "llama-swap not answering yet: journalctl -u llama-swap -n 30"
  echo "Open WebUI: http://$HOSTNAME:3000 (first account = admin). Now finish"
  echo "Admin Settings → Audio / Images per README §6."
else
  sudo systemctl enable llama-swap.service open-webui.service
  echo "Not started (--no-start). Later: sudo systemctl start llama-swap open-webui"
fi
