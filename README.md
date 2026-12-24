# Fixwell infrastructure

The server behind the Fixwell demo lab as code: Terraform, Ansible, Docker Compose, Traefik, Cloudflare, backups.

Part of the **Fixwell demo lab** by Andrei Hurjui. Fixwell is a fictional company
and all data is made up.

## What is in here

- **Terraform** for the server, firewall and DNS
- **Ansible** for hardening and Docker
- **Traefik** as the reverse proxy with automatic TLS, security headers and rate limits
- **Cloudflare** in front (DNS, proxy, WAF rules)
- Nightly encrypted **backups** with a tested restore

## Demonstrated features

| Feature | Status |
|---|---|
| Server, firewall and DNS as Terraform code | planned |
| Server hardening and Docker with Ansible | planned |
| Cloudflare DNS, proxy and WAF rules as code | planned |
| Traefik reverse proxy with automatic TLS and security headers | planned |
| Nightly encrypted backups with a tested restore | planned |

`showcase.yml` lists each feature with its live address, how to try it, and where
its source and tests are.

## Running it locally

Coming with the first slice: one command to start it and one to run all tests.

## Configuration

Settings come from environment variables. Copy `.env.example` to `.env` and fill it
in. No secret is stored in this repository.

## Licence

MIT
