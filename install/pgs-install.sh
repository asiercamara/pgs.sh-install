#!/usr/bin/env bash

# Copyright (c) 2021-2026 community-scripts ORG
# Author: Asier
# License: MIT | https://github.com/community-scripts/ProxmoxVE/raw/main/LICENSE
# Source: https://pico.sh/pgs | Github: https://github.com/picosh/pico

source /dev/stdin <<<"$FUNCTIONS_FILE_PATH"
color
verb_ip6
catch_errors
setting_up_container
network_check
update_os

msg_info "Installing Dependencies"
$STD apt install -y \
  sqlite3 \
  openssh-client \
  jq
msg_ok "Installed Dependencies"

if [[ -z "${PGS_DOMAIN:-}" ]]; then
  read -r -p "${TAB3}Base domain for the sites (e.g. pgs.example.com): " PGS_DOMAIN || PGS_DOMAIN=""
fi
PGS_DOMAIN="${PGS_DOMAIN,,}"
PGS_DOMAIN="${PGS_DOMAIN#http://}"
PGS_DOMAIN="${PGS_DOMAIN#https://}"
PGS_DOMAIN="${PGS_DOMAIN%%/*}"
if [[ -z "$PGS_DOMAIN" ]]; then
  msg_error "A base domain is required (set PGS_DOMAIN or answer the prompt)"
  exit 1
fi

# Latest GitHub Release, not the newest tag: the short-lived date tags
# (v2026.08.*) sort above every v4.x. See pgs_check_release in ct/pgs.sh.
PGS_TAG="$(get_latest_github_release "picosh/pico" false)"
fetch_and_deploy_gh_tag "pgs" "picosh/pico" "$PGS_TAG" "/opt/pgs"
GO_VERSION="$(awk '/^go /{print $2; exit}' /opt/pgs/go.mod)" setup_go

msg_info "Building pgs (this can take a few minutes)"
cd /opt/pgs || exit
export CGO_ENABLED=0
$STD go build -trimpath -ldflags "-s -w" -o /opt/pgs/pgs ./cmd/pgs/standalone
$STD go clean -cache -modcache
msg_ok "Built pgs"

msg_info "Configuring pgs"
id pgs &>/dev/null || useradd --system --home-dir /var/lib/pgs --shell /usr/sbin/nologin pgs
mkdir -p /var/lib/pgs/{storage,ssh_data,backups} /etc/pgs
# pgs resolves its SSH host key relative to its working directory (/opt/pgs).
# Keeping the real directory in /var/lib/pgs means updates never rotate it.
# A real directory there would swallow the link instead of being replaced by it.
if [[ -d /opt/pgs/ssh_data && ! -L /opt/pgs/ssh_data ]]; then rm -rf /opt/pgs/ssh_data; fi
ln -sfn /var/lib/pgs/ssh_data /opt/pgs/ssh_data
cat <<EOF >/etc/pgs/pgs.env
# Sites are served at https://<user>-<project>.${PGS_DOMAIN}
# (or https://<user>.${PGS_DOMAIN} when the project is named like the user)
PGS_DOMAIN=${PGS_DOMAIN}
# TLS is terminated by the reverse proxy; this only affects generated URLs and cookies.
PGS_PROTOCOL=https
PGS_WEB_PORT=3000
PGS_SSH_PORT=2222
# Prometheus metrics: empty disables them. Set e.g. 9222 to expose /metrics
# (it binds on all interfaces, unauthenticated).
PGS_PROM_PORT=
STORAGE_ADAPTER=fs
FS_STORAGE_DIR=/var/lib/pgs/storage
DATABASE_URL=/var/lib/pgs/pgs.sqlite3
PGS_CACHE_TTL=600s
EOF
chown -R pgs:pgs /var/lib/pgs
chown root:pgs /etc/pgs/pgs.env
chmod 640 /etc/pgs/pgs.env
msg_ok "Configured pgs"

msg_info "Installing pgs-user helper"
cat <<'HELPER' >/usr/local/bin/pgs-user
#!/usr/bin/env bash
# pgs-user - manage users of a standalone pgs instance.
#
# Upstream "pgs init" only works for the first account (it always attaches the
# access flag to user id 1) and leaves the default quota of 50 MB per user and
# 10 MB per file. This helper writes the same rows directly with explicit limits.
set -euo pipefail

ENV_FILE=/etc/pgs/pgs.env
DB=/var/lib/pgs/pgs.sqlite3
if [[ -r "$ENV_FILE" ]]; then
  _db="$(sed -n 's/^DATABASE_URL=//p' "$ENV_FILE" | tail -n1)"
  [[ -n "$_db" ]] && DB="$_db"
fi
DEFAULT_STORAGE_MB="${PGS_STORAGE_MAX_MB:-10000}"
DEFAULT_FILE_MB="${PGS_FILE_MAX_MB:-100}"
MB=1000000 # pgs counts 1 MB as 1000*1000 bytes

die() {
  echo "error: $*" >&2
  exit 1
}

usage() {
  cat <<EOF
Usage: pgs-user <command> [args]

  add    <name> <public key>          create a user (limits: ${DEFAULT_STORAGE_MB} MB total, ${DEFAULT_FILE_MB} MB per file)
  addkey <name> <public key>          add another SSH key to a user
  limits <name> <storage MB> [file MB]  change a user's quota
  del    <name>                       delete a user without projects
  list                                show users, keys, quotas and projects

Names: lowercase letters and digits only ("-" separates user and project in URLs).
Defaults can be overridden with PGS_STORAGE_MAX_MB and PGS_FILE_MAX_MB.
EOF
}

# sql [sqlite3 options...] "<statements>"  - options must precede the database file.
sql() {
  [[ -f "$DB" ]] || die "database $DB not found (is the pgs service running?)"
  local opts=() stmt="${*: -1}"
  (($# > 1)) && opts=("${@:1:$#-1}")
  # The service keeps the database open; wait for its locks instead of failing at once.
  local run=(sqlite3 -bail "${opts[@]}" -cmd ".timeout 5000" -cmd "PRAGMA foreign_keys=ON;" "$DB" "$stmt")
  # Run as the service user so SQLite never leaves root-owned journal files behind.
  if [[ $EUID -eq 0 ]]; then
    runuser -u pgs -- "${run[@]}"
  else
    "${run[@]}"
  fi
}

esc() { printf '%s' "${1//\'/\'\'}"; }

check_name() {
  [[ "${1:-}" =~ ^[a-z0-9]{1,30}$ ]] || die "invalid name '${1:-}' (use a-z and 0-9 only)"
}

check_mb() {
  [[ "${1:-}" =~ ^[0-9]+$ && "$1" -gt 0 ]] || die "invalid size '${1:-}' (positive MB)"
}

user_id() {
  sql "SELECT id FROM app_users WHERE name='$1';"
}

key_owner() {
  sql "SELECT u.name FROM public_keys k JOIN app_users u ON u.id = k.user_id WHERE k.public_key='$(esc "$1")';"
}

parse_key() {
  KEY_TYPE="" KEY_B64="" KEY_COMMENT=""
  read -r KEY_TYPE KEY_B64 KEY_COMMENT <<<"$*"
  [[ -n "$KEY_TYPE" && -n "$KEY_B64" ]] || die "missing public key"
  ssh-keygen -l -f - <<<"$KEY_TYPE $KEY_B64" >/dev/null 2>&1 || die "not a valid SSH public key"
  KEY_TEXT="$KEY_TYPE $KEY_B64"
  KEY_COMMENT="${KEY_COMMENT:-main}"
}

flags_json() {
  printf '{"storage_max":%d,"file_max":%d}' "$(($1 * MB))" "$(($2 * MB))"
}

cmd="${1:-}"
shift || true

case "$cmd" in
add)
  name="${1:-}"
  check_name "$name"
  shift
  parse_key "$@"
  check_mb "$DEFAULT_STORAGE_MB"
  check_mb "$DEFAULT_FILE_MB"
  [[ -z "$(user_id "$name")" ]] || die "user '$name' already exists (use addkey)"
  owner="$(key_owner "$KEY_TEXT")"
  [[ -z "$owner" ]] || die "that key already belongs to '$owner'"
  sql "BEGIN;
INSERT INTO app_users (name) VALUES ('$name');
INSERT INTO public_keys (user_id, name, public_key)
  VALUES ((SELECT id FROM app_users WHERE name='$name'), '$(esc "$KEY_COMMENT")', '$(esc "$KEY_TEXT")');
INSERT INTO feature_flags (user_id, name, expires_at, data)
  VALUES ((SELECT id FROM app_users WHERE name='$name'), 'plus', '2100-01-01', '$(flags_json "$DEFAULT_STORAGE_MB" "$DEFAULT_FILE_MB")');
COMMIT;"
  echo "Created '$name' (${DEFAULT_STORAGE_MB} MB total, ${DEFAULT_FILE_MB} MB per file)"
  ;;
addkey)
  name="${1:-}"
  check_name "$name"
  shift
  parse_key "$@"
  uid="$(user_id "$name")"
  [[ -n "$uid" ]] || die "user '$name' not found"
  owner="$(key_owner "$KEY_TEXT")"
  [[ -z "$owner" ]] || die "that key already belongs to '$owner'"
  sql "INSERT INTO public_keys (user_id, name, public_key) VALUES ($uid, '$(esc "$KEY_COMMENT")', '$(esc "$KEY_TEXT")');"
  echo "Added key '$KEY_COMMENT' to '$name'"
  ;;
limits)
  name="${1:-}"
  storage="${2:-}"
  file="${3:-$DEFAULT_FILE_MB}"
  check_name "$name"
  check_mb "$storage"
  check_mb "$file"
  uid="$(user_id "$name")"
  [[ -n "$uid" ]] || die "user '$name' not found"
  sql "UPDATE feature_flags SET data='$(flags_json "$storage" "$file")' WHERE user_id=$uid AND name='plus';"
  echo "'$name': ${storage} MB total, ${file} MB per file"
  ;;
del)
  name="${1:-}"
  check_name "$name"
  uid="$(user_id "$name")"
  [[ -n "$uid" ]] || die "user '$name' not found"
  projects="$(sql "SELECT count(*) FROM projects WHERE user_id=$uid;")"
  [[ "$projects" == "0" ]] || die "'$name' still has $projects project(s); remove them first with: ssh <pgs-host> rm <project> --write"
  sql "DELETE FROM app_users WHERE id=$uid;"
  echo "Deleted '$name'"
  ;;
list)
  sql -header -column "SELECT u.name AS user,
  (SELECT count(*) FROM public_keys k WHERE k.user_id = u.id) AS keys,
  CAST(json_extract(CAST(f.data AS TEXT), '\$.storage_max') / $MB AS INTEGER) AS storage_mb,
  CAST(json_extract(CAST(f.data AS TEXT), '\$.file_max') / $MB AS INTEGER) AS file_mb,
  (SELECT count(*) FROM projects p WHERE p.user_id = u.id) AS projects
FROM app_users u
LEFT JOIN feature_flags f ON f.user_id = u.id AND f.name = 'plus'
ORDER BY u.name;"
  ;;
-h | --help | help | "")
  usage
  ;;
*)
  usage
  exit 1
  ;;
esac
HELPER
chmod 755 /usr/local/bin/pgs-user
msg_ok "Installed pgs-user helper"

msg_info "Creating Service"
cat <<EOF >/etc/systemd/system/pgs.service
[Unit]
Description=pgs - static site hosting over SSH
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=pgs
Group=pgs
WorkingDirectory=/opt/pgs
EnvironmentFile=/etc/pgs/pgs.env
ExecStart=/opt/pgs/pgs
Restart=on-failure
RestartSec=5
NoNewPrivileges=true
ProtectSystem=strict
ReadWritePaths=/var/lib/pgs
ProtectHome=true
PrivateTmp=true

[Install]
WantedBy=multi-user.target
EOF
systemctl enable -q --now pgs
msg_ok "Created Service"

msg_info "Waiting for pgs to initialise its database"
for _ in {1..30}; do
  if runuser -u pgs -- sqlite3 /var/lib/pgs/pgs.sqlite3 "SELECT 1 FROM app_users LIMIT 1;" >/dev/null 2>&1; then
    break
  fi
  sleep 1
done
runuser -u pgs -- sqlite3 /var/lib/pgs/pgs.sqlite3 "SELECT 1 FROM app_users LIMIT 1;" >/dev/null 2>&1 || {
  msg_error "pgs did not create its database; check: journalctl -u pgs"
  exit 1
}
msg_ok "pgs is running"

motd_ssh
customize
cleanup_lxc
