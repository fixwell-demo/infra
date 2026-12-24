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

While one of them is empty the scripts and units are installed, and:

- on a server without a settings file the timer is disabled, and the playbook says
  that backups are switched off;
- on a server that has one, the file and the timer are left as they are, and the
  playbook says which variables are missing. So provisioning from another machine
  does not switch a working backup off.

`backups_enabled: false` (`make provision ARGS='-e backups_enabled=false'`) is
what switches a configured backup off; the settings file stays.

## Running it

```sh
systemctl start fixwell-backup.service    # a run now
journalctl -u fixwell-backup.service      # its output
systemctl list-timers fixwell-backup.timer
fixwell-restore <project>_<volume>        # into a new volume
```

The service is ordered before `fixwell-reset.service`, so a reset that is due
waits for a running or queued backup. Its containers carry the label
`fixwell.backup.run=unit`; however a run ends (failure, timeout, `systemctl stop`),
what is left of them is stopped and removed.

`backups_dump_timeout_seconds` (240) limits one project's dump and
`backups_max_volume_mib` (1024) the size of one volume.

The unit fails when a run is not complete, which includes a run while no project
has opted in yet ("nothing to back up"). A volume of a project that was removed
keeps its label and goes stale: remove it, or every later run fails.
