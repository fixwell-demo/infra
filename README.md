# Fixwell infrastructure

[![CI](https://github.com/fixwell-demo/infra/actions/workflows/ci.yml/badge.svg)](https://github.com/fixwell-demo/infra/actions/workflows/ci.yml)

The server behind the Fixwell demo lab as code: Terraform, Ansible, Docker Compose, Traefik, Cloudflare, backups.

Fixwell is a fictional company. This is a working demo lab by Andrei Hurjui; all
data is made up.

## What it covers

The server is running: it is created by the Terraform code, configured by the
Ansible roles, and serves <https://whoami.fixwelldemo.com/> through Traefik and
Cloudflare. That page is deployed the way every project is, as described in
[docs/deploying-a-project.md](docs/deploying-a-project.md). The table under
"Demonstrated features" shows what is live. The nightly backup runs on the server
against an S3-compatible bucket, and a restore from it has been checked row by row.

The full scope:

- **Terraform** for the server, firewall and DNS
- **Ansible** for hardening and Docker
- **Traefik** as the reverse proxy with automatic TLS, security headers and rate limits
- **Cloudflare** in front (DNS, proxy, WAF rules)
- Nightly encrypted **backups** with a tested restore

## Demonstrated features

| Feature | Status |
|---|---|
| Server, firewall and DNS as Terraform code | live |
| Server hardening and Docker with Ansible | live |
| Cloudflare DNS, proxy and WAF rules as code | planned |
| Traefik reverse proxy with automatic TLS and security headers | live |
| Nightly encrypted backups with a tested restore | live |

`showcase.yml` lists each feature with its live address, how to try it, and where
its source and tests are.

## Cloudflare

Managed in `terraform/`:

- DNS: a proxied A record for the apex and each host.
- TLS: Full (strict) to the origin, TLS 1.2 or later, TLS 1.3, HTTP redirected and rewritten to HTTPS.
- WAF: block secret and dump paths, `/xmlrpc.php` and scanner user agents; rate limit the WordPress login paths per address.

Apply the strict TLS mode only once the server presents a publicly trusted
certificate; with a self-signed one, set `cloudflare_ssl_mode` to `full`. Planning
and applying need `CLOUDFLARE_TERRAFORM_TOKEN`. If the zone already has custom or
rate limiting rules made in the dashboard, import their rulesets first.

## Layout

| Path | Contents |
|---|---|
| `terraform/` | Server, firewall, DNS records, Cloudflare TLS settings and WAF rules, with tests |
| `ansible/` | Playbook, roles (base, docker, traefik, deploy, backups), Molecule test and example inventory |
| `traefik/` | Reverse proxy stack, its middlewares and the header test ([details](traefik/README.md)) |
| `docs/` | [How a project is deployed onto the server](docs/deploying-a-project.md) |
| `backups/` | Nightly backup and restore scripts with a restore test ([details](backups/README.md)), installed by the [`backups` role](ansible/roles/backups/README.md) |
| `examples/whoami/` | The smallest project that can be deployed, registered as `whoami` |
| `examples/backup-demo/` | A database that opts into the nightly backup and reset, with no route, registered as `backup-demo` |
| `tools/compose.yml` | Pinned images for Terraform, tflint, Trivy and gitleaks |
| `Makefile` | Entry point for every check, used locally and in CI |
| `.github/` | CI workflow and Dependabot settings |

## Running the checks

You need Docker (with Compose), make, git and Python 3.12. Then:

```sh
make check
```

It checks Terraform formatting, validates, tests (with mocked providers) and lints
the Terraform code, lints the Ansible code, scans for insecure configuration and
committed secrets, and audits the Python dependencies. It needs no credentials. `make` on its own lists the
single targets.

```sh
make test
```

starts the Traefik stack on local ports with a sample service behind it and checks
the redirect to HTTPS, the no-index and security headers, the rate limit, and that
the dashboard and the Docker socket are not exposed. It removes the stack afterwards.

`make test` also runs `make test-deploy-policy`, which needs Docker Compose 5 or later and jq: it checks which
Compose files the server's deploy script accepts, without starting containers.

`make test` also runs `make test-backup`, which backs up a seeded PostgreSQL database
to a local S3 server, destroys it, restores it and compares the rows.

`make test` also runs `make test-backup-demo`, which runs the reset and backup services of
[`examples/backup-demo`](examples/backup-demo/deploy/compose.yml) against its own database.

`make test` also runs `make test-ansible`, which applies the Ansible roles to a
throwaway Ubuntu 24.04 container (privileged, with systemd and its own Docker),
applies them again to prove nothing changes, and checks SSH, the firewall,
fail2ban, Docker and Traefik inside it. It then deploys a sample project over SSH,
breaks it on purpose to check the rollback, and runs the nightly reset. Last it
backs that project up to an S3 server inside the container and restores it.

## Provisioning

These need real tokens in `.env` and `terraform/backend.hcl` (copied from
`terraform/backend.example.hcl`):

- `make tf-init` connects Terraform to the remote state.
- `make tf-plan` saves a plan; `make tf-apply` applies that saved plan and nothing else.
- `make inventory` writes the Ansible inventory from the Terraform outputs.
- `make provision` runs the Ansible playbook against that server
  (`ARGS='--check --diff'` passes arguments to `ansible-playbook`).

The administrator name and SSH key are installed on first boot only. Changing
either variable later does not change the server; rotate keys with Ansible.

[Deploying a project](docs/deploying-a-project.md) is the contract for everything
that runs on the server.

## Configuration

Settings come from environment variables. `.env.example` lists the names; real
values go in `.env`, which is gitignored. No secret is stored in this repository.

## Licence

MIT
