# edge-stack

One repo, one `run.sh`, for the local AI stacks on this host:

| Stack | What is exposed | Auth |
|---|---|---|
| `colibri` | chat UI + OpenAI/Anthropic API (`/v1`) | UI: password + TOTP (caddy-security) · API: Bearer `COLI_API_KEY` |
| `unsloth` | Unsloth Studio | its Caddy portal (imported from `unsloth-stack`) |
| `strata` | local OpenAI-compatible inference API (`/strata/v1`) | Bearer `STRATA_API_KEY` (enforced by Strata; Caddy requires a Bearer on `/strata/v1`) |

`colibri` and `unsloth` are mutually exclusive public edges (both Caddy stacks
use `network_mode: host` on `:80/:443`, and both apps want `:8000`). `strata`
is a local backend process (default `127.0.0.1:10001`) managed by `run.sh` and
proxied through the active colibri Caddy at `https://<COLIBRI_HOST>/strata/v1`
(no extra Caddy/ports).

```
                         :80/:443
                            |
                  +---------+----------+
                  |  one Caddy at a   |
                  |  time (host net)  |
                  +----+----------+---+
                       |          |
          colibri stack          stacks/unsloth
          (MFA portal +          (portal + Studio)
           Bearer API)
                |
       127.0.0.1:8790  UI  ──> 127.0.0.1:8000 gateway
```

## Layout

```
edge-stack/
├── run.sh                    # the switch: colibri <-> unsloth, interactive or --yes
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
├── shared/
│   └── caddy_users/          # users.json + MFA, shared by both stacks (gitignored)
├── scripts/init-colibri-env.sh
└── clients/                  # opencode, Continue, Cline/Roo, curl
```

Both stacks live in this repo: `stacks/colibri` and `stacks/unsloth`. The
unsloth files and their Caddy state were imported from the old `unsloth-stack`
checkout. Set `UNSLOTH_DIR` in `edge.conf` only if you keep a copy elsewhere.

**One identity for both.** The two Caddy containers mount the same
`shared/caddy_users` and use the same `JWT_SECRET`, so one password and one TOTP
enrolment work for colibri and unsloth. Switching stacks keeps the portal
session; you log in once. `init-colibri-env.sh` reuses unsloth's secret and
bootstrap admin when it creates the colibri `.env`.

## Prerequisites

1. Docker + compose, and ports 80/443 forwarded to this host.
2. One DNS name: `COLIBRI_HOST` — the same apex unsloth already uses, e.g.
   `esysc.internet-box.ch` — pointing at this host's public IP. No subdomains
   and no second DDNS name are needed.
3. The app CLIs on this host:
   - **colibri** must already be installed; `COLI_LAUNCHER` in `edge.conf`
     points at it. `edge-stack` never installs or updates colibri.
   - **unsloth** is installed/upgraded by the official installer on every
     `./run.sh up unsloth`, so starts pick up the latest CLI. Set
     `UNSLOTH_AUTO_UPDATE=0` in `stacks/unsloth/.env` to manage it yourself.
   - **strata** must already be installed (`STRATA_BIN`); `up strata` checks
     Strata's signed update feed and applies engine updates automatically.
4. colibri listening on **loopback** with a key:
   ```bash
   ./start-here.sh --host 127.0.0.1    # from /data/repos/colibri
   ```
   The UI reads `:8790`, the gateway `:8000`. Keep `COLI_API_KEY` set
   (`~/.config/colibri/api-key` is the source used here).
5. `firewalld`: allow 80/443 only. Remove any permanent WAN allow for
   `8000/tcp`/`8790/tcp` — the public entry point is Caddy now.

## First setup

```bash
cd /data/repos/edge-stack
./scripts/init-colibri-env.sh          # public host, admin password, JWT secret
./run.sh up colibri --yes              # stops unsloth if running, builds + starts Caddy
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

Because the apex is shared with unsloth, only one Caddy runs at a time: when
colibri is up the host serves colibri, when unsloth is up it serves Studio.

## Strata (local inference API)

Strata is a local OpenAI-compatible server. `./run.sh up strata` starts it
bound to loopback with the pinned key and also brings up the **colibri Caddy
proxy only** (no colibri gateway/UI), so the public `/strata/v1` lane works
without a second command. Bearer is required; Strata validates its own key.
Caddy is the only process on `:80`/`:443`.

```bash
cd /data/repos/edge-stack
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

`./run.sh down strata` stops Strata but leaves Caddy running (it can still serve
the colibri/unsloth UI lanes); `./run.sh down all` stops everything. To stop
only the public proxy, use `./run.sh down colibri --no-app`. Set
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

## The switch

```bash
./run.sh                     # interactive: 1) colibri, 2) unsloth, 3) strata, q) quit
./run.sh up colibri          # switch (stops unsloth first)
./run.sh up unsloth          # switch back (stops colibri)
./run.sh up strata           # start Strata + public Caddy edge (no colibri app)
./run.sh down colibri        # stop only this stack's proxy + app
./run.sh down strata
./run.sh down all
./run.sh update strata       # check/apply Strata updates in place
./run.sh update strata --check
./run.sh status
./run.sh logs colibri
./run.sh logs strata
```

Non-interactive (cron, systemd, scripts):

```bash
./run.sh up colibri --yes          # --yes = never prompt; stack required
./run.sh up unsloth --no-input
EDGE_STACK=colibri ./run.sh up --yes
./run.sh down all --yes
```

`--no-app` manages only the Caddy proxy and leaves the colibri gateway /
Unsloth Studio alone. `--edge` / `--no-edge` force or skip the Caddy proxy that
`up strata` normally starts (default: `STRATA_AUTO_EDGE=1`). `--update` /
`--no-update` force or skip Strata's update check for one invocation (the
default is set by `STRATA_AUTO_UPDATE`).

## Clients

Replace `YOUR-HOST` in the examples with your `COLIBRI_HOST`. The API base is
always `https://YOUR-HOST/v1` — the same host as the UI, just the `/v1` path.

- **opencode** (`~/.config/opencode/opencode.jsonc`): copy
  `clients/opencode.jsonc`; export `COLIBRI_API_KEY`. The provider id makes the
  model `colibri/qwen4-35b-a3b-colibri`.
- **VS Code / Continue**: copy `clients/continue.yaml`, store
  `COLIBRI_API_KEY` as a Continue secret.
- **VS Code / Cline or Roo Code**: `clients/cline.md` (OpenAI Compatible,
  base URL, key, model id).
- **SDKs / aider**: `clients/openai.env.example`.
- Smoke test: `clients/curl-example.sh`.

Vendor agents run in Node (extension host), not a browser, so the Bearer API
has no CORS involvement.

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
- **Only Caddy is public.** The colibri gateway/UI and Unsloth Studio bind
  `127.0.0.1`; Caddy is the only process on `:80/:443`, and trusted LANs reach
  the apps through Caddy's LAN bypass, not by hitting their ports directly.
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
cd /data/repos/colibri && ./c/coli stop && ./start-here.sh --host 127.0.0.1
# reset the shared portal identity (users + enrolled MFA for both stacks)
./run.sh down all
sudo rm -rf shared/caddy_users
./run.sh up colibri --yes      # bootstraps from stacks/colibri/.env
```

`stacks/colibri/systemd/colibri-caddy.service` is provided if you want the
Caddy stack to survive reboots; do not enable it together with the unsloth
Caddy unit.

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
