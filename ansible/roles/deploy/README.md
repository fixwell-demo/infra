# deploy

The one way a project's CI can change the server. What a project has to provide is
in [docs/deploying-a-project.md](../../../docs/deploying-a-project.md).

## What it installs

| Thing | Where |
|---|---|
| User `fixwell-ci`: locked password, no groups | `/var/lib/fixwell-ci` |
| One key per project, each with `restrict` and a forced command | `/var/lib/fixwell-ci/.ssh/authorized_keys`, owned by root |
| A sudo rule for `fixwell-deploy` only | `/etc/sudoers.d/91-fixwell-deploy` |
| User `fixwell-check`, which parses received Compose files | |
| Deploy and reset scripts | `/usr/local/bin` |
| The host names each project may route | `/etc/fixwell-deploy/projects/<name>` |
| Project directory with an empty `.env` | `/opt/fixwell/<name>/` |
| Nightly reset | `fixwell-reset.timer` |

Projects are listed in `deploy_projects` in `group_vars/all.yml` (the fields are
described in `defaults/main.yml`). Removing one
takes away its key; its directory, containers and volumes stay.

## Trust model

Whoever holds a project's key can replace that project's containers with containers
of their choice. The script is there to stop that from becoming more:

- The Compose file is parsed by `docker compose config` as a user that cannot read
  the server's files or other projects. The policy is an allow list applied to the
  result, and that result is what gets installed.
- Volumes, networks, Traefik names and host names are tied to the project.
- A service on the shared network cannot use raw sockets.
- Images are pinned to the digest that was pulled, and images with Traefik labels
  of their own are refused.

What it does not limit: which image runs, how much disk, memory and CPU it uses,
and what it reaches over the network, including other containers on `edge`.

## Interrupted deploys

`compose.yml` and `.image-tag` change only after the images were pulled and
checked. From then until the health checks pass, the file `.deploying` in the
project directory marks the `.previous` files as the good version. The next deploy
and the nightly reset restore them first; `fixwell-deploy --recover <project>`
does the same by hand.

## Test

```sh
make test-deploy-policy   # which Compose files are accepted (Docker Compose 5 and jq)
make test-ansible         # deploys over SSH inside the Molecule target
```
