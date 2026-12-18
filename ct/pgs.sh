#!/usr/bin/env bash
_cs_boot="${COMMUNITY_SCRIPTS_CORE_DIR:-$(dirname "${BASH_SOURCE[0]}")/../../core}/core/build.func"
source "$_cs_boot" 2>/dev/null || source <(curl -fsSL "${COMMUNITY_SCRIPTS_CORE_URL:-https://raw.githubusercontent.com/community-scripts/core/main}/core/build.func")
# Copyright (c) 2021-2026 community-scripts ORG
# Author: Asier
# License: MIT | https://github.com/community-scripts/ProxmoxVE/raw/main/LICENSE
# Source: https://pico.sh/pgs | Github: https://github.com/picosh/pico

APP="pgs"
var_tags="${var_tags:-webserver;static-sites}"
var_cpu="${var_cpu:-2}"
var_ram="${var_ram:-2048}"
var_disk="${var_disk:-8}"
var_os="${var_os:-debian}"
var_version="${var_version:-13}"
var_arm64="${var_arm64:-yes}"
var_unprivileged="${var_unprivileged:-1}"

# The engine only hosts banners for its own apps, so looking up one for pgs
# prints two curl 404s per header_info call. Skip the lookup: header_info then
# draws its generic banner, the same one it fell back to after the 404s.
get_header() { return 1; }

header_info "$APP"
variables
color
catch_errors

PGS_REPO="picosh/pico"

# Follow the latest GitHub Release, not the newest tag. picosh/pico briefly
# pushed date tags (v2026.08.24.1, v2026.08.30.1) between v4.0.4 and v4.1.0
# and then went back to semver; sort -V ranks v2026.* above every v4.x, so a
# tag-based check would stay on those forever. Only the vX.Y.Z tags are
# published as releases.
pgs_check_release() {
  local latest current=""
  msg_info "Checking for update: ${APP}"
  latest="$(get_latest_github_release "$PGS_REPO" false)" || {
    msg_error "Could not read the latest release of ${PGS_REPO}"
    return 22
  }
  [[ -f ~/.pgs ]] && current="$(<~/.pgs)"
  if [[ "$latest" != "$current" ]]; then
    CHECK_UPDATE_RELEASE="$latest"
    msg_ok "Update available: ${APP} ${current:-not installed} → ${latest}"
    return 0
  fi
  msg_ok "No update available: ${APP} (${latest})"
  return 1
}

function update_script() {
  header_info
  check_container_storage
  check_container_resources

  if [[ ! -x /opt/pgs/pgs ]]; then
    msg_error "No ${APP} Installation Found!"
    exit
  fi

  if pgs_check_release; then
    local previous=""
    [[ -f ~/.pgs ]] && previous="$(<~/.pgs)"
    local web_port
    web_port="$(sed -n 's/^PGS_WEB_PORT=//p' /etc/pgs/pgs.env 2>/dev/null | tail -n1 || true)"
    web_port="${web_port:-3000}"

    # Build the new release next to the live one (/opt/pgs.new). The running
    # service is only touched once a working binary exists, and the previous
    # tree stays in /opt/pgs.old for a manual rollback.
    rm -rf /opt/pgs.new
    fetch_and_deploy_gh_tag "pgs" "$PGS_REPO" "$CHECK_UPDATE_RELEASE" "/opt/pgs.new"
    # fetch_and_deploy_gh_tag writes the new version to ~/.pgs as soon as the
    # tarball is unpacked. Put the old one back until the new release is live:
    # otherwise any failure below (setup_go, backup...) would leave ~/.pgs
    # claiming the new version and every later `update` would skip it.
    if [[ -n "$previous" ]]; then echo "$previous" >~/.pgs; else rm -f ~/.pgs; fi
    GO_VERSION="$(awk '/^go /{print $2; exit}' /opt/pgs.new/go.mod)" setup_go

    msg_info "Building pgs ${CHECK_UPDATE_RELEASE}"
    cd /opt/pgs.new || exit
    export CGO_ENABLED=0
    local built=1
    $STD go build -trimpath -ldflags "-s -w" -o /opt/pgs.new/pgs ./cmd/pgs/standalone || built=0
    # Drop the build caches either way; they take hundreds of MB on a small disk.
    $STD go clean -cache -modcache || true
    if ((!built)); then
      cd / && rm -rf /opt/pgs.new
      msg_error "Build failed - pgs ${previous} is still running unchanged"
      exit 1
    fi
    # pgs resolves its SSH host key relative to its working directory.
    if [[ -d /opt/pgs.new/ssh_data && ! -L /opt/pgs.new/ssh_data ]]; then rm -rf /opt/pgs.new/ssh_data; fi
    ln -sfn /var/lib/pgs/ssh_data /opt/pgs.new/ssh_data
    cd / || exit
    msg_ok "Built pgs ${CHECK_UPDATE_RELEASE}"

    msg_info "Stopping Service"
    systemctl stop pgs
    msg_ok "Stopped Service"

    msg_info "Backing up database"
    install -d -o pgs -g pgs /var/lib/pgs/backups
    local backup
    backup="/var/lib/pgs/backups/pgs-$(date +%Y%m%d-%H%M%S).sqlite3"
    # The service is already stopped: a failure here must bring it back up.
    if ! $STD runuser -u pgs -- sqlite3 /var/lib/pgs/pgs.sqlite3 ".backup $backup"; then
      rm -f "$backup"
      rm -rf /opt/pgs.new
      systemctl start pgs || true
      msg_error "Database backup failed (disk full?) - pgs ${previous} restarted unchanged"
      exit 1
    fi
    find /var/lib/pgs/backups -name 'pgs-*.sqlite3' -printf '%T@ %p\n' | sort -rn | tail -n +6 | cut -d' ' -f2- | xargs -r rm -f
    msg_ok "Backed up database"

    msg_info "Switching to ${CHECK_UPDATE_RELEASE}"
    rm -rf /opt/pgs.old
    mv /opt/pgs /opt/pgs.old
    mv /opt/pgs.new /opt/pgs
    msg_ok "Switched to ${CHECK_UPDATE_RELEASE}"

    msg_info "Starting Service"
    systemctl start pgs || true
    # Healthy = still active and answering HTTP (any status) within 20s.
    local healthy=0
    for _ in {1..20}; do
      sleep 1
      systemctl is-active --quiet pgs || break
      if curl -s -o /dev/null --max-time 2 "http://127.0.0.1:${web_port}/"; then
        healthy=1
        break
      fi
    done
    if ((!healthy)); then
      systemctl stop pgs || true
      rm -rf /opt/pgs
      mv /opt/pgs.old /opt/pgs
      systemctl start pgs
      msg_error "${CHECK_UPDATE_RELEASE} did not start - rolled back to ${previous} (see: journalctl -u pgs). If the new version migrated the database, restore ${backup}"
      exit 1
    fi
    echo "$CHECK_UPDATE_RELEASE" >~/.pgs
    msg_ok "Started Service"
    msg_ok "Updated successfully!"
  fi
  exit
}

start
build_container
description

msg_ok "Completed successfully!\n"
echo -e "${CREATING}${GN}${APP} setup has been successfully initialized!${CL}"
echo -e "${INFO}${YW}HTTP (point Nginx Proxy Manager here):${CL}"
echo -e "${GATEWAY}${BGN}http://${IP}:3000${CL}"
echo -e "${INFO}${YW}SSH upload endpoint (rsync/scp/sftp):${CL}"
echo -e "${GATEWAY}${BGN}ssh -p 2222 ${IP}${CL}"
echo -e "${INFO}${YW}Create your user inside the container (paste your public key):${CL}"
echo -e "${TAB}${BGN}pgs-user add <name> \"ssh-ed25519 AAAA... you@host\"${CL}"
