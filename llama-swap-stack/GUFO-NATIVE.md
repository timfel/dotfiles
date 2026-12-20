> **Kit note:** this is background/troubleshooting from the original host install.
> The canonical setup guide is README.md in this folder; the gufo tree lives at
> `gufo-v0.41.0/` next to it. Old-router specifics below are historical.

# gufo, native on the host (Strix Halo / Fedora 44)

gufo is the open-source Strix Halo inference engine
([gufo-org/gufo](https://github.com/gufo-org/gufo)) — text, embeddings, speech,
image and video models behind one OpenAI-compatible (also Anthropic Messages and
llama-server) API, with kernels tuned for `gfx1151`. It is **also** a Lemonade
backend (`gufo:rocm`), but that one runs as a Podman container; this checkout is
the **host-native binary**, deliberately, so the container route stays unused.

Set up 2026-12-09 from release **v0.41.0**. Router entry: `flash-next-gufo` on
port **8885**.

## Why a `.deb`, when this is Fedora

GitHub releases attach only `gufo_<ver>-1_amd64.deb` and a Windows zip — no RPM
(the APT repo `apt.gufo.blog` is Debian 13 only). The package is a plain
relocatable payload:

| Package path | Here | What |
|---|---|---|
| `usr/bin/gufo` | `gufo` | 65 MB stripped PIE, fully dynamic, no embedded ROCm |
| `usr/lib/gufo/` | `lib/` | extension SDK, `libgufo_npu_xrt.so`, `xrt/lib` = **XRT 2.27.0 + xdna plugin** |
| `usr/share/{gufo,doc,licenses}` | `share/` | server data, licenses |
| `etc/ld.so.conf.d/gufo-rocm.conf` | (not installed) | points at `/opt/rocm/core-10.1/lib` |

That last file is the proof gufo is **not tied to Debian's ROCm layout** — it is
designed to reach an externally installed ROCm through the loader path. Fedora's
ROCm lives in `/usr/lib64`, which is already on that path, so nothing to rewrite.
`gufo-xrt.conf` (→ `/usr/lib/gufo/xrt/lib`) is reproduced in `run-gufo.sh` via
`LD_LIBRARY_PATH`/`XILINX_XRT` instead of writing to `/etc`.

### The one real blocker: ICU

`readelf -d gufo` needs `libicuuc.so.76` / `libicui18n.so.76`. **Fedora 44 ships
ICU 77**, and ICU sonames are genuine API breaks — symlinking 77 over 76 dies on
`undefined symbol: _ZTIN6icu_768ByteSinkE`. Fedora still builds the old ICU
(it is in the repos for other software), so it is extracted as a **local sidecar**
in `icu76-lib/` rather than dropping legacy libs into `/usr/lib64`.

Everything else resolves from the system: **ROCm 7.1.1** `libamdhip64.so.7`,
`librocblas.so.5`, `libhipblas.so.3`, `libhipblaslt.so.1` (in `/usr/lib64`), plus
`libwebp.so.7`, `libopus.so.0`, `libstdc++.so.6`, `libgomp.so.1`.

**`rocm-runtime 7.1.1` *is* AMD's ROCm 10.1 release line** (AMD renamed 10.1 →
7.1.x), so `gufo diagnose` reports `toolchain: PASS — rocmVersion: 10.1.0`. No
second ROCm needed, and the pinned toolchain matches. This is why the Nix route
(the other option, and upstream's CI toolchain: GCC 16.2 + ROCm 10.1 + the
`rocr-fixed-cwsr` queue-residency patch) was not needed.

## Install state

```
~/dotfiles/llama-swap-stack/gufo-v0.41.0/
  gufo                     v0.41.0 @ 06aea4c2a05a199eb053e10a14ec6ee4b858673f
  run-gufo.sh              launcher for hand runs (used by llama-swap config)
  lib/                     SDK + xrt/lib (XRT 2.27.0 + xdna plugin)
  icu76-lib/               ICU 76 sidecar (from Fedora libicu76-76.1-2.fc44 RPM)
  share/                   server data + licenses
  deb/                     original .deb + .sha256  (digest verified: OK)
  scripts/update-gufo.sh   release updater
  scripts/xrt-smi.sh       NPU CLI wrapper (xrt-smi is NOT in the .deb)
  scripts/libicu76-*.rpm + SHA256SUMS.local
```

Weights are **not** in this tree: `$GUFO_MODELS_DIR`, default
`~/.local/share/gufo/models` (`gufo model list` prints the store path).

### Download in progress (started 2026-12-09 14:40)

```bash
nohup env LD_LIBRARY_PATH=~/dotfiles/llama-swap-stack/gufo-v0.41.0/icu76-lib \
  ~/dotfiles/llama-swap-stack/gufo-v0.41.0/gufo model install flash-next-q4 --connections 16 \
  > ~/dotfiles/llama-swap-stack/gufo-flash-next-q4-download.log 2>&1 &
```

112.60 GB (weights `UD-Q4_K_XL` + DFlash2 drafter + mmproj) at ~28 MB/s over 16
connections → **~65 min**. Re-parented to PID 1 and SIGHUP-ignored, so it survives
this shell. Check: `tail -3 ~/dotfiles/llama-swap-stack/gufo-flash-next-q4-download.log` and
`pgrep -a gufo`. It resumes after interruption and reuses the shared HF cache.
**Finished 2026-12-09 15:43** (105 GiB on disk). `gufo model list` →
`flash-next-q4 … installed (weights, dflash, mmproj)`; shard-1 SHA256 matches the
gufomanifest (`acc44040…`), weights unpack under `UD-Q4_K_XL/` as 4 shards,
plus `Qwen3.8-Flash-Next-DFlash2-Q4_K_M.gguf` and `mmproj-BF16.gguf`.

> **CONFIG lesson:** do **not** hand-write the shard path. Pass `--model
> flash-next-q4`; gufo reads `installed.json`, resolves the first weight shard
> *and* attaches the DFlash2 drafter + mmproj automatically.

> **Do not hand-run `gufo serve` while a model is loaded** (a 112 GB load briefly fought the running 8882 model for
> RAM — see `NATHANW-SETUP.md`: *a manual run must not overlap a loaded model*).
> With ~105 GiB resident, the box has ~35-40 GiB available: **only one big model
> at a time, ever.** Test gufo through the router (which stops launchers first)
> after an idle restart, or stop the loaded model first.

Verified: `gufo --version`, `gufo diagnose` (**`[supported]`**: gpu gfx1151,
`gtt: GTT limit 109.7 GiB reaches RAM less 4 GiB` — the existing kernel params
are exactly what gufo asks for), `gufo model list` (14 providers),
`run-gufo.sh --help`. No model has been loaded yet.

Device access works **without** joining `video`/`render`: `/dev/kfd` and
`/dev/dri/renderD128` are `crw-rw-rw-` on this host. Add the groups only if that
is ever tightened.

## Memory / limits knobs (gufo-specific)

`gufo diagnose` reads these; the two kernel params in `/proc/cmdline` are already
correct.

### Locked memory — handled by `--ensure-service`

`LimitMEMLOCK` defaulted to `8388608` (8 MiB). gufo runs anyway, but GPU work can
stall for seconds while the kernel compacts movable pages. `--ensure-service` now
installs it in **both** places that matter, so no hand-written drop-in is needed:

| Where | What | Covers |
|---|---|---|
| generated unit | `LimitMEMLOCK=infinity` | every launcher the router starts |
| `/etc/security/limits.d/99-lemonade-router.conf` | `tim - memlock unlimited` | login shells / hand-run launchers |

The PAM half is needed because **systemd units ignore `limits.d/`** and PAM never
re-applies to an already running session — the two mechanisms are not redundant,
and the login-shell value needs a **fresh login** (`ulimit -l` → `unlimited`).
Both files are root-owned and only rewritten when they carry
`# Managed by lemonade_router.py --ensure-service`; an unrelated file at either
path is reported and left untouched, and writing through a symlink is refused.
Opt out with `CONFIG["service_memlock"] = False` (the unit line disappears on the
next regeneration; the `limits.d` file is deliberately left for review).

Apply it:

```bash
uv run ~/dotfiles/bin/lemonade_router.py --ensure-service   # needs a TTY for sudo
sudo systemctl restart lemonade-router.service              # when idle
ulimit -l                                                   # after a fresh login
```

Verify against the **engine**, not the shell — this is what actually matters:

```bash
grep -i locked /proc/$(pgrep -o gufo)/limits          # Max locked memory unlimited
grep -i locked /proc/$(pgrep -o llama-server)/limits
```

Lemonade's own daemon is out of scope (the router never edits other services). If
its native/container backends should benefit too, use a drop-in so the RPM's unit
stays pristine, in a separate maintenance window:

```bash
sudo mkdir -p /etc/systemd/system/lemond.service.d
printf '[Service]\nLimitMEMLOCK=infinity\n' | sudo tee /etc/systemd/system/lemond.service.d/memlock.conf
sudo systemctl daemon-reload
```

### Reasoning parity with nathanw (client side)

`pi-lemonade-link` derives capabilities from the labels the router advertises
(`index.ts:1087`: `reasoning: labels.includes("reasoning")`), and the CONFIG
labels are `chat/tool-calling/code/agent` — so the auto-discovered
`lemonade-strixhalo/flash-next-gufo` entry exposes **no thinking at all**
(`PI_REASONING_LEVEL=off`). Full control lives in `~/.pi/agent/models.json`
under the `local` provider, exactly like the nathanw/halobox entries:

```json
{
  "id": "flash-next-gufo",
  "reasoning": true,
  "input": ["text", "image"],
  "contextWindow": 262144,
  "maxTokens": 32768,
  "thinkingLevelMap": { "off": "none", "low": "low", "medium": "medium",
                        "xhigh": "xhigh", "minimal": null, "high": null, "max": null },
  "samplingParams": { "reasoning_budget_tokens": 8192 },
  "compat": { "thinkingFormat": "openai" }
}
```

- **`thinkingFormat: "openai"`, not nathanw's `"chat-template"`.** gufo takes
  `reasoning_effort` **top level**. Its `chat_template_kwargs.reasoning_effort`
  is undocumented — it answers 200, but so does `nonsense_field_xyz`, so a 200
  proves nothing about actually honoring a field.
- **Budget is per request here**; nathanw caps it server-side with
  `--reasoning-budget 8192`. Measured on this host: `reasoning_budget_tokens`
  200 → exactly 200 reasoning tokens, 1200 → exactly 1200, and
  `reasoning_effort: "none"` → **0**. So 8192 matches nathanw. For a hard
  server-side cap too, add `"--reasoning-budget", "8192"` to the CONFIG command.
- The level map mirrors nathanw 1:1 so selectable levels behave identically. gufo
  genuinely supports `minimal`/`high`/`max` as well, so widening it is safe once
  a like-for-like comparison is no longer needed. **Keep one effort constant per
  conversation** — effort is part of the prompt, so changing it re-processes the
  whole history (watch `cache_n` / `cached_tokens`).
- `preserve_thinking` needs no client setting: gufo keeps earlier reasoning for
  Flash-Next by default (`--preserve-thinking` is a server flag).
- Two catalog entries now point at the same engine — **pick the `local/` one**
  for reasoning control; `lemonade-strixhalo/flash-next-gufo` has none. Adding
  `reasoning`/`vision` to CONFIG `metadata.labels` would fix the discovered entry
  too, but needs another restart and still cannot carry effort/budget mapping.
- models.json is read at pi startup → restart pi (`pi --continue`) to load it.

Sizing rules for a fair A/B against `qwen3.8-flash-next-nathanw`:
gufo defaults to `--context 0` = model native (262144) and an **automatic RAM
cache = half of free RAM, capped at 32 GiB**, with a 4 GiB host reserve
(`--cache-ram-reserve-bytes`); the nathanw launcher pins `-b 8192 -ub 2048`,
q8_0 KV at ctx 262144 and `-ngl 999`. Cache behaviour is reported per response
as `timings.cache_n`. Speculation is `--speculative dflash2|mtp` (gufo sets draft
length itself; `--draft-tokens`/`--draft-policy` are accepted and ignored).
`gufo` has no auth and binds 127.0.0.1 by default — keep `--host` local and let
the router own the LAN-facing port.

## Update

```bash
~/dotfiles/llama-swap-stack/gufo-v0.41.0/scripts/update-gufo.sh          # newest release
~/dotfiles/llama-swap-stack/gufo-v0.41.0/scripts/update-gufo.sh v0.40.0  # or pin a tag
```

Latest tag from the GitHub API → download `gufo_<ver>-1_amd64.deb` + `.sha256` →
**verify digest** → extract into a **new** `~/dotfiles/llama-swap-stack/gufo-v<ver>/` → carry
`icu76-lib` and `run-gufo.sh` forward → keep the old directory for rollback →
print the CONFIG follow-up. Never touches weights. After a bump, re-resolve the
pinned files:

```bash
~/dotfiles/llama-swap-stack/gufo-v<new>/gufo model list --json
~/dotfiles/llama-swap-stack/gufo-v<new>/gufo model update   # move to what the new extensions pin
```

Releases: `https://github.com/gufo-org/gufo/releases` · feed
`https://github.com/gufo-org/gufo/releases.atom`. Versioning is SemVer
(pre-1.0: patch = fixes/speed, minor = features **and** breaking changes); docs
per release on [gufo.blog/docs](https://gufo.blog/docs).

Nix alternative, if upstream's exact toolchain is ever wanted:
`nix profile install 'github:gufo-org/gufo#release'` with the Cachix
substituter `https://gufo.cachix.org` (key
`gufo.cachix.org-1:rfZe3n4lHINgyoACKzs5EthIZmBNvEyCCtufUpth0PE=`); Fedora also
ships `nix` 2.35 in dnf (needs SELinux care around `nix-daemon.socket`).

## NPU (`amdxdna`) status — and whether `flash-next` needs it

**Short answer: no.** NPU is optional here and currently disabled on purpose.

1. Nothing to install: `amdxdna` **ships in Fedora's kernel**
   (`kernel-modules-…/kernel/drivers/accel/amdxdna.ko.xz`), is loaded, and its
   alias matches the device (`1022:17f0`). Firmware is present
   (`/usr/lib/firmware/amdnpu/{1502_00,17f0_10,17f0_11}`, linux-firmware
   20261019). gufo's userspace XRT also ships in this bundle.
2. It fails to bind because the cmdline has **`amd_iommu=off`**:
   `aie2_init: Running without IOMMU not supported` →
   `amdxdna_probe: Hardware init failed, ret -22` → no `/dev/accel/accel0`.
   To enable: `sudo grubby --update-kernel=ALL --remove-args=amd_iommu
   --args="amd_iommu=on iommu=pt"` + reboot, then
   `echo on | sudo tee /sys/class/accel/accel0/device/power/control`
   (runtime suspend costs ~110 ms on the first request; resets each boot).
3. **Do not expect big-model gains.** The only Linux NPU paths that work today
   are small/embedding-class models (gufo `--npu`: EmbeddingGemma 2, Qwen3-Reranker,
   ASR). Lemonade's `flm:npu`, `ryzenai-llm:npu` and `whispercpp:npu` all report
   *Requires Windows*. gufo additionally warns that heavy GPU+NPU concurrency can
   hang Strix Halo until a power cycle
   ([amd/xdna-driver#1605](https://github.com/amd/xdna-driver/issues/1605)) — and
   Flash-Next is exactly the heavy-GPU workload (the engram/PLE table lives
   CPU-mapped and the GPU does the math). Enabling IOMMU for that trade is not
   obviously worth it, and it is a whole-host change (IOMMU groups, reset,
   possibly device passthrough behaviour).
4. Consequence for the A/B: keep `--npu` **off** for `flash-next-gufo`; consider
   NPU later, separately, for `gufo serve embedding|rerank` where the load is
   light and the hang risk is remote.

### Arg-construction test (run after ANY edit to run-gufo.sh)

`gufo` rejects unknown flags, so the launcher must turn the router's
`--alias <id>` into `--served-model-name <id>`. A `--alias` handler that dropped
the flag but never captured its value shipped a server under gufo's default name
while clients asked for `flash-next-gufo` → **404 model_not_found on every
request** (2026-12-09, fixed with an index-based loop). Verify without touching
the GPU:

```bash
mkdir -p /tmp/fakegufo && cp ~/dotfiles/llama-swap-stack/gufo-v0.41.0/run-gufo.sh /tmp/fakegufo/
printf '#!/bin/sh\necho FAKED ARGS: "$@"\n' > /tmp/fakegufo/gufo && chmod +x /tmp/fakegufo/gufo
/tmp/fakegufo/run-gufo.sh --model flash-next-q4 --host 127.0.0.1 --port 8885 --alias flash-next-gufo
# expect: serve llm --model flash-next-q4 --host 127.0.0.1 --port 8885 --served-model-name flash-next-gufo
```

The launcher is read fresh on every model start, so launcher-only fixes need no
router restart and no ~/.local re-sync — they land on the next switch to the
model. CONFIG/`command` changes are different: those go to the installed copy
plus a restart when idle.

## Launch flags & A/B parity

`--model flash-next-q4` auto-resolves the shards **and** auto-discovers
`mmproj-BF16.gguf` beside them, but it does **not** enable speculation: without it
the load logs `speculative=off` and the engine loses unfairly to nathanw's
`--spec-type draft-mtp,ngram-mod`. So the CONFIG entry passes gufo's documented
recommended form explicitly:

```bash
--model flash-next-q4 --speculative dflash2 \
  --dflash-model ~/.local/share/gufo/models/flash-next-q4/Qwen3.8-Flash-Next-DFlash2-Q4_K_M.gguf
```

Per the [model page](https://github.com/gufo-org/gufo/blob/main/docs/models/qwen3.8-flash-next.md):
DFlash2 (a 7-token drafter reading the target's hidden states) beats the model's
own MTP head by 5% (1 greedy user), 11% (default sampling) and 10-22% (4-8 users);
MTP stays ~4% ahead on follow-up turns that rework earlier answers, and it needs
`--component mtp` (2.6 GB, not installed by default). Memory: DFlash2 adds a flat
62 MiB/session; KV is ~27.5 KiB/token with MTP at full context.

**Parity gaps still open vs `qwen3.8-flash-next-nathanw`** (deliberate for now —
gufo pins its own presets):

| | nathanw | gufo |
|---|---|---|
| context / KV | 262144, q8_0 K+V | 262144 native, gufo-managed |
| draft | `draft-mtp,ngram-mod`, n_max 6 | dflash2 (block of 7) |
| thinking | deepseek format, budget 8192 | on, `xhigh` effort, budget unlimited |
| sampling | T 1.0 / top-p .95 / top-k 20 / min-p 0 | same defaults, gufo preset |

Measured here at **~120k context**: cold prefill 1,670 tok/s, decode ~60 tok/s
(KV bandwidth dominates at that length — compare engines at matched context),
DFlash2 acceptance 57-64%, prompt reuse 99.6% on follow-up turns. Upstream
reference: prefill ~1,801 tok/s, decode up to ~117 tok/s single-user, ~246 tok/s
aggregate at 8 users.

### Which change needs which restart

| Changed | Action |
|---|---|
| `run-gufo.sh` only | **nothing** — re-read on every model start |
| CONFIG `command`/ports/metadata | copy source → `~/.local/share/lemonade-router/`, then `sudo systemctl restart lemonade-router.service` (when idle) |
| unit / `service_memlock` / service env | `uv run ~/dotfiles/bin/lemonade_router.py --ensure-service` (also re-copies the script, so it covers the row above), then restart |
| a new gufo release | `scripts/update-gufo.sh`, then the CONFIG row above |

The restart stops the currently loaded custom launcher, so it also kills the
model an agent session is talking through — move that session first.

## Router integration

`~/dotfiles/bin/lemonade_router.py` → `CONFIG["models"]["flash-next-gufo"]`,
port 8885, `api_prefix /v1`, `health_path /health`. The launcher translates the

Applied 2026-12-09 and **synced to the running service** by copying the source
over `~/.local/share/lemonade-router/lemonade_router.py` (previous copy kept as
`.bak-<ts>`), verified with `--check-config` → *5 custom model(s)*. The service
was **not** restarted — port 8882 is busy generating, so the entry takes effect
on the next idle `sudo systemctl restart lemonade-router.service`.
router's `--alias` into gufo's `--served-model-name` and execs
`gufo serve llm` in the router's process group (no `setsid`, no daemonizing),
which is what the router's cleanup expects. Remember the router runs from the
**installed copy** — see below.

## Files that must stay in sync

| Path | Role |
|---|---|
| `~/dotfiles/bin/lemonade_router.py` | canonical source (git) |
| `~/.local/share/lemonade-router/lemonade_router.py` | what the service runs |
| `~/.local/state/lemonade-router/` | router state + launcher logs |
| `~/.config/lemonade-router/service.env` | service env (incl. `LEMONADE_API_KEY`) |
