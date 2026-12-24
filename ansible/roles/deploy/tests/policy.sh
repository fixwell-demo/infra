#!/usr/bin/env bash
# Feeds Compose files to `fixwell-deploy --check` and asserts what it accepts and
# refuses. It needs Docker Compose 5 or later and jq; no container is started.
set -uo pipefail

cd "$(dirname "$0")" || exit 1
deploy=../files/fixwell-deploy
sha=0123456789abcdef0123456789abcdef01234567
failures=0
big=$(mktemp)
other_env=$(mktemp)
env_case=$(mktemp)
trap 'rm -f "$big" "$other_env" "$env_case"' EXIT

report() {
	local ok=$1 name=$2 output=$3
	if [ "$ok" = 0 ]; then
		echo "ok    $name"
	else
		echo "FAIL  $name"
		printf '%s\n' "$output" | sed 's/^/        /'
		failures=$((failures + 1))
	fi
}

# accepts <name> <file> [<project> <host>]
accepts() {
	local name=$1 file=$2 output
	shift 2
	output=$(bash "$deploy" --check "$@" <"$file" 2>&1)
	report $? "$name" "$output"
}

# expect <status> <reason> <name> <stdin> <arguments of fixwell-deploy>...
expect() {
	local status=$1 reason=$2 name=$3 input=$4 output got
	shift 4
	output=$(bash "$deploy" "$@" <"$input" 2>&1)
	got=$?
	[ "$got" -eq "$status" ] && grep -qF -- "$reason" <<<"$output"
	report $? "$name" "exit $got: $output"
}

rejects() {
	expect 65 "$2" "rejects $1" "fixtures/$1.yml" --check
}

accepts "accepts a web service with a database" fixtures/accept.yml
accepts "accepts a project that opts into backups" fixtures/accept-backup.yml
accepts "accepts the example project" ../../../../examples/whoami/deploy/compose.yml whoami whoami.fixwelldemo.com
# It has no route, hence the empty host.
accepts "accepts the backup example" ../../../../examples/backup-demo/deploy/compose.yml backup-demo ""
expect 65 'traefik.http.routers.demo.rule" is not allowed' "rejects a router in a project with no hosts" \
	fixtures/accept.yml --check demo ""

rejects privileged "service web: privileged is not allowed"
rejects network-host "service web: network_mode host is not allowed"
rejects pid-host "service web: pid host is not allowed"
rejects cap-add "service web: cap_add is not allowed"
rejects device "service web: devices are not allowed"
rejects seccomp "service web: security_opt seccomp:unconfined is not allowed"
rejects ports "service web: published ports are not allowed"
rejects bind-root "service web: bind mounts are not allowed"
rejects bind-socket "service web: bind mounts are not allowed"
rejects volumes-from "service web: volumes_from is not allowed"
rejects external-network "network other: the only external network allowed is edge"
# The file has to exist: an env_file that does not is an error of its own.
printf 'OTHER=1\n' >"$other_env"
sed "s|OTHER_ENV_FILE|$other_env|" fixtures/env-file.yml >"$env_case"
expect 65 "service web: env_file may only be the .env of the project" "rejects env-file" "$env_case" --check

{
	printf 'services:\n  web:\n    image: traefik/whoami:v1.12.0\n# '
	head -c 70000 /dev/zero | tr '\0' x
} >"$big"
expect 65 "larger than 65536 bytes" "rejects input larger than the limit" "$big" --check

usage="usage: fixwell-deploy"
expect 64 "$usage" "rejects a project with shell characters" fixtures/accept.yml "hub; id" "$sha"
expect 64 "$usage" "rejects a sha of 39 characters" fixtures/accept.yml demo "${sha:1}"
expect 64 "$usage" "rejects an uppercase sha" fixtures/accept.yml demo "$(tr a-f A-F <<<"$sha")"
expect 64 "$usage" "rejects a sha followed by another word" fixtures/accept.yml demo "$sha id"
expect 64 "$usage" "rejects a sha followed by a newline" fixtures/accept.yml demo "$sha"$'\nid'
expect 64 "$usage" "rejects an empty sha" fixtures/accept.yml demo ""
expect 64 "$usage" "rejects a third argument" fixtures/accept.yml demo "$sha" extra
expect 64 "unknown project" "rejects an unknown project" fixtures/accept.yml nosuchproject "$sha"

for name in traefik backups; do
	reserved="the name $name is reserved for the server"
	expect 64 "$reserved" "rejects a deploy of $name" fixtures/accept.yml "$name" "$sha"
	expect 64 "$reserved" "rejects a check of $name" fixtures/accept.yml --check "$name"
	expect 64 "$reserved" "rejects a recovery of $name" fixtures/accept.yml --recover "$name"
done

rejects volume-two-labelled "only one volume may carry the label fixwell.backup=true"
rejects hidden-profile "service tool: privileged is not allowed"
rejects volume-bind-driver "volume data: drivers and options are not allowed"
rejects volume-label "volume dump: the only label allowed is fixwell.backup=true"
rejects volume-label-value "volume dump: the only label allowed is fixwell.backup=true"
rejects volume-foreign-name "volume data: a custom name is not allowed"
rejects network-foreign-name "network internal: a custom name is not allowed"
rejects build 'service web: the key "build" is not allowed'
rejects post-start 'service web: the key "post_start" is not allowed'
rejects config-file 'top-level "configs" is not allowed'
rejects api-socket 'service web: the key "use_api_socket" is not allowed'
rejects edge-name "service db: a service on edge must be named after the project"
rejects edge-web "service web: a service on edge must be named after the project"
rejects edge-net-raw "service demo: a service on edge must drop NET_RAW"
rejects edge-alias "service demo: network options (aliases, addresses) are not allowed"
rejects label-foreign-host 'traefik.http.routers.demo.rule" is not allowed'
rejects label-dashboard 'traefik.http.routers.demo.service" is not allowed'
rejects label-tcp 'traefik.tcp.routers.demo.rule" is not allowed'
rejects label-case 'Traefik.HTTP.Routers.demo.Rule" is not allowed'
rejects label-server-url 'loadbalancer.server.url" is not allowed'
rejects label-foreign-name 'traefik.http.routers.other.rule" is not allowed'
rejects label-no-rule "Traefik router demo has no rule"
rejects label-lookalike "label keys must be printable ASCII"

if [ "$failures" -gt 0 ]; then
	echo "$failures case(s) failed" >&2
	exit 1
fi
