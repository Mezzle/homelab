# Homelab

Infrastructure-as-code for a multi-machine homelab using uCore at home and Ubuntu on Oracle Cloud, with Docker, Tailscale, and push-to-deploy via git.

## Architecture

```
┌─────────────────────────────────────────────┐  ┌──────────────────────────────┐
│  pancake (laptop)                           │  │  charm (mac mini)            │
│  i7-5700HQ · 16GB · GTX 970M                │  │  i5-4260U · 4GB              │
│                                             │  │                              │
│  arr        Plex, Sonarr, Radarr, Prowlarr, │  │  home        Mosquitto, MySQL│
│             Bazarr, Recyclarr, Scrypted,    │  │  monitoring  AdGuard replica │
│             gluetun, rclone, backup         │  │  infra       DockTail,       │
│  immich     Photos, ML (GPU), Postgres      │  │              Portainer agent │
│  music      Music Assistant                 │  │                              │
│  speedtest  Speedtest Tracker               │  └──────────────────────────────┘
│  mealie     Recipes (public via Funnel)     │
│  telemetry  T3 Code OTLP + analytics,       │
│             Grafana (tailnet only)          │
│  infra      DockTail, Portainer, Homepage,  │
│             Diun                            │
│  hansard    Session archive (host unit)     │  ┌──────────────────────────────┐
│                                             │  │  watch (Oracle Cloud E2)     │
│  SSD: OS + Docker + appdata                 │  │  Ubuntu · off-site           │
│  HDD: rclone cache, music                   │  │                              │
│  NAS (CIFS): media, photos, backups         │  │  monitoring  Uptime Kuma     │
└─────────────────────────────────────────────┘  └──────────────────────────────┘
   Other: Powder (Oracle ARM remote dev), Home Assistant (Dell), AdGuard (Pi)
                       all connected over the Tailscale mesh
```

## Directory structure

```
├── coreos/                     # OS provisioning
│   ├── pancake.bu, charm.bu     Butane configs (first boot only)
│   ├── transpile.sh            #   .bu → .ign, substituting secrets from 1Password
│   └── os-configs/             #   Files both Butane and gitops-sync install
│       ├── manifest.conf       #     source → destination map for gitops-sync
│       ├── common/             #     systemd units for every host (stack@, gitops, backup…)
│       ├── pancake/ charm/       per-host files, units and drop-ins
│       └── *.conf, *.json      #     shared sshd / sysctl / docker daemon config
├── docker/<host>/<stack>/      # One Docker Compose stack per directory
│   ├── docker-compose.yml
│   ├── .env.example            #   keys synced from 1Password into .env (git-ignored)
│   ├── stack.sh -> scripts/stack.sh
│   ├── stack.local.sh          #   optional stack-specific commands (arr has one)
│   ├── config/                 #   committed config files
│   ├── scripts/                #   stack-specific scripts
│   └── appdata/                #   container data (git-ignored)
├── cloud/                      # Ubuntu cloud-init and bootstrap for powder/watch
├── scripts/
│   ├── gitops-sync.sh          # timer: pull, sync secrets, apply changed stacks + OS configs
│   ├── sync-secrets.sh         # 1Password → .env
│   ├── container-heartbeat.sh  # timer: container health + disk usage → Uptime Kuma push
│   ├── backup-host.sh          # timer: nightly appdata + database backups
│   ├── bootstrap.sh            # first-time host setup after Ignition
│   ├── validate.sh             # what CI runs: compose config, butane, manifest, shellcheck
│   ├── stack.sh / stacks.sh    # shared wrappers (symlinked from each stack / host dir)
│   └── notify.sh               # Discord helper sourced by the others
├── docs/
│   ├── 1password-setup.md      # every 1Password item and field
│   ├── oracle-reprovision.md   # Oracle Cloud rebuild walkthrough
│   └── legacy/                 # retired Powder CoreOS docs
├── homeassistant/              # Home Assistant automations, deployed by hand (not by gitops-sync)
├── policy.hujson               # Tailscale policy file, applied by GitHub Actions on merge
└── AGENTS.md                   # gotchas for anyone (human or agent) editing this repo
```

## How deployment works

1. Push to `main`.
2. Every host runs `gitops-sync.timer` every 5 minutes. It pulls, syncs `.env` files from 1Password, runs `docker compose up -d` for any stack whose directory changed, and installs any changed file listed in `coreos/os-configs/manifest.conf` (with the matching reload).
3. A failed deploy retries every 5 minutes until it succeeds. Failures post to Discord once per distinct failure, and once more on recovery.

`refs/gitops-sync/applied` in `/srv` records the last commit that fully applied, and each run deploys everything changed since then. To redeploy everything changed since an older commit, run `git -C /srv update-ref refs/gitops-sync/applied <sha>`.

Butane configs only run on first boot. Anything a host might need updated later lives in `coreos/os-configs/` and is referenced from the `.bu` files with `local:` / `contents_local:`, so a fresh install and gitops-sync install the same bytes. `scripts/gitops-sync.sh --apply-os-configs` installs every manifest entry regardless of what changed; use it on a host that predates a unit.

Stacks start on boot through the `stack@<name>.service` template, which runs `compose up -d` on start and `compose stop` on stop. It never pulls, so upgrades are explicit (`stack.sh update`, prompted by Diun), and it never removes networks, so stacks that share one can't race on boot. A stopped container is exempt from `restart: unless-stopped`, which is what makes the mount ordering in the drop-ins hold. Mount and ordering dependencies are drop-ins under `coreos/os-configs/<host>/stack@<name>.service.d/`.

## Day to day

```bash
# On a host
/srv/docker/pancake/arr/stack.sh status
/srv/docker/pancake/arr/stack.sh logs sonarr
/srv/docker/pancake/arr/stack.sh update      # pull + recreate this stack
/srv/docker/pancake/stacks.sh status         # every container on the host
journalctl -u gitops-sync.service -f

# From your laptop
./scripts/validate.sh                        # before pushing
git push                                     # deploys within 5 minutes
```

### Adding a stack

1. Create `docker/<host>/<stack>/docker-compose.yml` and `.env.example`. Copy the `x-logging`, `x-healthcheck-defaults` anchors and the `docktail.service.*` labels from a neighbour.
2. `ln -s ../../../scripts/stack.sh docker/<host>/<stack>/stack.sh`
3. Add the 1Password item `docker.<host>.<stack>` with a field per key in `.env.example` (see `docs/1password-setup.md`).
4. Add `stack@<stack>.service` to the host's `.bu` so a reinstall starts it, and once on the live host: `sudo systemctl enable stack@<stack>.service`.
5. If the infra stack's DockTail needs to reach it, add the network to `docker/<host>/infra/docker-compose.yml` and to the infra `order.conf` drop-in.
6. Push.

### Where data lives

| Data | Where | Backup |
|---|---|---|
| App config and databases | `./appdata/` on the SSD | `backup.timer` nightly (all stacks); arr and mealie have their own sqlite-safe containers |
| Media, photos | NAS over CIFS, mounted by systemd on pancake | NAS |
| rclone cache, music | `/var/mnt/storage` (pancake HDD) | none, rebuildable |
| Session archive objects | `/var/mnt/storage/hansard` (pancake HDD) | none yet, **not rebuildable**; the machines that sent them still have their captures |
| Session archive index | `/var/lib/hansard/archive.db` (pancake SSD) | none, rebuilt from the objects |
| Secrets | `.env`, synced from 1Password | 1Password |

Backups land in `/var/mnt/nas/backup/<host>/` on pancake and `/var/backups/homelab/<host>/` on charm. Each host pushes a heartbeat to the `host-backup (<host>)` Uptime Kuma monitor, so a backup that stops running alerts.

Portainer is a viewer. The repo is the source of truth; anything edited in Portainer is overwritten on the next sync.

## Secrets

Secrets live in the 1Password vault `Homelab`. Each stack has an item named after its path with dots, `docker.pancake.arr`, and one field per key in `.env.example`. `sync-secrets.sh` writes them into `.env` on every gitops run, so adding a key is: add it to `.env.example`, add the field in 1Password, push. Non-secret configuration belongs in the compose file as a `${VAR:-default}`, not in 1Password.

Full item list and verification snippet: `docs/1password-setup.md`.

## Monitoring

| Layer | Tool | Catches |
|---|---|---|
| Reachability | Uptime Kuma on watch (off-site) | host or service down, internet or power outage |
| Container health | `container-heartbeat.timer` → Kuma push monitors | background containers with no port, unhealthy healthchecks |
| Disk | same timer, `disk:` entries | `/var` (and pancake's HDD) at 90% |
| Backups | `backup-host.sh` → Kuma push monitor | backup silently not running |
| Stale NAS mounts | `nas-mount-check.timer` on pancake | CIFS ESTALE while systemd still says mounted |
| Stale PIA endpoints | `gluetun-repair.timer` on pancake | refreshes dead cached endpoints, verifies the proxy, then restarts Prowlarr |
| Image updates | Diun | new tags, daily |
| Sync failures | `gitops-sync.sh` EXIT trap → Discord | pull can't fast-forward, fetch failing, failed stack, secret sync, OS file or reload |

Home Assistant also emails a daily battery, backup and energy report itself, without going through any alerting on these hosts: `homeassistant/daily-report/README.md`.

## Tailscale services

DockTail publishes labelled home containers as Tailscale Services at `https://<name>.<tailnet>.ts.net`. Mealie is the exception: it runs its own `ts-mealie` node and is public through Funnel. Telemetry also runs its own node, `ts-telemetry`, because it serves three ports and stays off Funnel. Watch exposes Uptime Kuma through Tailscale Serve.

## Tailscale policy

The tailnet policy file (ACLs, grants, SSH rules, tag owners) is `policy.hujson`. The admin console editor is locked and points here. To change access, edit the file and open a pull request: `.github/workflows/tailscale-policy.yml` validates it against the tailnet, and merging to `main` applies it.

A bad policy can cut SSH to every host, because SSH runs over Tailscale. If that happens, an admin can still use **Edit anyway** in the console's Access controls page; copy the fix back into `policy.hujson` afterwards, or the next apply overwrites it.

The workflow stores no Tailscale secret. It authenticates with GitHub OIDC against two federated identities under Trust credentials: one with `policy_file:read` that only pull request runs can use, and one with `policy_file` that only runs on `main` can use. Their client IDs and audiences are the repository variables `TS_POLICY_TEST_*` and `TS_POLICY_APPLY_*`.

## T3 Code telemetry

`docker/pancake/telemetry` receives telemetry from T3 Code servers on the tailnet. It is reachable only through the `telemetry` node, tagged `tag:telemetry`:

| URL | What |
|---|---|
| `https://telemetry.corgi-justice.ts.net` | Grafana, with the *T3 Code server* and *T3 Code analytics* dashboards |
| `http://telemetry.corgi-justice.ts.net:4318/v1/{traces,metrics,logs}` | OTLP over HTTP, JSON or protobuf → OpenTelemetry Collector → Tempo, Prometheus, Loki |
| `https://telemetry.corgi-justice.ts.net:8443/batch/` | PostHog batch format → Vector → Loki, one line per event under `{service_name="t3-analytics"}` |

Everything keeps 14 days. Spans and logs can contain thread titles and error text, so their data sits in named volumes that `backup-host.sh` does not copy.

On each T3 server:

```bash
T3CODE_OTLP_TRACES_URL=http://telemetry.corgi-justice.ts.net:4318/v1/traces
T3CODE_OTLP_METRICS_URL=http://telemetry.corgi-justice.ts.net:4318/v1/metrics
T3CODE_OTLP_LOGS_URL=http://telemetry.corgi-justice.ts.net:4318/v1/logs
T3CODE_POSTHOG_HOST=https://telemetry.corgi-justice.ts.net:8443
T3CODE_POSTHOG_KEY=homelab        # sent but not checked
OTEL_RESOURCE_ATTRIBUTES=dev=<name>,host.name=<host>
```

Prometheus keeps T3's metric names as declared (`translation_strategy: UnderscoreEscapingWithoutSuffixes`) and turns `host.name` and `dev` into the `host_name` and `dev` labels. Neither endpoint checks credentials, so the tailnet policy is the access control. If the policy is not allow-all, add:

```jsonc
"tagOwners": { "tag:telemetry": ["Mezzle@github"] },
"grants": [
  { "src": ["Mezzle@github"], "dst": ["tag:telemetry"], "ip": ["tcp:443", "tcp:4318", "tcp:8443"] }
]
```

Add any tagged T3 hosts to `src`.

## Session archive (hansard)

[`hansard serve`](https://github.com/Mezzle/hansard) runs on pancake as `hansard.service`, at `http://pancake.corgi-justice.ts.net:8418`. It is a host unit from the os-configs manifest, not a compose stack: it asks the host's tailscaled which machine is behind each connection, so it can't sit behind DockTail or any other proxy or NAT.

It has no login, and the sessions are private, so the unit only accepts the devices named in its `IPAddressAllow=`. For now that is cube. To let another in, add a line with its tailnet address to `coreos/os-configs/pancake/hansard.service`, push, and restart the service on pancake.

It runs as its own `hansard` user (uid and gid 818). On a host that wasn't installed from the current `pancake.bu`, create it once:

```bash
sudo groupadd --system --gid 818 hansard
sudo useradd --system --uid 818 --gid hansard --no-create-home --home-dir / --shell /usr/sbin/nologin hansard
```

Its repo is private, so the program is copied over from a laptop, for the first install and for each upgrade:

```bash
(
  set -e
  v=v0.2.0
  dir=$(mktemp -d)
  cd "$dir"
  gh release download "$v" -R Mezzle/hansard -p "*_linux_amd64.tar.gz" -p checksums.txt
  shasum -a 256 --ignore-missing -c checksums.txt
  tar -xzf "hansard_${v}_linux_amd64.tar.gz" hansard
  scp hansard pancake:hansard.new
  ssh -t pancake 'sudo install -m 0755 hansard.new /usr/local/bin/hansard.new && sudo restorecon /usr/local/bin/hansard.new && sudo mv -f /usr/local/bin/hansard.new /usr/local/bin/hansard && rm hansard.new && sudo systemctl enable hansard.service && sudo systemctl restart hansard.service'
)
```

## OS management

Pancake uses `ucore-minimal:stable-nvidia-lts` for the Maxwell GPU and charm uses `ucore-minimal:stable`. Powder and watch run Ubuntu and are provisioned from `cloud/`.

```bash
rpm-ostree status              # current and previous deployments
rpm-ostree upgrade && sudo systemctl reboot
sudo rpm-ostree rollback && sudo systemctl reboot
```

For a fresh uCore install, run `cd coreos && ./transpile.sh <host>.bu`, install the resulting `.ign`, wait for the rebase reboots, then run `scripts/bootstrap.sh docker/<host>`. Oracle hosts use the cloud-init and bootstrap flow in `docs/oracle-reprovision.md`.
