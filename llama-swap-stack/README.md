# llama-swap + gufo + Open WebUI — Strix Halo stack kit

One-stop shop to stand up a local AI stack on an AMD Strix Halo machine
(Ryzen AI MAX + Radeon 8060S / gfx1151):

> **Moved 2026-12-20:** this stack now lives in the dotfiles repo at
> `~/dotfiles/llama-swap-stack`. `~/StrixSetup/llama-swap-stack` is a symlink
> to it, so old paths, configs and installed systemd units keep working.

| Layer | Component | Port |
|---|---|---|
| Chat UI | **Open WebUI** | 3000 |
| Model swap / single endpoint | **llama-swap** | 8080 |
| Inference engine | **gufo** (host-native) | internal `${PORT}`, loopback only |

## The two modes

| | **assistant** (default) | **coding** (profile) |
|---|---|---|
| Loaded together | `chat` = Inkling 2 Mini (18.6 GB, vision) + `audio-input` = Qwen3-ASR (5 GB) + `voice-output` = Qwen3-TTS (4.5 GB) + `image-gen` = Qwen-Image 2.1 (33 GB) — ~61 GB total | `flash-next-gufo` = Qwen3.8 Flash-Next **alone** (~105 GB) |
| Experience | OWUI chat + voice in + voice out + image generation in one session | Max coding performance; OWUI chat transparently served by flash-next; the media models answer 404 instead of evicting the big model |
| Enter | startup / `profile: null` | `curl -X PUT localhost:8080/api/profiles/active -d '{"name":"coding"}'` (also in the `/ui`) |

How it works (all llama-swap features, no glue code): the **matrix router**
lists the allowed concurrent combinations (`assistant: ink & asr & tts & img`,
`coding: fn`) — requesting anything else evicts what doesn't belong. The
client-facing names ARE the model IDs (`chat`, `audio-input`, `voice-output`,
`image-gen` — IDs, not aliases: only IDs appear in `v1/models`, and
llama-swap forwards the requested name unchanged to gufo, so
`--served-model-name` must match the ID). The `coding` **profile** simply
*replaces* the `chat` ID with `flash-next-gufo` and disables the media IDs
with `~`. Agents in coding mode can also skip profiles entirely and request
`flash-next-gufo` directly.

llama-swap is one Go binary + one YAML: it listens on one OpenAI-compatible
port, starts the right engine per requested model, and hot-swaps between them.
gufo is the Strix Halo inference engine (text, embeddings, speech, image,
video behind OpenAI/Anthropic/llama-server APIs) — it speaks the llama-server
routes llama-swap relies on (`/ready`, `/health`, `/props`; see
<https://gufo.blog/docs/0.41.0/server#llama-swap>).

**Memory rule: only one big model at a time.** llama-swap's default swap
semantics (stop old, then start new) enforce this natively.

## Kit contents

```
llama-swap-stack/
  README.md              this guide
  install.sh             one-shot installer (binaries, units, optionally weights)
  config.yaml            llama-swap config: 4 gufo models, matrix + coding profile
  llama-swap.service     systemd unit (install.sh renders paths/user/secret for you)
  open-webui.service     systemd unit
  gufo-v0.41.0/          complete host-native gufo install (portable):
    gufo                   v0.41.0 binary
    run-gufo.sh            launcher (sets ICU/extension/XRT env, execs `gufo serve llm`)
    icu76-lib/             ICU 76 sidecar (release needs 76; Fedora ≥44 ships 77)
    lib/                   extension SDK + XRT 2.27 (+ xdna NPU plugin)
    share/                 server data + licenses
    deb/                   original .deb + .sha256 (offline reinstall)
    scripts/update-gufo.sh release updater (extracts into a NEW gufo-v<ver>/ here)
  update-check.service   user-level timer: weekly read-only version check
  update-check.timer
  scripts/check-updates.sh   the checker itself (also runnable by hand)
  GUFO-NATIVE.md         background/troubleshooting from the original install
```

Weights are **not** in the kit (105 GiB): `gufo model install` downloads them
into `~/.local/share/gufo/models` on each machine (§4).

## 0. Host prerequisites (Fedora 44 shown; any recent Linux works)

- **ROCm userland**: `sudo dnf install rocm-runtime hip-runtime-amd rocblas hipblaslt`
  (gufo resolves `libamdhip64/librocblas/libhipblas*/libwebp/libopus` from the
  system; `rocm-runtime 7.1.1` = AMD's ROCm 10.1 line, which is what gufo
  v0.41.0 pins).
- **Kernel params for big-model unified memory** (this host's values, 128 GiB):

  ```bash
  sudo grubby --update-kernel=ALL --args="amdgpu.gttsize=126976 ttm.pages_limit=32505856"
  ```

  Halve both for a 64 GiB machine. Reboot, then §3's `gufo diagnose` must
  report `gpu: supported` and a `gtt` limit of (RAM − 4 GiB).
- **Device access**: `/dev/kfd` + `/dev/dri/renderD128` must be writable
  (default `crw-rw-rw-` on this distro; otherwise add the user to the
  `render`/`video` groups).
- **`uv`** (for Open WebUI only): <https://docs.astral.sh/uv/>.

## 1. gufo

Nothing to build — the kit **is** the install. Copy this folder to the new
machine, e.g.:

```bash
sudo mkdir -p /opt/strix && sudo cp -a llama-swap-stack /opt/strix/   # or $HOME anywhere
```

If you put it somewhere other than `~/dotfiles/llama-swap-stack`, update the
paths in `config.yaml` (2 lines) — that's all.

To bump gufo later (keeps old version for rollback):

```bash
gufo-v0.41.0/scripts/update-gufo.sh            # newest release → gufo-v<new>/ beside this one
gufo-v0.41.0/scripts/update-gufo.sh v0.40.0    # or pin a tag
# then point config.yaml's cmd at the new directory
```

Rebuilding from scratch instead of using the shipped tree: releases attach only
a `.deb` (`apt.gufo.blog` is Debian-only) — download `gufo_<ver>-1_amd64.deb`
from <https://github.com/gufo-org/gufo/releases>, verify the `.sha256`, extract
`usr/bin/gufo` → `gufo`, `usr/lib/gufo/` → `lib/`, `usr/share/gufo/` →
`share/`, and extract ICU 76 (`libicu76` RPM on Fedora) into `icu76-lib/`.
`deb/` + `scripts/libicu76-*.rpm` in the kit make even that work offline.
Full rationale: GUFO-NATIVE.md.

## 2. llama-swap

One binary, no dependencies. Releases:
<https://github.com/mostlygeek/llama-swap/releases> (v280 at time of writing —
check for newer).

```bash
VER=280
curl -fL -o /tmp/llama-swap.tar.gz \
  "https://github.com/mostlygeek/llama-swap/releases/download/v${VER}/llama-swap_${VER}_linux_amd64.tar.gz"
tar -tzf /tmp/llama-swap.tar.gz          # inspect before extracting
mkdir -p ~/.local/bin
tar -xzf /tmp/llama-swap.tar.gz -C ~/.local/bin llama-swap
rm /tmp/llama-swap.tar.gz
llama-swap -version
```

`config.yaml` in this folder defines the models. The flash-next entry:
`run-gufo.sh` + `--model flash-next-q4` (resolves weights + DFlash2 drafter +
mmproj from gufo's `installed.json` — **never hand-write shard paths**),
`checkEndpoint: /ready`, a 15 min health-check timeout for the 105 GiB load,
and `ttlDuration: 7200` to unload after 2 h idle.

gufo has **no auth**; llama-swap is the only thing facing the LAN (gufo always
binds `127.0.0.1` here). Add an `apiKeys` entry if the endpoint ever leaves a
trusted network.

## 3. Model weights (per machine)

Five stores feed the config (~174 GB total; resumable downloads, or
`./install.sh --models`):

```bash
export LD_LIBRARY_PATH=$PWD/gufo-v0.41.0/icu76-lib
./gufo-v0.41.0/gufo diagnose                    # must say [supported]
./gufo-v0.41.0/gufo model install flash-next-q4    --connections 16  # 112.6 GB
./gufo-v0.41.0/gufo model install inkling-2-mini   --connections 16  #  18.6 GB
./gufo-v0.41.0/gufo model install qwen3-asr        --connections 16  #   4.7 GB
./gufo-v0.41.0/gufo model install qwen3-tts        --connections 16  #   4.5 GB
./gufo-v0.41.0/gufo model install qwen-image-2.1   --connections 16  #  33.1 GB
./gufo-v0.41.0/gufo model list                    # → installed
```
```

Assistant mode fits alongside itself (~61 GB); flash-next needs the machine to
itself (~105 GB of the 109.7 GiB GTT budget). Don't run two installs while a
model is loaded.

## 4. Open WebUI

pip route via `uv` (no Docker; Docker `ghcr.io/open-webui/open-webui:main`
works equally well if you prefer containers). Requires Python ≥3.11,<3.13, so
pin 3.12 explicitly if your default python is newer:

```bash
uv tool install --python 3.12 open-webui
open-webui --help
```

Docs: <https://docs.openwebui.com/getting-started/quick-start/> ·
releases: <https://github.com/open-webui/open-webui/releases>. It talks to
llama-swap through the OpenAI endpoint set in the unit file
(`OPENAI_API_BASE_URL=http://127.0.0.1:8080/v1`). The first account created in
the browser becomes admin.

## 5. Install as system services

### Automated (recommended)

```bash
./install.sh              # llama-swap + Open WebUI binaries, render + install units, start
./install.sh --models     # also pull the ~188 GB of weights (§3)
./install.sh --no-start   # install without starting (e.g. weights first)
```

`install.sh` renders the units for **the current user and kit location**
(rewrites `/home/tim`, `User=`/`Group=`, generates the `WEBUI_SECRET_KEY` once
into `.webui-secret`), runs `gufo diagnose` as a preflight, and is idempotent.

### Manual

Adjust `User`/`Group`/`HOME`/paths in the two unit files for your machine, then:

```bash
sudo cp llama-swap.service open-webui.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now llama-swap.service open-webui.service
```

What the units do: run as your user (`SupplementaryGroups=render video`,
`LimitMEMLOCK=infinity` — gufo needs both), bind llama-swap on
`0.0.0.0:8080` and Open WebUI on `0.0.0.0:3000`, restart on failure. gufo's
exit-code-75 (`device_lost` after a GPU reset) is covered by
`Restart=on-failure`.

**SELinux on Fedora (why the ExecStarts point at `/usr/local/bin`):**
systemd's initial exec happens *before* the `SELinuxContext=` domain
transition and is denied on home-labelled files — a direct `ExecStart` into
`~/.local/bin` fails with `status=203/EXEC Permission denied`. `install.sh`
therefore copies the llama-swap binary to `/usr/local/bin`, creates the
`strix-open-webui` launcher there, and relabels `~/.local/share/uv` to
`cache_home_t` — the one home type the service domain can exec (the same
pattern the old `lemonade-router-uv` used). If a unit ever fails with 203,
re-run `./install.sh`; check labels with `ls -Z <path>` and test with
`runcon system_u:system_r:unconfined_service_t:s0 <cmd> --version`.

Verify:

```bash
curl -s localhost:8080/health            # llama-swap: OK
curl -s localhost:8080/running           # {} until something loads
curl -sI localhost:3000                  # 200 after ~30 s first start
journalctl -u llama-swap -f              # watch a model load (15 min budget)
```

## 6. Clients

- **Open WebUI:** `http://<host>:3000`. OWUI wires the three media roles as
  **three separate OpenAI-style connections**, and the unit already sets all
  of them to llama-swap (verified against the OWUI docs):

  | Role | Settings tab | Engine | Endpoint | Model |
  |---|---|---|---|---|
  | Chat | Connections → OpenAI | — | `http://127.0.0.1:8080/v1` | pick `chat` |
  | Voice input | Audio → STT | `openai` | same | `audio-input` |
  | Voice output | Audio → TTS | `openai` | same | `voice-output` |
  | Image generation | Images | `openai` | same | `image-gen` |

  (`AUDIO_STT_*`, `TTS_*`, `IMAGE_*` engine/base-url/model triples, plus
  `OPENAI_API_FILTER_LIST` hides the media models from the chat dropdown.)
  Endpoints line up end-to-end: OWUI posts `/audio/transcriptions`,
  `/audio/speech` and `/images/generations` → llama-swap routes by model name
  → `gufo serve asr` / `tts` / `image`. Still flip **Enable** once in Admin
  Settings → Audio and → Images (env sets the values, not the enable
  switches). **Web research & code**: OWUI's Pyodide code interpreter is
  built in (runs in the browser; needs the browser to reach cdn.jsdelivr.net).
  Web search needs `OFFLINE_MODE=false` in the unit (it currently blocks HF +
  version-check traffic by design), one admin Settings → Web toggle, a search
  provider (DDGS works but rate-limits; SearXNG is the self-hosted choice),
  and a one-time HF embedding download to rank results.
  TTS **voice**: the unit ships `VOICE=alloy` as a placeholder —
  once qwen3-tts is installed, pick a real voice from that model's
  `/v1/audio/voices` (visible in llama-swap's `/ui` while loaded) and set it
  in Admin Settings → Audio.
- **Coding agents:** in coding mode everything named `chat` or
  `flash-next-gufo` is flash-next; from another machine (or without switching
  profiles globally) request `flash-next-gufo` directly — the matrix will
  evict the trio for it.
- **pi / coding agents:** point the local provider at
  `http://<host>:8080/v1`. Reasoning controls are per-request and pass through
  untouched (`reasoning_effort`, `reasoning_budget_tokens`; keep one effort per
  conversation — changing it re-processes the whole prompt).
- **Anything OpenAI- or Anthropic-compatible** works on 8080
  (`/v1/chat/completions`, `/v1/responses`, `/v1/messages`, `/v1/embeddings`
  once an embedding model is added to the config).

## Operations quick sheet

| Task | Command |
|---|---|
| Stack status (running + boot-enabled?) | `systemctl status llama-swap open-webui` · `systemctl is-enabled llama-swap open-webui` |
| Start / stop / restart | `sudo systemctl start\|stop\|restart llama-swap open-webui` (stopping llama-swap also stops the loaded gufo — it's in its process group) |
| Enable/disable at boot (keep running state) | `sudo systemctl enable\|disable llama-swap open-webui` |
| What's loaded now | `curl -s localhost:8080/running` |
| Unload everything (free RAM) | `curl -s -X POST localhost:8080/api/models/unload` |
| llama-swap web UI (logs, playground) | `http://<host>:8080/ui` |
| Engine logs | per-model stream in `/ui`, or `journalctl -u llama-swap` |
| Open WebUI logs | `journalctl -u open-webui -f` |
| Switch mode | `curl -X PUT localhost:8080/api/profiles/active -d '{"name":"coding"}'` / `'{"name":null}'` (assistant) |
| Active profile | `curl -s localhost:8080/api/profiles` |
| Add a model | new entry in `config.yaml`; llama-swap hot-reloads it (`-watch-config` for auto, restart otherwise). New model? Add it to a matrix set and, if clients should see it stably, an alias/profile pin too |
| Bump llama-swap | new release tarball → replace binary → `sudo systemctl restart llama-swap` |
| Bump gufo | `gufo-v0.41.0/scripts/update-gufo.sh` → point `config.yaml` at new dir |
| Bump open-webui | `uv tool upgrade open-webui` → `sudo systemctl restart open-webui` |
| GPU stall → auto-restart | built in: gufo exits 75, `Restart=on-failure` catches it |

## 7. Staying current

Manual bumps (each is safe to do one at a time; nothing auto-installs):

| Component | Procedure |
|---|---|
| llama-swap | `./install.sh --upgrade` (queries the latest [release](https://github.com/mostlygeek/llama-swap/releases), replaces `~/.local/bin` **and** the `/usr/local/bin` copy, restarts only if the version actually changed). Models keep their config across versions. |
| Open WebUI | `./install.sh --upgrade` (runs `uv tool upgrade open-webui`, restarts only on version change), or standalone: `uv tool upgrade open-webui && sudo systemctl restart open-webui`. Chats/users/settings live in `DATA_DIR` either way. |
| gufo | `gufo-v0.41.0/scripts/update-gufo.sh` → extracts beside the current dir, carries `icu76-lib` + `run-gufo.sh` forward, keeps the old dir for rollback → edit the path in `config.yaml` (hot-reloaded; restart service if not using `-watch-config`) → optionally `gufo model update` to follow new pins. A loaded model keeps running on the old binary until it swaps. |


### Weekly check (notifies, never installs)

A systemd **user** timer runs `scripts/check-updates.sh` (GitHub API + PyPI,
compare-only) Mondays ~09:30. Where the answer goes:

1. journal: `journalctl --user -u update-check`
2. `~/.ai-stack-updates` — one line per available update + the exact bump
   command, or `up to date (date)`. Agents/guidelines can be pointed at this
   file if you want sessions to notice.
3. desktop notification (`notify-send`) when you're logged in

Enable (user-level, no sudo except lingering so it also runs without a login):

```bash
cp update-check.service update-check.timer ~/.config/systemd/user/
systemctl --user daemon-reload
systemctl --user enable --now update-check.timer
sudo loginctl enable-linger $USER          # timer survives logout/boot
systemctl --user list-timers update-check* # next run
./scripts/check-updates.sh                 # test run by hand
```
| gufo troubleshooting | GUFO-NATIVE.md (diagnose, memlock, NPU/IOMMU status) |
