# devstack

`devstack` is a local, multi-service dev-stack orchestrator. It runs a Caddy reverse
proxy on a single local domain, generates a `docker-compose.yml` for your services from
one config file, runs host processes (e.g. `pnpm dev`) for apps you're actively
developing, and ships git/worktree helpers plus a small web dashboard — all driven from
one CLI.

## Requirements

- **Docker** (with Docker Compose) — for the reverse proxy and any dockerized services
- **Node.js >= 18**
- **pnpm**

Optional:
- **[gum](https://github.com/charmbracelet/gum)** — nicer, styled CLI output (falls back to plain text if not installed)
- **[tailscale](https://tailscale.com/)** — split-DNS so the local domain resolves from other devices on your tailnet

## Install

```bash
git clone https://github.com/JoRiviera/devstack.git
cd devstack
pnpm install
bash install.sh
```

`install.sh` symlinks `devstack` into `~/.local/bin`. Make sure that directory is on
your `PATH`:

```bash
export PATH="$HOME/.local/bin:$PATH"
```

Check the install anytime with `bash install.sh status`, or remove it with
`bash install.sh uninstall`.

## Quickstart

```bash
devstack config       # edit ~/.devstack/services.kson (seeded on first run)
devstack up           # start the proxy + all configured apps
devstack status       # see what's running
devstack proxy cert   # import the proxy's local CA so HTTPS just works
```

Once running, each app is reachable at `https://<app-name>.devstack.test` (see
Configuration below for changing the domain).

## Configuration

All configuration lives in `~/.devstack/services.kson` ([KSON](https://github.com/kson-org/kson),
a relaxed, comment-friendly JSON dialect). It's seeded from the repo's example config
on first run — copy `lib/devstack-services.kson` there manually if you need to reseed.

Two top-level lists:

- **`repos`** — repos devstack knows about for git/worktree helpers (`name`, `dir`,
  `remote_url`, `default_branch`, optional `git_worktree` + `locked_worktrees`)
- **`apps`** — services devstack can run/proxy (`name`, `port`, `dir`, `cmd`, `deps`,
  `aws`, `app_type`)

`app_type` is either `api` or `frontend` — it controls how the app is exposed/proxied
and dockerized.

Environment variables:

| Variable | Default | Purpose |
|---|---|---|
| `DEVSTACK_APPS` | `~/dev` | Base path where your app repos live; referenced in config as `{DEVSTACK_APPS}` |
| `DEVSTACK_DOMAIN` | `devstack.test` | Local domain the reverse proxy serves; each app gets `<name>.<domain>` |

## Commands

Mirrors `devstack help`:

| Command | Description |
|---|---|
| `(no command)` | Show status of proxy, apps, and services |
| `up [app...]` | Start proxy and apps (all apps if none specified) |
| `down` | Stop all apps and proxy |
| `start <app\|all> [path]` | Start app(s); optional path runs current dir as the app |
| `stop <app\|all>` | Stop app(s) |
| `restart <app\|all>` | Restart app(s) |
| `status [app] [--json]` | Show status of apps (and proxy) |
| `logs <app> [-f]` | Show app logs (`-f` to follow) |
| `list` | List configured apps |
| `config [app] [field] [value]` | View or edit app configuration |
| `proxy [cmd]` | Proxy management (start if no cmd); `start, stop, restart, status, logs, cert, hosts` |
| `service [cmd]` | Docker service management (status if no cmd); `start, stop, logs, build, status, generate, sync-dockerfiles, config` |
| `dashboard [cmd]` | Web dashboard (start in foreground if no cmd); `start, stop, restart, status, logs` |
| `git [cmd]` | Git utilities across apps (branch if no cmd); `branch, status, branches, checkout, fetch, pull` |
| `worktree [cmd]` | Git worktree management (status if no cmd); `status, list, create, delete, prune, setup` |
| `help` | Show help message |

Run `devstack help` anytime for the full usage text with examples.

---

More: https://github.com/JoRiviera/devstack
