# Traefik

The edge proxy: TLS, routing by Docker label, and the middlewares every route gets
(no-index, security headers, rate limit).

| File | What it is |
|---|---|
| `compose.yml` | Traefik and the Docker socket proxy, used everywhere |
| `compose.prod.yml` | server additions: wildcard certificate over DNS-01 |
| `compose.local.yml` | laptop and CI additions: high ports and a `whoami` service |
| `traefik.yml` | static configuration |
| `dynamic/middlewares.yml` | middlewares, the catch-all 404 and the dashboard routes |
| `dynamic-prod/tls-wildcard.yml` | default certificate and TLS options |
| `tests/headers.sh` | starts the local stack, checks it, removes it |

## Run locally

From the repository root. No token is needed; the certificate is self-signed.

```sh
docker network create edge   # once
docker compose -f traefik/compose.yml -f traefik/compose.local.yml up -d --wait
curl -ik --resolve whoami.localhost:18443:127.0.0.1 https://whoami.localhost:18443/
docker compose -f traefik/compose.yml -f traefik/compose.local.yml down -v
```

On Linux, first `export DOCKER_GID=$(stat -c %g /var/run/docker.sock)`. The socket
proxy runs unprivileged and needs that group. Docker Desktop works with the default.

## Test

```sh
bash traefik/tests/headers.sh
```

It refuses to run while the local stack is up.

## On the server

```sh
docker compose -f compose.yml -f compose.prod.yml up -d --wait
```

It needs the `edge` network and, in the environment or an `.env` file next to the
Compose files:

| Variable | Value |
|---|---|
| `CF_DNS_API_TOKEN` | Cloudflare token with Zone Read and DNS Edit on the zone (the root `.env.example` calls it `CLOUDFLARE_API_TOKEN`) |
| `ACME_EMAIL` | address of the ACME account |
| `DOCKER_GID` | `stat -c %g /var/run/docker.sock` on the server |

The stack refuses to start when one is missing.

## Publishing a service

Join the `edge` network and copy the labels of `whoami` in `compose.local.yml`.
The global middlewares apply without being listed. Add `csp-baseline@file` only if
the service sends no `Content-Security-Policy` of its own.

## Dashboard

Published on the server's loopback only:

```sh
ssh -L 8080:127.0.0.1:8080 <user>@<server>
```

Then open <http://127.0.0.1:8080/dashboard/>. It has no login, and containers on the
`edge` network can also reach port 8080, so attach only trusted services to it.

## Rate limit and Cloudflare

Behind Cloudflare each visitor has their own limit. Requests that reach the server
directly all share one limit, so the server firewall should accept ports 80 and 443
from Cloudflare only. The Cloudflare ranges are listed in `traefik.yml`.

Point only A records at the server. Docker hands IPv6 connections to a container
on an IPv4 network with the bridge gateway as their source, so Traefik would not
recognise Cloudflare and those visitors would share one limit too. Cloudflare still
serves visitors over IPv6 at its edge.
