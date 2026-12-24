# Backups

Nightly, encrypted backups with [restic](https://restic.net) to S3-compatible
storage (Cloudflare R2), and a restore that never overwrites.

The scripts and their test are here; the Ansible role
[`backups`](../ansible/roles/backups/README.md) installs them on the server with a
nightly timer. The timer stays off until the object store is configured.

| File | Purpose |
|---|---|
| `fixwell-backup` | Dump, upload, apply retention, check |
| `fixwell-restore` | Restore one volume into a new volume |
| `common.sh` | Settings and the restic container, used by both |
| `compose.restic.yml` | The pinned restic image |
| `restic.env.example` | Names of the settings |
| `tests/` | The restore test |

The four files above `restic.env.example` belong in the same directory. They need
bash, Docker and Compose.

## What is backed up

Only Docker volumes labelled `fixwell.backup=true`. A project does not hand over
its live database files: it writes a logical dump (and any files worth keeping,
such as uploads) into such a volume.

## How a project opts in

In the project's `compose.yml` (not only in an override file), add a service named
`backup` and a labelled volume:

```yaml
services:
  backup:
    profiles: [backup]   # not started by `docker compose up`
    image: postgres:18-alpine   # pin it like the database service
    environment:
      PGPASSWORD: ${POSTGRES_PASSWORD:?}
    volumes:
      - dump:/dump
    command:
      - sh
      - -c
      - pg_dump -h db -U app app > /dump/db.sql.tmp && mv /dump/db.sql.tmp /dump/db.sql

volumes:
  dump:
    labels:
      fixwell.backup: "true"
```

The dump service must exit non-zero when it fails, and should write to a temporary
name and rename it, so that a failed run does not destroy the previous dump.

## Backup

`fixwell-backup` looks for `compose.yml` in each directory under `/opt/fixwell`,
runs every `backup` service, and uploads all labelled volumes as one snapshot.

- The bucket must exist already. The repository inside it is created on the first
  run. With a bucket name that does not exist, restic keeps retrying for several
  minutes before it gives up.
- It exits non-zero if a dump fails, a labelled volume holds no data or no fresh
  data, there is no labelled volume, or restic reports an error. What could be
  read is still uploaded.
- Fresh means that the volume holds a non-empty file modified in the last
  `FIXWELL_BACKUP_MAX_AGE_MINUTES` (60). A dump service must therefore write
  something new on every run, and all dumps together must finish within that time.
- A complete run tags its snapshot `nightly`; any other run tags it `partial`.
- Retention keeps 7 daily, 4 weekly and 3 monthly `nightly` snapshots, and runs
  only after a complete run. `partial` snapshots are never removed automatically:
  after fixing the cause, delete them with `restic forget <id>`.
- On the server, each project is dumped while holding the lock that the deploy and
  reset scripts take (`/run/fixwell-deploy/<project>.lock`, waiting up to
  `FIXWELL_BACKUP_PROJECT_LOCK_WAIT_SECONDS`, 600). A project that stays locked, or
  has the deploy script's `.deploying` marker, is not dumped and counts as a failed
  dump. Where there is no `flock`, only the marker is checked.
- Only one run at a time: a second one exits with status 75, does nothing and
  writes no log line. The lock is `backup.lock` beside the run log; one left by a
  killed run is taken over. (A `backup.lock.takeover` directory left behind by a
  run killed during that takeover has to be removed by hand.)
- Each run appends one JSON line to `/var/lib/fixwell/backup-runs.jsonl`:

```json
{"time":"2026-01-01T02:00:00Z","result":"ok","snapshot":"1a2b3c4d","volumes":1,"files":2,"bytes_added":15622,"duration_seconds":14,"failed_projects":[]}
```

Settings are read from the environment or from `/opt/fixwell/backups/.env` (see
`restic.env.example`). Secrets reach the restic container by environment, never on
a command line. The container has a read-only filesystem and one capability,
`DAC_READ_SEARCH`, to read other users' files; a restore gets the capabilities
needed to recreate their ownership and modes.

**The restic containers run as root**, unlike the services on the server. Backup
has to read files that belong to other users, and a restore has to recreate their
owners; a non-root user gets no effective capability from `docker run`
(`--cap-add` with `--user` leaves it unable to read a private file). What limits
it: a read-only root filesystem, every capability dropped but the one (backup) or
four (restore) named above, `no-new-privileges`, volumes mounted read-only for a
backup, and only a new, empty volume mounted writable for a restore.

**Keep a copy of the repository password somewhere other than the server.**

## Restore

```sh
fixwell-restore myproject_dump                      # latest complete snapshot
fixwell-restore myproject_dump --snapshot 1a2b3c4d  # a chosen one
fixwell-restore myproject_dump --into myproject_dump_check
```

It creates a new volume (by default `<volume>-restored-<UTC time>`), prints its
name, and refuses to touch a volume that exists. Loading the data back is a
deliberate second step, for the dump above:

```sh
docker compose run --rm -v <restored-volume>:/restored:ro backup \
  sh -c 'psql -h db -U app -d app -v ON_ERROR_STOP=1 -f /restored/db.sql'
```

Load it into an empty database. Remove the restored volume afterwards.

## What the test proves

`make test-backup` seeds PostgreSQL with fictional rows, backs it up to a local S3
server, removes the database and dump volumes, restores, and checks that the rows,
files, owners and modes are identical. It also checks that the stored objects do
not contain the data in plain text, that a wrong password is refused, that a
restore cannot overwrite, that a project with an unfinished deploy or (where
`flock` exists) a held lock is not dumped, that a second backup sends only what changed, that
retention removes old snapshots, that failures and stale data are reported as
failures, that an incomplete run never displaces a complete one, that two runs
cannot overlap and that no secret is printed.

It does not exercise Cloudflare R2 itself: TLS, its credentials and its behaviour
have to be proven by the first run on the server.
