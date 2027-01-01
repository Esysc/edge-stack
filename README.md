# edge-stack

One repo, one `run.sh`, for the local AI stacks on a host:

| Stack | What is exposed | Auth |
|---|---|---|
| `colibri` | chat UI + OpenAI/Anthropic API (`/v1`) | UI: password + TOTP (caddy-security) · API: Bearer `COLI_API_KEY` |
| `unsloth` | Unsloth Studio | its Caddy portal (imported from `unsloth-stack`) |
| `strata` | local OpenAI-compatible inference API (`/strata/v1`) | Bearer `STRATA_API_KEY` (enforced by Strata; Caddy requires a Bearer on `/strata/v1`) |
| `bmoe` | BigMoeOnEdge MoE server: UI at `/`, OpenAI/Anthropic API at `/v1` | UI: password + TOTP · API: Bearer / `X-Api-Key` `BMOE_API_KEY` |

`colibri`, `unsloth` and `bmoe` are mutually exclusive public edges (all Caddy
stacks use `network_mode: host` on `:80/:443`, and colibri/unsloth want `:8000`).
`strata` is a local backend process (default `127.0.0.1:10001`) managed by
`run.sh` and proxied through the active colibri Caddy at
`https://<COLIBRI_HOST>/strata/v1` (no extra Caddy/ports). Starting any public
stack stops the others; `up bmoe` also stops a running Strata so only one model
backend holds memory.

```
                     :80/:443 (only one public edge at a time)
                               |
              +----------------+----------------+
              |                |                |
        colibri Caddy     unsloth Caddy     bmoe-caddy
        / UI + /v1 API    / Studio          / UI, /api, /v1
        /strata/v1,ui
              |                |                |
        colibri :8790      Studio :8000     bmoe-server :8766
        gateway :8000
        strata  :10001

        All app backends bind loopback; Caddy is the only public listener.
```

## Stack comparison

| | `colibri` | `unsloth` | `strata` | `bmoe` |
|---|---|---|---|---|
| **Role** | Chat UI + local gateway | Unsloth Studio | Local inference API | BigMoeOnEdge MoE inference server + web UI |
| **Public UI** | `/` (MFA portal) | `/` (its Caddy portal) | `/strata/ui/` (shared MFA portal) | `/` (MFA portal) |
| **Public API** | `/v1` — OpenAI + Anthropic | Studio routes (`/api`, `/v1`, `/openai`, `/chat/completions` as configured) | `/strata/v1` — OpenAI-compatible | `/v1` — OpenAI + Anthropic; `/api` — UI backend |
| **UI auth** | Password + TOTP (caddy-security), trusted LAN bypass | Its Caddy portal | Password + TOTP via shared colibri portal, LAN bypass | Password + TOTP via shared `bmoe-caddy` portal, LAN bypass |
| **API auth** | Bearer `COLI_API_KEY` (validated by gateway) | Caddy portal policy | Bearer `STRATA_API_KEY` (validated by Strata; Caddy requires a Bearer) | Bearer or `X-Api-Key` `BMOE_API_KEY` (validated by BMOE) |
| **Edge container** | `colibri-caddy` | `caddy-proxy` | Reuses `colibri-caddy` proxy only | `bmoe-caddy` |
| **Loopback backend** | UI `127.0.0.1:8790`, gateway `127.0.0.1:8000` | Studio `127.0.0.1:8000` | Strata `127.0.0.1:10001` | `bmoe-server` `127.0.0.1:8766` |
| **Config / data** | `stacks/colibri/.env`; colibri's configured model folder | `stacks/unsloth/.env`; imported stack dir | `stacks/strata/.env`; Strata's configured model folder | `stacks/bmoe/.env`; `BMOE_DATA_DIR` (put it on a fast SSD) |
| **Updates** | Manual / external CLI | Official installer on `up unsloth` | Signed Strata feed on `up strata`; `update strata` | Official signed release installer on `up bmoe`; `update bmoe` |
| **Switching** | Stops unsloth + bmoe on `up colibri` | Stops colibri + bmoe on `up unsloth` | Uses colibri Caddy; `up strata` stops unsloth/bmoe edges; stopped by `up bmoe` | `up bmoe` stops colibri/unsloth/strata; starting others stops `bmoe-caddy` |

### Best stack for the task

| Task | Best fit | Why / notes |
|---|---|---|
| Everyday chat in a browser with MFA | **colibri** | Simple chat UI + gateway; good when the model fits in RAM/VRAM. Use **bmoe** if you want a huge streaming MoE or its model/plan/metrics UI. |
| Coding agent in an IDE (OpenCode, OpenChamber, Cline, Continue) | **strata** | Local OpenAI API with ready-made coding presets and a light UI. Use **bmoe** for OpenAI **and** Anthropic APIs, huge MoE models or >131k context, accepting slower first-token prefill. |
| Claude Code / Anthropic Messages clients | **bmoe** | Explicit OpenAI + Anthropic `/v1/messages` support, plus `X-Api-Key`; **colibri** also exposes an Anthropic-compatible gateway. |
| Run a MoE model larger than RAM | **bmoe** | Purpose-built expert streaming from flash, planner/Wizard, expert cache and model management. **strata** can also spill to SSD with its presets. |
| Long-context agent session (200k+) | **bmoe** | Use a model whose training context supports the target (check its model card / `n_ctx_train`); prefill is slow on streamed models, so compact or start fresh sessions. |
| Fast local API using a model that fits memory | **colibri** or **strata** | No expert-streaming overhead; `colibri` for its gateway/MFA edge, `strata` for its local API and UI. |
| Fine-tuning / LoRA / dataset work | **unsloth** | Unsloth Studio is for GPU training/experimentation, not public edge serving. Needs a supported GPU and enough VRAM for the job. |
| Model planning, benchmarking, metrics, built-in agent tools | **bmoe** | Wizard/Plan screen, live metrics, model download manager, workspace agent and scheduled tasks. |
| Minimal CPU-only setup | **bmoe** or **strata** | Both avoid a GPU requirement; `bmoe` for smaller/streaming MoE, `strata` for CPU-friendly presets. Avoid `unsloth` for CPU-only work. |
| One protected public entry point | **colibri**, **unsloth**, or **bmoe** | Each public stack brings its own Caddy + MFA portal; **strata** is exposed through the colibri Caddy `/strata/*` lanes. Only one public edge runs at a time. |

### Best stack for the hardware

| Hardware / constraint | Best fit | Notes |
|---|---|---|
| **CPU only, limited RAM** | **strata** or **bmoe** (small models) | Keep models small; avoid loading a model larger than RAM whole. Both can stream experts, but RAM is still needed for dense weights and cache. Check each project's public hardware docs for memory requirements. |
| **CPU only, enough RAM for dense weights + fast NVMe** | **bmoe** (MoE streaming) or **strata** (SSD presets) | Set `BMOE_DATA_DIR` to a fast local SSD path. Expect low tokens/s; `bmoe` is tuned for experts beyond RAM. |
| **NVIDIA GPU (limited VRAM)** | **bmoe** via Vulkan (optional CUDA pack) | Vulkan works out of the box and speeds prompt/prefill and some layers; streamed experts stay on CPU. CUDA pack from Settings → Graphics and updates is optional. Use **strata** for faster small presets. |
| **NVIDIA GPU (large VRAM)** | **bmoe** (CUDA pack, larger cache/layers) or **unsloth** for training | More VRAM lets BMOE hold layers/device cache and speeds decode; `unsloth` can handle larger LoRA/fine-tuning jobs. **colibri**/`strata` also benefit if the whole model fits. |
| **AMD GPU** | **bmoe** | Vulkan works; optional HIP/ROCm pack is available from the release/UI on supported Linux builds. Check `strata`/`unsloth` GPU support for your card separately. |
| **Large RAM workstation** | **colibri** / **strata** for fitted models; **bmoe** for models still beyond RAM | With enough RAM many models no longer need streaming; use `bmoe` for frontier-size MoE or very long context. |
| **Slow disk / HDD** | **colibri** or **strata** with fitted models | Avoid huge MoE expert streaming: `bmoe` reads experts during decode and needs fast NVMe/flash. |
| **Need training/fine-tuning** | **unsloth** | GPU/CUDA-oriented; not for serving behind the public edge. |

Use each upstream project's public documentation for exact hardware/VRAM/backend requirements — for example BigMoeOnEdge's `docs/hardware-planning.md` and `docs/backends.md` at <https://github.com/Helldez/BigMoeOnEdge/tree/main/docs>, Strata's preset documentation, and Unsloth's requirements. The rows above are only routing guidance between the stacks.

## Layout

```
edge-stack/
├── run.sh                    # the switch: colibri/unsloth/strata/bmoe, interactive or --yes
├── edge.conf.example         # optional path/endpoint overrides
├── stacks/colibri/
│   ├── Dockerfile            # Caddy + caddy-security (greenpau)
│   ├── Caddyfile             # MFA UI + Bearer API on /v1 and /strata/v1
│   ├── docker-compose.yml
│   ├── entrypoint.sh         # first-boot admin + wait for colibri
│   ├── .env.example
│   ├── run.sh                # stack-local lifecycle
│   └── systemd/colibri-caddy.service
├── stacks/unsloth/           # imported from the old unsloth-stack repo
│   ├── Dockerfile            # Caddy + caddy-security + your portal
│   ├── Caddyfile             # DOMAIN / STUDIO_HOST portal
│   ├── docker-compose.yml
│   ├── entrypoint.sh         # first-boot admin + logo fetch
│   ├── run.sh                # starts/stops Caddy and Unsloth Studio
│   └── systemd/
├── stacks/strata/
│   └── .env.example          # STRATA_API_KEY + listen/preset (real .env is gitignored)
├── stacks/bmoe/
│   ├── Caddyfile             # default BMOE paths: / UI + /api, /v1 Bearer API
│   ├── docker-compose.yml    # reuses colibri-caddy image + shared portal identity
│   └── .env.example          # BMOE_API_KEY + data dir + model/server settings
├── shared/
│   └── caddy_users/          # users.json + MFA, shared by all Caddy stacks (gitignored)
├── scripts/init-colibri-env.sh
└── clients/                  # opencode, Continue, Cline/Roo, curl
```

All stacks live in this repo (`stacks/colibri`, `stacks/unsloth`,
`stacks/strata` and `stacks/bmoe`). The unsloth files and their Caddy state were
imported from the old `unsloth-stack` checkout. Set `UNSLOTH_DIR` in
`edge.conf` only if you keep a copy elsewhere.

**One identity for all.** The Caddy containers mount the same
`shared/caddy_users` and use the same `JWT_SECRET`, so one password and one TOTP
enrolment work for colibri, unsloth and bmoe. Switching stacks keeps the portal
session; you log in once. `init-colibri-env.sh` reuses unsloth's secret and
bootstrap admin when it creates the colibri `.env`.

## Prerequisites

1. Docker + compose, and ports 80/443 forwarded to the host.
2. One DNS name: `COLIBRI_HOST` — the same apex unsloth already uses, e.g.
   `example.com` — pointing at this host's public IP. No subdomains
   and no second DDNS name are needed.
3. The app CLIs on the host:
   - **colibri** must already be installed; `COLI_LAUNCHER` in `edge.conf`
     points at it. `edge-stack` never installs or updates colibri.
   - **unsloth** is installed/upgraded by the official installer on every
     `./run.sh up unsloth`, so starts pick up the latest CLI. Set
     `UNSLOTH_AUTO_UPDATE=0` in `stacks/unsloth/.env` to manage it yourself.
   - **strata** must already be installed (`STRATA_BIN`); `up strata` checks
     Strata's signed update feed and applies engine updates automatically.
   - **bmoe** (`bmoe-server` / `bmoe-cli`) is installed or updated by
     BigMoeOnEdge's official installer/feed on `./run.sh up bmoe` (set
     `BMOE_AUTO_UPDATE=0` in `stacks/bmoe/.env` to manage it yourself). The
     CLI archive is small; CUDA/ROCm backend packs and models are downloaded
     separately from the UI (Settings › Graphics and updates / Models).
4. colibri listening on **loopback** with a key:
   ```bash
   ./start-here.sh --host 127.0.0.1    # from the colibri checkout
   ```
   The UI reads `:8790`, the gateway `:8000`. Keep `COLI_API_KEY` set
   (`~/.config/colibri/api-key` is the source used here).
5. `firewalld`: allow 80/443 only. Remove any permanent WAN allow for
   `8000/tcp`/`8790/tcp` — the public entry point is Caddy now.

## First setup

```bash
cd /path/to/edge-stack
./scripts/init-colibri-env.sh          # public host, admin password, JWT secret
./run.sh up colibri --yes              # stops the other stacks, builds + starts Caddy
./run.sh status
```

Then open `https://<COLIBRI_HOST>/`:

1. Sign in with `ADMIN_USERNAME` / `ADMIN_PASSWORD` from
   `stacks/colibri/.env`.
2. Enrol TOTP when the portal asks (scan the QR with any authenticator).
3. After the first login you can delete `ADMIN_PASSWORD` from `.env`; the
   user lives bcrypt-hashed in `shared/caddy_users/users.json`.

The API is on the same host, under `/v1`. A request that presents a Bearer
token skips the portal lane; the gateway validates the token:

```bash
curl https://<COLIBRI_HOST>/v1/models \
  -H "Authorization: Bearer $(cat ~/.config/colibri/api-key)"
```

A `/v1` request **without** a Bearer (the browser's own calls) goes through the
MFA session instead; no unauthenticated `/v1` is handed to the gateway.

Because the apex is shared across the stacks, only one Caddy runs at a time:
when colibri is up the host serves colibri, when unsloth is up it serves
Studio, when bmoe is up it serves BigMoeOnEdge.

## Strata (local inference API)

Strata is a local OpenAI-compatible server. `./run.sh up strata` starts it
bound to loopback with the pinned key and also brings up the **colibri Caddy
proxy only** (no colibri gateway/UI), so the public `/strata/v1` lane works
without a second command. Bearer is required; Strata validates its own key.
Caddy is the only process on `:80`/`:443`.

```bash
cd /path/to/edge-stack
cp stacks/strata/.env.example stacks/strata/.env
# edit stacks/strata/.env: set STRATA_API_KEY (keep secret), preset/port as needed
chmod 600 stacks/strata/.env

./run.sh up strata --yes     # starts Strata + colibri Caddy (proxy only)
./run.sh status
```

Smoke test:

```bash
curl https://<COLIBRI_HOST>/strata/v1/models \
  -H "Authorization: Bearer $STRATA_API_KEY"
```

Strata's browser UI (chat and Monitor tab) is proxied at
`https://<COLIBRI_HOST>/strata/ui/`. It is behind the same MFA portal as the
colibri UI (trusted LANs bypass it). Enter `STRATA_API_KEY` in the page's
**API key** field — it is kept in that browser only — so the page can read
`/metrics`, settings and the chat API through the same prefixed paths. The
standalone `/api-monitor` page is not part of this route; use the Monitor tab.

`./run.sh down strata` stops Strata but leaves the colibri Caddy running (it
still serves the colibri and `/strata/*` lanes when their app is up); `./run.sh
down all` stops everything. To stop only the public proxy, use
`./run.sh down colibri --no-app`. Set
`STRATA_AUTO_EDGE=0` in `stacks/strata/.env` (or pass `--no-edge` once) if you
want `up strata` to leave Caddy alone. Strata is started in its `local` access
mode on loopback — do not expose port 10001 publicly. A non-loopback
`STRATA_HOST_ADDR` is passed as Strata's `address` access mode with an explicit
`--listen`. Tuning is **not** skipped: the launcher passes no `--tune` unless
`STRATA_TUNE` is set, so the chosen preset's own setting applies (`IQ1_M 128K`
requests `thorough`, which can take hours on a fresh start). Set
`STRATA_TUNE=quick` or `STRATA_TUNE=skip` only if you deliberately want a
shorter start.

### Automatic updates

`./run.sh up strata` checks Strata's **signed update feed** before starting. If
a newer engine is offered, Strata downloads it, test-starts it, and switches
only after that test succeeds; a model that is already loaded is stopped and
started again with the same settings. A feed failure only warns — the installed
engine still starts.

```bash
./run.sh update strata --check   # report what the feed would change (read-only)
./run.sh update strata           # check and apply now (a loaded model restarts)
./run.sh up strata --no-update   # start the installed version once
```

Set `STRATA_AUTO_UPDATE=0` in `stacks/strata/.env` to disable the check on
every start. `STRATA_UPDATE_WAIT` (default `300`) bounds how long Strata waits
for a serving model to stop; `STRATA_UPDATE_FEED` can override the feed URL or
folder. Unlike unsloth, there is no remote shell installer involved — the
update is Strata's own verified engine switch.

## BigMoeOnEdge (streaming MoE server)

BigMoeOnEdge runs MoE models larger than RAM by caching hot experts in memory
and streaming the rest from flash, so its data/models folder must live on fast
storage. Set `BMOE_DATA_DIR` in `stacks/bmoe/.env` to a folder on a fast SSD
(the upstream default is `~/.local/share/bigmoeonedge`, which may be on a
slower home disk). Examples below use `/path/to/bmoe` as a placeholder for
your chosen data folder. It starts `bmoe-server` on loopback
(`127.0.0.1:8766`), with
`--api-key-file`, `--models-only` and `--autoload`, and brings up its own
`bmoe-caddy` edge.

The public URLs use BMOE's **default paths, no prefix**:

- `https://<COLIBRI_HOST>/` — BMOE web UI (MFA portal; trusted LAN bypass).
  Enter `BMOE_API_KEY` in the page's API-key prompt; it stays in that browser.
- `https://<COLIBRI_HOST>/api/...` — the UI's backend API, key-gated like
  `/v1` (`Authorization: Bearer $BMOE_API_KEY` or `X-Api-Key`; bypasses the
  portal so BMOE's bearer reaches the server unchanged).
- `https://<COLIBRI_HOST>/v1/...` — OpenAI + Anthropic-compatible API,
  requiring `Authorization: Bearer $BMOE_API_KEY` or `X-Api-Key`.

```bash
cd /path/to/edge-stack
cp stacks/bmoe/.env.example stacks/bmoe/.env
# edit stacks/bmoe/.env: set BMOE_API_KEY (keep secret), BMOE_DATA_DIR=/path/to/bmoe,
# optional BMOE_MODEL/BMOE_CONTEXT or extra args
chmod 600 stacks/bmoe/.env

./run.sh up bmoe --yes     # stops colibri/unsloth/strata, starts BMOE + bmoe-caddy
./run.sh status
```

`up bmoe` installs/updates the official CLI when needed and checks the signed
release feed, so the first run downloads the CLI (~24 MB). Set
`BMOE_AUTO_UPDATE=0` to skip start-up updates; `./run.sh update bmoe --check`
reports installed vs latest, and `./run.sh update bmoe` applies the official
installer. Model downloads, CUDA/ROCm backend packs and settings live in
`BMOE_DATA_DIR`, not in this repo.

The API key is random, stored in `stacks/bmoe/.env`, and written mode-600 to
the `BMOE_API_KEY_FILE` path (default `<BMOE_DATA_DIR>/api-key`, e.g.
`/path/to/bmoe/api-key`) for the server (`--api-key-file`). Retrieve it locally
and smoke-test:

```bash
cat /path/to/bmoe/api-key
curl https://<COLIBRI_HOST>/v1/models \
  -H "Authorization: Bearer $(cat /path/to/bmoe/api-key)"
```

### Models, context and GPU

- **Models** live under `BMOE_DATA_DIR/models` by default; download or pick them on
  the BMOE **Models** page. Use `BMOE_MODEL=/path/model.gguf` to force one at
  launch, or `BMOE_EXTRA_ARGS="--scan-dir /path/to/models"` to list existing
  folders in place (existing Strata, colibri, or Hugging Face cache folders
  can be added this way).
- **Context** is set with `BMOE_CONTEXT` (passed as `-c` to `bmoe-server`).
  The upstream server default is only 16384 tokens, which is too small for
  agents. The example uses 32768; set it to what the loaded model supports
  (up to the loaded model's training context; verify with `/api/info` →
  `model.n_ctx`). Changing it in `stacks/bmoe/.env` requires restarting BMOE
  (`./run.sh down bmoe && ./run.sh up bmoe --yes`). In the UI, open **Settings
  → Engine → Generation → Context** (or go directly to
  `https://<COLIBRI_HOST>/#/settings/ctx-size`), choose **Custom** for values
  above 131072, then click **Reload** to reload the model. A larger context
  reserves more RAM (KV/indexer cache) and shrinks the expert cache, so decode
  can slow down.
- **GPU**: Linux CLI archives ship Vulkan, which works with NVIDIA out of the
  box (Settings → **Graphics and updates** shows Vulkan/CPU in use). The
  optional NVIDIA CUDA pack (~1 GB) is installed from that same page; BMOE
  still keeps streamed experts on the CPU because the model is much larger
  than VRAM.

### Clients

`clients/opencode.jsonc` includes a `bmoe` provider (`bmoe/local`) using the
public `https://YOUR-HOST/v1` endpoint and `BMOE_API_KEY`. For same-host
OpenCode/OpenChamber, `http://127.0.0.1:8766/v1` with
`"apiKey": "{file:/path/to/bmoe/api-key}"` works without Caddy/MFA. OpenChamber
runs its own managed OpenCode server; it reads the global
`~/.config/opencode/opencode.json` live. Old, large sessions can spend minutes
prefilling tens of thousands of tokens on a large streaming model — start a
new conversation (or check `GET /slots` on BMOE) if the first response seems
stuck.

Smoke-test path/security notes:

- `bmoe-caddy` reuses the colibri Caddy image and shared portal users/JWT
  secret; do not run it together with `colibri-caddy`, `caddy-proxy` or Strata's
  colibri edge. `./run.sh up bmoe` stops them first; starting colibri, unsloth
  or strata stops `bmoe-caddy` (and `up strata` stops the bmoe server too).
- BMOE's server treats requests from the local reverse proxy as loopback, so
  its "local only" routes (agent workspaces/shell, model deletion, backend
  pack/update installs) are reachable by anyone who has both the portal/LAN
  access and `BMOE_API_KEY`. Keep the key private; use `--chat-only` in
  `BMOE_EXTRA_ARGS` if you want the UI without agent file/shell tools.
- `bmoe-server` only answers loopback `Host` values, so the bmoe Caddyfile
  rewrites `Host` (and the UI `Origin`) to the loopback upstream. The server is
  launched with `--allow-origin https://<COLIBRI_HOST>` and
  `http://<COLIBRI_HOST>` for same-origin browser writes.

## The switch

```bash
./run.sh                     # interactive: 1) colibri, 2) unsloth, 3) strata, 4) bmoe, q) quit
./run.sh up colibri          # switch (stops the other public stacks)
./run.sh up unsloth          # switch back (stops colibri/bmoe)
./run.sh up strata           # start Strata + public Caddy edge (no colibri app)
./run.sh up bmoe             # start BigMoeOnEdge + default-path Caddy edge
./run.sh down colibri        # stop only this stack's proxy + app
./run.sh down strata
./run.sh down bmoe
./run.sh down all
./run.sh update strata       # check/apply Strata updates in place
./run.sh update strata --check
./run.sh update bmoe         # reinstall/update the BigMoeOnEdge CLI tools
./run.sh update bmoe --check # compare installed vs signed-feed version
./run.sh status
./run.sh logs colibri
./run.sh logs strata
./run.sh logs bmoe
```

Non-interactive (cron, systemd, scripts):

```bash
./run.sh up colibri --yes          # --yes = never prompt; stack required
./run.sh up unsloth --no-input
EDGE_STACK=colibri ./run.sh up --yes
./run.sh down all --yes
```

`--no-app` manages only the Caddy proxy and leaves the colibri gateway /
Unsloth Studio / bmoe server alone. `--edge` / `--no-edge` force or skip the
Caddy proxy that `up strata` normally starts (default: `STRATA_AUTO_EDGE=1`).
`--update` / `--no-update` force or skip the update check for one invocation
(defaults set by `STRATA_AUTO_UPDATE` / `BMOE_AUTO_UPDATE`).

## Clients

Replace `YOUR-HOST` in the examples with your `COLIBRI_HOST`. The API base is
always `https://YOUR-HOST/v1` — the same host as the UI, just the `/v1` path.

- **opencode** (`~/.config/opencode/opencode.jsonc`): copy
  `clients/opencode.jsonc`; export `COLIBRI_API_KEY` (and `BMOE_API_KEY` for
  the included `bmoe/local` provider). The colibri model is
  `colibri/qwen4-35b-a3b-colibri`; switch providers with `/models`.
- **VS Code / Continue**: copy `clients/continue.yaml`, store
  `COLIBRI_API_KEY` as a Continue secret.
- **VS Code / Cline or Roo Code**: `clients/cline.md` (OpenAI Compatible,
  base URL, key, model id).
- **SDKs / aider**: `clients/openai.env.example` (includes a BMOE example).
- Smoke tests: `clients/curl-example.sh` (colibri) and
  `clients/bmoe-curl-example.sh` (BigMoeOnEdge).

Vendor agents run in Node (extension host), not a browser, so the Bearer API
has no CORS involvement. The same `/v1` URL works when BigMoeOnEdge is up:
use `BMOE_API_KEY` (or `{file:/path/to/bmoe/api-key}` in OpenCode) and the model id
reported by `https://YOUR-HOST/v1/models`; BMOE answers with its loaded model
regardless of the requested model name, so `bmoe/local` is the static OpenCode
model id (Anthropic-style `X-Api-Key` clients work too).

## Security model

- **UI**: Caddy terminates TLS, caddy-security portal enforces password + TOTP,
  trusted LANs skip the portal. After auth, Caddy rewrites `Host`/`Origin` to
  loopback because colibri's DNS-rebinding guard and its page-only routes only
  accept a loopback origin. It strips `Authorization` so the UI's own
  loopback session injection supplies `COLI_API_KEY` to the gateway.
- **API**: `/v1` is fail-closed at the edge. Only a request that presents a
  Bearer token takes the no-portal API lane; the gateway validates
  `COLI_API_KEY`. A `/v1` request without a Bearer (the browser) falls through
  the MFA/LAN routes. Caddy proxies the API lane through the UI process without
  stripping `Authorization`, so the agent's token reaches the gateway as-is,
  and the browser session path still gets the key injected by the UI. Treat the
  key as a credential; rotate it if leaked.
- **BMOE edge**: `bmoe-caddy` serves BMOE's default paths (`/` UI behind
  MFA/LAN; `/api` UI backend and `/v1` API both key-gated by `Bearer` /
  `X-Api-Key`). BMOE receives a loopback `Host` from Caddy and validates
  `BMOE_API_KEY` itself. Because the proxy collapses remote clients to loopback,
  BMOE's local-only routes are not additionally peer-restricted at the edge;
  protect and rotate `BMOE_API_KEY`. Keep `bmoe-server` bound to
  `127.0.0.1:8766`; never expose its port.
- **Only Caddy is public.** The colibri gateway/UI, Unsloth Studio, Strata
  (`127.0.0.1:10001`) and `bmoe-server` (`127.0.0.1:8766`) bind loopback;
  Caddy is the only process on `:80/:443`, and trusted LANs reach the apps
  through Caddy's LAN bypass, not by hitting their ports directly.
- **Never** expose `8000`/`8790` directly. They should bind `127.0.0.1`.
- Optional hardening: add a `remote_ip` allowlist to the `@api_bearer` route, or
  a second Caddy `basic_auth` for clients that can send both Basic and Bearer.

## Operations

```bash
# proxy logs
./run.sh logs colibri
# stack-local commands
cd stacks/colibri && ./run.sh validate      # caddy validate inside the image
# rebuild after editing Caddyfile
./run.sh up colibri --yes
# rotate the API key: regenerate, restart colibri, update agent configs
openssl rand -hex 32 > ~/.config/colibri/api-key
cd /path/to/colibri && ./c/coli stop && ./start-here.sh --host 127.0.0.1
# reset the shared portal identity (users + enrolled MFA for all Caddy stacks)
./run.sh down all
sudo rm -rf shared/caddy_users
./run.sh up colibri --yes      # bootstraps from stacks/colibri/.env
```

`stacks/colibri/systemd/colibri-caddy.service` is provided if you want the
Caddy stack to survive reboots; do not enable it together with another public
stack's Caddy unit. BMOE's data/models/backend packs/logs live under
`BMOE_DATA_DIR`, not `stacks/bmoe`; back up that folder if you
want to keep downloaded models and settings. `stacks/bmoe/.env` is gitignored
like the other stack env files.

To rotate the BMOE key, edit `BMOE_API_KEY` in `stacks/bmoe/.env` and restart
BMOE; `run.sh` rewrites `BMOE_API_KEY_FILE` on start. Existing OpenCode
browsers/sessions using the public endpoint need the new key; file-based
`{file:/path/to/bmoe/api-key}` clients pick it up automatically.

## Troubleshooting

| Symptom | Cause |
|---|---|
| UI 403 / "Host header not allowed" | Host/Origin rewrite missing from the proxy block |
| UI "Not connected" | API key not reaching the gateway, or colibri not loopback; check `./run.sh status` and `ss -ltnp` |
| API 401 | Bearer key does not match the one colibri runs with |
| API 502 | colibri gateway down or wrong `COLIBRI_UI_UPSTREAM` (in `stacks/colibri/.env`, proxied via the UI) / `COLIBRI_GATEWAY` (health check) |
| Streaming stalls | `flush_interval -1` missing, or an `encode` directive buffering `text/event-stream` |
| ACME fails | DNS does not resolve here, or 80/443 not reachable |
| `bind: address already in use` | the other Caddy is still running; use `./run.sh up ...`, which stops it first |
| `Colibri gateway is bound beyond loopback` warning | restart with `./start-here.sh --host 127.0.0.1` |
| BMOE UI/API 403 `cross-origin request refused` | missing `--allow-origin` for the public host (run via `./run.sh up bmoe`) or `Host` not rewritten in `stacks/bmoe/Caddyfile` |
| BMOE UI 502 / `/health` 503 | BMOE backend is down or still probing/loading; check `./run.sh logs bmoe` and `./run.sh status` |
| BMOE `/v1` 401 | missing/wrong `BMOE_API_KEY` in `Authorization: Bearer` / `X-Api-Key` |
| BMOE `context_full`, or OpenCode says the conversation is longer than `Context` | loaded context is too small (default 16384). Raise `BMOE_CONTEXT` and restart, or Settings → Engine → Generation → Context → Custom → Reload model; verify `model.n_ctx` from `/api/info` |
| OpenCode/OpenChamber appears stuck after switching to BMOE | usually a huge accumulated prompt prefilling on a streaming model; check `curl -H "Authorization: Bearer $(cat /path/to/bmoe/api-key)" http://127.0.0.1:8766/slots` for `n_prompt_tokens` vs `n_prompt_tokens_processed`, then start a new conversation or interrupt the session |
| BMOE UI key prompt on every browser | expected: the UI stores `BMOE_API_KEY` per browser; paste `cat /path/to/bmoe/api-key` |
