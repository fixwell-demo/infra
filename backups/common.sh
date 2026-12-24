# shellcheck shell=bash
# Shared by fixwell-backup and fixwell-restore: the settings and the restic container.

SETTINGS="RESTIC_REPOSITORY RESTIC_PASSWORD AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY RESTIC_COMPRESSION"

# A value in the environment wins over the same name in the settings file. The file
# is parsed, not sourced, so a password may hold any character but a newline.
load_settings() {
  local file=${FIXWELL_BACKUP_ENV:-/opt/fixwell/backups/.env} line name value

  # Nothing stays exported: docker compose would hand it to the projects' own
  # files, where it would override their variables of the same name.
  for name in $SETTINGS; do
    export -n "${name?}"
  done

  if [ -f "$file" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
      line=${line%$'\r'}
      case $line in *=*) ;; *) continue ;; esac
      name=${line%%=*}
      value=${line#*=}
      case " $SETTINGS " in *" $name "*) ;; *) continue ;; esac
      case $value in
        \"*\") value=${value#\"} value=${value%\"} ;;
        \'*\') value=${value#\'} value=${value%\'} ;;
      esac
      [ -n "${!name:-}" ] || printf -v "$name" '%s' "$value"
    done <"$file"
  fi

  for name in RESTIC_REPOSITORY RESTIC_PASSWORD AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY; do
    if [ -z "${!name:-}" ]; then
      echo "$name is not set (in the environment or in $file)" >&2
      return 1
    fi
  done
}

# The image reference has one home: compose.restic.yml next to this file.
restic_image() {
  docker compose --env-file /dev/null -f "$(dirname "${BASH_SOURCE[0]}")/compose.restic.yml" config --images
}

# restic_run [docker run options] -- [restic arguments]
# Secrets are passed by name, so their values never appear on a command line.
restic_run() {
  local -a options=() network
  while [ "$1" != -- ]; do
    options[${#options[@]}]=$1
    shift
  done
  shift
  read -r -a network <<<"${FIXWELL_BACKUP_DOCKER_ARGS:---network bridge}"
  (
    export RESTIC_REPOSITORY RESTIC_PASSWORD AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY
    [ -z "${RESTIC_COMPRESSION:-}" ] || export RESTIC_COMPRESSION
    exec docker run --rm \
      --read-only --cap-drop ALL --security-opt no-new-privileges \
      --label "fixwell.backup.run=${FIXWELL_BACKUP_RUN:-manual}" \
      --tmpfs /tmp --tmpfs /cache -e RESTIC_CACHE_DIR=/cache \
      -e RESTIC_REPOSITORY -e RESTIC_PASSWORD -e RESTIC_COMPRESSION \
      -e AWS_ACCESS_KEY_ID -e AWS_SECRET_ACCESS_KEY \
      "${network[@]}" ${options[@]+"${options[@]}"} \
      "$RESTIC_IMAGE" "$@"
  )
}
