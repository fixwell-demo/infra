# Role: backups

Installs the scripts of [`backups/`](../../../backups/README.md) on the server and
runs `fixwell-backup` every night from a systemd timer.

| On the server | Contents |
|---|---|
| `/usr/local/lib/fixwell-backup/` | `fixwell-backup`, `fixwell-restore`, `common.sh`, `compose.restic.yml` |
| `/usr/local/sbin/fixwell-backup`, `fixwell-restore` | so that root can run them by name |
| `/opt/fixwell/backups/.env` | repository and credentials, root only (mode 600) |
| `fixwell-backup.timer`, `.service` | daily at `backups_time` UTC, stopped after `backups_timeout` |
| `/var/lib/fixwell/backup-runs.jsonl` | one line per run |

It runs after the `deploy` role, which installs `flock` and owns the project
directories.

## Switching it on

Set these in the environment of the machine that runs Ansible (`.env` for
`make provision`), and create the bucket first:

`BACKUP_S3_ENDPOINT` (with `https://`), `BACKUP_S3_BUCKET`,
`BACKUP_S3_ACCESS_KEY_ID`, `BACKUP_S3_SECRET_ACCESS_KEY`, `RESTIC_PASSWORD`

While one of them is empty the scripts are installed, the playbook says that
backups are switched off, and the timer is disabled. That is also what happens
when a configured server is provisioned from a machine without them; an existing
settings file is left alone. `backups_enabled: false` switches it off too.

## Running it

```sh
systemctl start fixwell-backup.service    # a run now
journalctl -u fixwell-backup.service      # its output
systemctl list-timers fixwell-backup.timer
fixwell-restore <project>_<volume>        # into a new volume
```

The unit fails when a run is not complete, which includes a run while no project
has opted in yet ("nothing to back up"). A volume of a project that was removed
keeps its label and goes stale: remove it, or every later run is incomplete.
