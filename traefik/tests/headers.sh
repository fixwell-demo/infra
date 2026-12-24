#!/usr/bin/env bash
# Starts the local edge stack, checks what it serves, and removes it again.
# Needs docker with compose v2 and curl 7.83 or newer. Works with bash 3.2.
# The check functions are called by name through check().
# shellcheck disable=SC2329
set -u
set -o pipefail

cd "$(dirname "$0")/.." || exit 1

PROJECT=fixwell-edge-local
HTTPS=https://whoami.localhost:18443
HTTP=http://whoami.localhost:18080
NOINDEX="noindex, nofollow, noarchive"
CSP_PART="frame-ancestors 'self'"

compose() {
  docker compose -p "$PROJECT" -f compose.yml -f compose.local.yml "$@"
}

request() {
  curl -sk --max-time 10 \
    --resolve whoami.localhost:18443:127.0.0.1 \
    --resolve whoami.localhost:18080:127.0.0.1 \
    --resolve unknown.localhost:18443:127.0.0.1 \
    "$@"
}

if [ -n "$(docker ps -aq --filter "label=com.docker.compose.project=$PROJECT")" ]; then
  echo "A $PROJECT stack already exists; remove it before running this test." >&2
  exit 1
fi

TMP=$(mktemp -d) || exit 1
CREATED_EDGE=0

cleanup() {
  compose down --volumes --remove-orphans --timeout 5 >/dev/null 2>&1
  if [ "$CREATED_EDGE" = 1 ]; then
    docker network rm edge >/dev/null 2>&1
  fi
  rm -rf "$TMP"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

if ! docker network inspect edge >/dev/null 2>&1; then
  docker network create edge >/dev/null || exit 1
  CREATED_EDGE=1
fi

# The socket proxy runs unprivileged and needs the group that owns the socket, as
# containers see it (Docker Desktop differs from what the host shows).
if [ -z "${DOCKER_GID:-}" ]; then
  image=$(compose config --images | grep -m 1 '^traefik:')
  DOCKER_GID=$(docker run --rm --network none --entrypoint stat \
    -v /var/run/docker.sock:/docker.sock:ro "$image" -c %g /docker.sock) || exit 1
fi
export DOCKER_GID

if ! compose up -d --wait --wait-timeout 120 >"$TMP/up.log" 2>&1; then
  cat "$TMP/up.log" >&2
  compose logs --tail 50 >&2
  exit 1
fi

# Healthy does not yet mean the Docker routes are loaded.
tries=0
until [ "$(request -o /dev/null -w '%{http_code}' "$HTTPS/")" = 200 ]; do
  tries=$((tries + 1))
  [ "$tries" -ge 30 ] && break
  sleep 1
done

FAILED=0
check() {
  local name=$1
  shift
  if "$@"; then
    echo "ok   $name"
  else
    echo "FAIL $name"
    FAILED=1
  fi
}

# Values of one response header of the saved 200 response.
header() {
  tr -d '\r' <"$TMP/headers" | awk -v name="$1" '
    tolower($0) ~ "^" name ":" { sub(/^[^:]*:[ \t]*/, ""); print }'
}

header_is() {
  [ "$(header "$1")" = "$2" ]
}

STATUS=$(request -D "$TMP/headers" -o "$TMP/body" -w '%{http_code}' "$HTTPS/")

http_redirects() {
  local result
  result=$(request -o /dev/null -w '%{http_code} %{redirect_url}' "$HTTP/")
  case $result in
    "301 https://"* | "308 https://"*) return 0 ;;
  esac
  return 1
}

ok_through_tls() {
  [ "$STATUS" = 200 ] && grep -q '^Hostname:' "$TMP/body"
}

csp_present() {
  case $(header content-security-policy) in
    *"$CSP_PART"*) return 0 ;;
  esac
  return 1
}

no_server_banner() {
  [ "$STATUS" = 200 ] && [ -z "$(header server)$(header x-powered-by)" ]
}

not_dashboard() {
  ! grep -Eqi '<title>traefik|"routers"|"entryPoints"|"rule":' "$1"
}

# A host with no service gets 404 on the dashboard and API paths; on a published
# host those paths belong to the service and never reach Traefik itself.
dashboard_not_public() {
  local path code location
  for path in /dashboard/ /api/rawdata; do
    code=$(request -o "$TMP/dash" -w '%{http_code}' "https://unknown.localhost:18443$path")
    [ "$code" = 404 ] && not_dashboard "$TMP/dash" || return 1

    code=$(request -o "$TMP/dash" -w '%{http_code}' "$HTTPS$path")
    [ "$code" = 200 ] && grep -q '^Hostname:' "$TMP/dash" && not_dashboard "$TMP/dash" || return 1

    # The redirect names port 443; follow it on the local HTTPS port.
    location=$(request -o /dev/null -w '%{redirect_url}' "$HTTP$path")
    [ "$location" = "https://whoami.localhost$path" ] || return 1
  done
}

unknown_host_404() {
  local result
  result=$(request -o /dev/null -w '%{http_code} %header{x-robots-tag}' https://unknown.localhost:18443/)
  case $result in
    "404 "?*) return 0 ;;
  esac
  return 1
}

admin_loopback_only() {
  local id
  id=$(compose ps -q traefik) && [ -n "$id" ] || return 1
  [ "$(docker port "$id" 8080)" = "127.0.0.1:18081" ] &&
    [ "$(request -o /dev/null -w '%{http_code}' http://127.0.0.1:18081/ping)" = 200 ]
}

spoofed_forwarded_for_ignored() {
  local echoed
  echoed=$(request -H 'X-Forwarded-For: 1.2.3.4' -H 'X_Forwarded_For: 1.2.3.4' "$HTTPS/" |
    grep -Ei '^x.forwarded.for:') || return 1
  case $echoed in
    *1.2.3.4*) return 1 ;;
  esac
}

# 400 requests over one curl process, each claiming a different client address. If
# the claim were believed, every request would have its own bucket and none get 429.
burst() {
  local i
  for ((i = 1; i <= 400; i++)); do
    [ "$i" -gt 1 ] && echo next
    cat <<CONFIG
url = "$HTTPS/"
resolve = "whoami.localhost:18443:127.0.0.1"
header = "X-Forwarded-For: 10.0.$((i / 256)).$((i % 256))"
insecure
silent
max-time = 20
output = "/dev/null"
write-out = "%{http_code} %header{x-robots-tag}\n"
CONFIG
  done >"$TMP/burst.conf"
  curl --parallel --parallel-max 100 --config "$TMP/burst.conf" >"$TMP/burst" 2>/dev/null
}

rate_limited() {
  grep -q '^200 ' "$TMP/burst" && grep -q '^429 ' "$TMP/burst" || return 1
  sleep 3
  [ "$(request -o /dev/null -w '%{http_code}' "$HTTPS/")" = 200 ]
}

socket_not_mounted() {
  local id mounts
  id=$(compose ps -q traefik) && [ -n "$id" ] || return 1
  mounts=$(docker inspect -f '{{range .Mounts}}{{.Source}} {{.Destination}}{{"\n"}}{{end}}' "$id") || return 1
  grep -q '/etc/traefik/traefik.yml' <<<"$mounts" && ! grep -q 'docker\.sock' <<<"$mounts"
}

headers_on_429() {
  grep -q '^429 ' "$TMP/burst" && ! grep -Eq '^429 *$' "$TMP/burst"
}

check "http redirects to https" http_redirects
check "200 through TLS" ok_through_tls
check "x-robots-tag" header_is x-robots-tag "$NOINDEX"
check "strict-transport-security" header_is strict-transport-security "max-age=31536000; includeSubDomains"
check "x-content-type-options" header_is x-content-type-options "nosniff"
check "referrer-policy" header_is referrer-policy "strict-origin-when-cross-origin"
check "x-frame-options" header_is x-frame-options "SAMEORIGIN"
check "permissions-policy" header_is permissions-policy "geolocation=(), camera=(), usb=()"
check "csp-baseline applied by label" csp_present
check "no server banner" no_server_banner
check "dashboard and API not public" dashboard_not_public
check "unknown host is a 404 with x-robots-tag" unknown_host_404
check "admin port is loopback only" admin_loopback_only
check "spoofed X-Forwarded-For ignored" spoofed_forwarded_for_ignored
burst
check "rate limit answers 429 and recovers" rate_limited
check "docker socket not mounted in traefik" socket_not_mounted
check "429 carries x-robots-tag" headers_on_429

exit "$FAILED"
