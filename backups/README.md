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

With a service named `backup` and a volume labelled `fixwell.backup=true` in its
`compose.yml` (not only in an override file). The rules and the one example are in
the [deployment contract](../docs/deploying-a-project.md#backups).

## Backup

`fixwell-backup` looks for `compose.yml` in each directory under `/opt/fixwell`
(except `traefik` and `backups`, which are the server's own) and runs every
`backup` service, under the Compose project name of the directory. It then uploads
the labelled volumes, **one snapshot per project**: the volumes are grouped by
their `com.docker.compose.project` label.

- The bucket must exist already. The repository inside it is created on the first
  run. With a bucket name that does not exist, restic keeps retrying for several
  minutes before it gives up.
- A project fails if its dump fails or takes longer than
  `FIXWELL_BACKUP_DUMP_TIMEOUT_SECONDS` (240), one of its volumes holds no data or
  no fresh data or is larger than `FIXWELL_BACKUP_MAX_VOLUME_MB` (1024, in MiB;
  such a volume is not uploaded), or restic reports an error for it. What could be
  read of it is still uploaded. A labelled volume that belongs to no Compose
  project counts as a failed group of its own, named `volume:<name>`.
- Fresh means that the volume holds a non-empty file modified in the last
  `FIXWELL_BACKUP_MAX_AGE_MINUTES` (60). A dump service must therefore write
  something new on every run, and all dumps together must finish within that time.
- The snapshot of a project is tagged `project:<name>`, and `nightly` if nothing
  about that project failed, `partial` otherwise.
- Retention keeps 7 daily, 4 weekly and 3 monthly `nightly` snapshots of each
  project, and runs for the projects that succeeded: a failing project never stops
  the others from being pruned. `partial` snapshots are never removed
  automatically: after fixing the cause, delete them with `restic forget <id>`.
- It exits non-zero if any project failed, there is no labelled volume, or restic
  reports an error.
- On the server, each project is dumped while holding the lock that the deploy and
  reset scripts take (`/run/fixwell-deploy/<project>.lock`, waiting up to
  `FIXWELL_BACKUP_PROJECT_LOCK_WAIT_SECONDS`, 600). The dump limit is below the 300
  seconds a deploy waits for that lock. A project that stays locked, or has the
  deploy script's `.deploying` marker, is not dumped and fails. Where there is no
  `flock`, only the marker is checked.
- Only one run at a time: a second one exits with status 75, does nothing and
  writes no log line. The lock is `backup.lock` beside the run log; one left by a
  killed run is taken over. (A `backup.lock.takeover` directory left behind by a
  run killed during that takeover has to be removed by hand.)
- Each run appends one JSON line to `/var/lib/fixwell/backup-runs.jsonl`, shown
  here wrapped:

```json
{"time":"2026-01-01T02:30:00Z","result":"failed","volumes":2,"files":3,"bytes_added":15622,
 "duration_seconds":14,"failed_projects":["app"],"projects":[
 {"project":"app","result":"failed","snapshot":"1a2b3c4d","volumes":1,"files":1,"bytes_added":310},
 {"project":"hub","result":"ok","snapshot":"5e6f7a8b","volumes":1,"files":2,"bytes_added":15312}]}
```

`volumes` counts the volumes uploaded. `snapshot` is empty when none was saved.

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
fixwell-restore myproject_dump                      # latest complete snapshot that holds it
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
failures, that an incomplete run never displaces a complete one, that a broken
project does not hold back the others, that a slow dump is stopped, that a volume
over the size limit is not uploaded, that two runs cannot overlap and that no
secret is printed.

It does not exercise Cloudflare R2 itself: TLS, its credentials and its behaviour
have to be proven by the first run on the server.
