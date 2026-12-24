# Deploying a project onto the Fixwell server

This is the contract between the server and every project that runs on it. The
server side is built by this repository; the project side is a `deploy/compose.yml`
in the project's own repository and one CI job.

## What the server provides

| Thing | Detail |
|---|---|
| Docker network `edge` | external bridge network; Traefik listens on it |
| Traefik | TLS for `fixwelldemo.com` and `*.fixwelldemo.com` (one wildcard certificate), HTTP to HTTPS redirect, routing by container label |
| Global middlewares | applied to every route without being listed: `X-Robots-Tag: noindex, nofollow, noarchive`, HSTS, `X-Content-Type-Options`, `Referrer-Policy`, `X-Frame-Options: SAMEORIGIN`, a small `Permissions-Policy`, and a rate limit of 50 requests a second per visitor (burst 100) |
| Project directory | `/opt/fixwell/<project>/` (root only) holding `compose.yml`, `.image-tag` and `.env` |
| Deploy entry point | one SSH key per project that can do exactly one thing: deploy that project |
| Nightly reset | at 03:00 UTC the server runs each project's `reset` service, if it has one |
| Nightly backup | at 02:30 UTC, for projects that opt in ([Backups](#backups)); off until the object store is configured |
| Log rotation | Docker's `json-file` driver, 10 MB × 3 files per container |

## What a project provides

### 1. `deploy/compose.yml`

The minimal working example, deployed as the project `whoami`, is
[`examples/whoami/deploy/compose.yml`](../examples/whoami/deploy/compose.yml). A
fuller one, with a database:

```yaml
services:
  <project>:
    image: ghcr.io/fixwell-demo/<project>:${IMAGE_TAG:?}
    restart: unless-stopped
    env_file: .env
    networks: [edge, internal]
    read_only: true
    user: "10001:10001"
    cap_drop: [ALL]
    security_opt: ["no-new-privileges:true"]
    mem_limit: 512m
    healthcheck:
      test: ["CMD", "wget", "-qO-", "http://127.0.0.1:3000/healthz"]
      interval: 10s
      timeout: 3s
      retries: 5
    labels:
      - traefik.enable=true
      - traefik.http.routers.<project>.rule=Host(`<name>.fixwelldemo.com`)
      - traefik.http.routers.<project>.entrypoints=websecure
      - traefik.http.routers.<project>.tls=true
      - traefik.http.services.<project>.loadbalancer.server.port=3000

  db:
    image: postgres:17
    restart: unless-stopped
    env_file: .env
    networks: [internal]
    volumes:
      - db:/var/lib/postgresql/data

networks:
  edge:
    external: true
  internal:

volumes:
  db:
```

Rules:

- **Only the service that answers HTTP joins `edge`.** Databases, queues and workers
  stay on the project's own network. A service on `edge` is named exactly after the
  project, or `<project>-...`: names there are shared, so a `web` or `db` would
  answer for other projects too.
  It drops `NET_RAW` (`cap_drop: [ALL]` does), so that it cannot take over its
  neighbours' traffic.
- **No `ports:`.** A published port is reachable from the internet past the host
  firewall. Traefik is the only way in.
- **Router, service and middleware names are the project name or start with it and
  a dash** (`ops-app`, `ops-app-api`). Names are global in Traefik; a duplicate
  breaks both routes.
- **Every router has a rule** of the form ``Host(`<name>`)``, optionally followed by
  `` && PathPrefix(`/path`)`` or `` && Path(`/path`)``, with a host registered for
  the project.
- **No certificate resolver label.** `tls=true` is enough; the wildcard certificate
  is the default.
- **Do not list the global middlewares.** They are applied at the entry point.
  Attach `csp-baseline@file` only if the app sends no `Content-Security-Policy` of
  its own (the middleware replaces the header). Each app still sends its own CSP
  and `<meta name="robots" content="noindex,nofollow">`.
- **A health check on every service behind Traefik.** The deploy waits up to three
  minutes for it and fails when it does not turn healthy. The deploy does not check
  that one is declared: without it, a container that merely started counts as up.
- **The image tag comes from `IMAGE_TAG`**, which the deploy sets to the commit SHA.
- Run as a non-root user, drop capabilities, set a memory limit. The server is one
  small machine shared by every project.
- Stricter limits for expensive routes (anything that calls a paid API, sends
  e-mail or places a call) belong in the app, or in a `rateLimit` middleware
  declared by the project's own labels and attached to that router.

### 2. Runtime secrets

`/opt/fixwell/<project>/.env` on the server, owner root, mode 600. The playbook
creates it empty, you fill it in by hand, it never overwrites it, and it never
leaves the server. A change takes effect at the next deploy. The repository carries `.env.example`
with the names only. The same values that CI needs for tests go in GitHub Actions
secrets, not in the repository.

### 3. The image

CI builds the image and pushes it to `ghcr.io/fixwell-demo/<project>` tagged with
the full commit SHA. The package is public, like the code, so the server pulls
without credentials. Nothing secret may be baked into an image.

### 4. The deploy job

```yaml
deploy:
  needs: [test, build]
  if: github.ref == 'refs/heads/main'
  runs-on: ubuntu-latest
  environment: production
  steps:
    - uses: actions/checkout@<sha>
    - name: Deploy
      env:
        DEPLOY_SSH_KEY: ${{ secrets.DEPLOY_SSH_KEY }}
        DEPLOY_HOST: ${{ secrets.DEPLOY_HOST }}
        DEPLOY_KNOWN_HOSTS: ${{ secrets.DEPLOY_KNOWN_HOSTS }}
      run: |
        install -m 700 -d ~/.ssh
        printf '%s\n' "$DEPLOY_SSH_KEY" > ~/.ssh/deploy && chmod 600 ~/.ssh/deploy
        printf '%s\n' "$DEPLOY_KNOWN_HOSTS" > ~/.ssh/known_hosts
        ssh -i ~/.ssh/deploy "fixwell-ci@$DEPLOY_HOST" "$GITHUB_SHA" < deploy/compose.yml
```

What happens on the server: the key is bound to a forced command, so whatever the
client asks for, the server runs `fixwell-deploy <project>` with the requested
command as a single argument, and nothing else. That script

1. accepts that argument only if it is a 40-character lowercase commit SHA;
2. reads the new `compose.yml` from standard input (at most 64 KiB), resolves it
   with `docker compose config` and applies the policy below to the result;
3. takes that result, not your file, as what will be installed in
   `/opt/fixwell/<project>/`: one JSON
   document (valid Compose) with anchors and profiles resolved and `${...}`
   values filled in, including any taken from `.env`, and every image pinned to
   the digest that was pulled;
4. runs `docker compose pull` with `IMAGE_TAG` set to the SHA and checks the
   images, and only then replaces `compose.yml` and `.image-tag` and runs
   `docker compose up -d --wait`;
5. on failure puts the previous `compose.yml` and tag back, starts that version
   again and exits non-zero, so the job goes red. A failed first deploy is removed.
   Named volumes are kept, and nothing undoes what the new version did to them.

A deploy that is cut off part-way, by a reboot for instance, never leaves an
unchecked file in place. If it stopped after installing the new version but before
that version was healthy, the next deploy or the nightly reset first puts the
previous one back.

Deploys of one project run one at a time, and not while the nightly reset or the
[backup](#backups) works on that project; a deploy waits up to five minutes for
its turn.
The job log shows each step and why a file was refused. The output of Docker
Compose can quote secrets, so it goes to the server's journal only
(`journalctl -t fixwell-deploy`).

The key cannot open a shell, forward a port or deploy another project. The host
key is pinned through `DEPLOY_KNOWN_HOSTS`; do not disable host key checking.
`DEPLOY_HOST` is the server's address: the public names go through Cloudflare,
which does not carry SSH.

#### What the Compose file may contain

Anything not listed here is refused. Keys starting with `x-` are free to use.

| Where | Allowed |
|---|---|
| top level | `services`, `networks`, `volumes` (`name` is ignored: the project name is used) |
| service | `image`, `command`, `entrypoint`, `environment`, `env_file`, `healthcheck`, `depends_on`, `labels`, `networks`, `volumes`, `restart`, `profiles`, `expose`, `working_dir`, `init`, `stop_signal`, `stop_grace_period`, `user`, `read_only`, `tmpfs`, `shm_size`, `cap_drop`, `mem_limit`, `mem_reservation`, `memswap_limit`, `cpus`, `cpu_shares`, `pids_limit` |
| `security_opt` | `no-new-privileges:true` only |
| `network_mode` | `none` only |
| service volumes | named volumes declared at the top level, anonymous volumes, `tmpfs`; no bind mounts, so no host paths and no Docker socket |
| `env_file` | the project's own `.env` |
| networks | the external network `edge`, and the project's own bridge networks; no custom `name`, addresses or aliases |
| top-level volumes | plain `name:` entries, and the label `fixwell.backup=true` ([Backups](#backups)); no other label, no `external`, drivers or options |
| `traefik.` labels, in lower case | `enable`, `docker.network=edge`; routers: `rule`, `entrypoints=websecure`, `tls=true`, `service`, `middlewares` (the project's own, or `csp-baseline@file`); services: `loadbalancer.server.port`, `server.scheme`, `passhostheader`, `healthcheck.path`, `.interval`, `.timeout`; middlewares: `ratelimit`, `stripprefix` |

So there is no `privileged`, `cap_add`, `devices`, `ports`, `volumes_from`, `build`,
host network or PID or IPC namespace, `configs`, `secrets` or `deploy` section. An
image that carries `traefik.` labels of its own is refused too. Label keys are
printable ASCII.

To check a file before pushing it, from this repository (needs Docker Compose 5
or later and jq; `.env` is taken as empty). For a project with no route, give `""`
as the host:

```sh
bash ansible/roles/deploy/files/fixwell-deploy --check <project> <host> < ../<project>/deploy/compose.yml
```

### 5. Nightly reset

If the Compose file has a service named `reset`, the server runs

```sh
docker compose run --rm -T reset
```

every night at 03:00 UTC, or at the next start if the server was off then. The
service restores the project's data to its fixtures and exits 0. Give it `profiles: [reset]` so a normal `up` does not start it.
[`examples/backup-demo`](../examples/backup-demo/deploy/compose.yml) is a worked
example, together with [Backups](#backups).

## Backups

**Backups are off until the object store is configured** (the infra side does
that). Until then nothing is backed up, whatever a Compose file says.

### Opting in

The worked example, deployed as the project `backup-demo`, is
[`examples/backup-demo/deploy/compose.yml`](../examples/backup-demo/deploy/compose.yml):
a database with a `reset` and a `backup` service and no route. There `backup` has
a database account of its own that can only read, which `reset` creates. The
shorter form, with one account:

Add a service named `backup` and a volume with the label `fixwell.backup=true`
that it mounts:

```yaml
services:
  backup:
    profiles: [backup]   # not started by `docker compose up`
    image: postgres:17
    env_file: .env
    networks: [internal]
    volumes:
      - dump:/dump
    command:
      - sh
      - -c
      - PGPASSWORD="$$POSTGRES_PASSWORD" pg_dump -h db -U app app > /dump/db.sql.tmp && mv /dump/db.sql.tmp /dump/db.sql

volumes:
  dump:
    labels:
      fixwell.backup: "true"
```

- One volume per project may carry the label, and it may hold at most 1024 MiB; a
  larger one is not uploaded.
- Only labelled volumes are uploaded. Never label the database's own volume:
  copying the files of a running database does not give a usable backup.
- The `backup` service writes a fresh dump, and any files worth keeping such as
  uploads, into the volume **on every run**, and exits 0. It exits non-zero when it
  fails. Write to a temporary name and rename, so a failure keeps the previous dump.
- A dump may take four minutes; then it is stopped and counts as failed.
- A volume that is empty, or holds no non-empty file written in the last hour,
  fails the project.
- Docker sets the label only when it creates a volume. Adding it to a volume that
  already exists does nothing: use a new volume for the dumps.
- A volume that is no longer written to still carries its label and fails the
  project on every run. Ask the infra side to remove it when you drop or rename it.

### When it runs

Daily at 02:30 UTC, or at the next start if the server was off then. The nightly
reset waits for the backup to finish, so it is the day's data that is saved, not
the fixtures. The server runs `docker compose run --rm -T backup` for each
project that has the service, then uploads the labelled volumes, encrypted, as one
snapshot per project: **a project that fails does not hold back the others**. All
dumps and uploads have one hour together.

A project that is being deployed or reset is waited for, for up to ten minutes.
If it is still busy, or an earlier deploy of it was interrupted and not undone
yet, it is not dumped and is recorded as failed. A run with a failed project is a
failed run, and its log names the project.

### Retention

7 daily, 4 weekly and 3 monthly complete snapshots of each project. A snapshot of
a run in which that project failed is kept separately and never removed
automatically, and none of the project's older snapshots are removed in that run.

### Restoring

Restores are done by the infra side, on the server: ask for one, naming the
project and volume. By default the latest complete snapshot that holds the volume
is taken. A volume is restored into a **new** volume, never over an
existing one, so the running data is not touched; loading it back into the
project is a separate step, agreed with you. [`backups/README.md`](../backups/README.md)
has the commands.

## Addresses

| Address | Project |
|---|---|
| `fixwelldemo.com` | hub |
| `site.fixwelldemo.com` | website |
| `app.fixwelldemo.com` | ops-app |
| `api.fixwelldemo.com` | dispatch-api |
| `flows.fixwelldemo.com` | automation |
| `ai.fixwelldemo.com` | ai-desk |
| `chain.fixwelldemo.com` | escrow-contracts |
| `whoami.fixwelldemo.com` | whoami, the example in this repository |

Every record is proxied by Cloudflare and the server accepts ports 80 and 443 from
Cloudflare only. WebSocket connections work through the proxy.

## Trying it on a laptop

`traefik/compose.local.yml` in this repository starts the same Traefik on local
ports with a sample service; its labels follow the pattern above. A project can join
the local `edge` network and, with a ``Host(`<name>.localhost`)`` rule in a local
override, be reached the same way:

```sh
docker network create edge
docker compose -f traefik/compose.yml -f traefik/compose.local.yml up -d --wait
curl -ik --resolve <name>.localhost:18443:127.0.0.1 https://<name>.localhost:18443/
```

## Getting a project onto the server the first time

1. The project is added to `deploy_projects` in `ansible/group_vars/all.yml` with
   the public half of a new deploy key and the hosts it may route, and the playbook
   is run (`make provision`). It creates `/opt/fixwell/<project>/` and installs the
   key with its forced command. The names `traefik` and `backups` are reserved. A
   project with no route has `hosts: []` and may declare no router.

   ```yaml
   deploy_projects:
     - name: ops-app
       public_key: ssh-ed25519 AAAA... ops-app-deploy
       hosts: [app.fixwelldemo.com]
   ```
2. `.env` is written on the server.
3. The private half of the key, the server's address and its host key go into the
   project's GitHub Actions secrets (`DEPLOY_SSH_KEY`, `DEPLOY_HOST`,
   `DEPLOY_KNOWN_HOSTS`; the host key line is recorded in
   `ansible/inventory/known_hosts` by the first provisioning run).
4. The next push to `main` deploys.
