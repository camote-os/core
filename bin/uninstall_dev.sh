#!/usr/bin/env bash
set -euo pipefail

TARGET_ROOT="${CAMOTE_TARGET_ROOT:-/opt/camote}"
CAMOTE_USER="${CAMOTE_USER:-camote}"
CAMOTE_GROUP="${CAMOTE_GROUP:-camote}"
REMOVE_PACKAGES="${REMOVE_PACKAGES:-0}"

run_sudo() {
  if [ "${EUID}" -eq 0 ]; then
    "$@"
    return
  fi
  if [ -n "${PI_PASSWORD:-}" ]; then
    printf '%s\n' "${PI_PASSWORD}" | sudo -S -p '' "$@"
    return
  fi
  sudo "$@"
}

# Clean up OpenClaw addon if installed — target the real user (pi), not root.
OPENCLAW_USER="${SUDO_USER:-$(logname 2>/dev/null || whoami)}"
OPENCLAW_HOME="$(eval echo "~${OPENCLAW_USER}")"
if command -v openclaw &>/dev/null; then
  OC_UID="$(id -u "${OPENCLAW_USER}" 2>/dev/null || echo 1000)"

  # Helper: run a command as the OpenClaw user with D-Bus env vars.
  # Handles the PI_PASSWORD automation path that run_sudo supports.
  _oc_run() {
    local _oc_cmd=(sudo -u "${OPENCLAW_USER}" \
      XDG_RUNTIME_DIR="/run/user/${OC_UID}" \
      DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/${OC_UID}/bus" "$@")
    if [ "${EUID}" -eq 0 ]; then
      "${_oc_cmd[@]}"
      return
    fi
    if [ -n "${PI_PASSWORD:-}" ]; then
      printf '%s\n' "${PI_PASSWORD}" | sudo -S -p '' "${_oc_cmd[@]}"
      return
    fi
    "${_oc_cmd[@]}"
  }

  _oc_run systemctl --user disable --now openclaw-gateway 2>/dev/null || true
  run_sudo rm -f "${OPENCLAW_HOME}/.config/systemd/user/openclaw-gateway.service"
  _oc_run systemctl --user daemon-reload 2>/dev/null || true
  run_sudo rm -rf "${OPENCLAW_HOME}/.openclaw"
fi

run_sudo systemctl disable --now camote.service camote-firstboot.service camote-runtime-reset.service || true
run_sudo rm -f /etc/systemd/system/camote.service /etc/systemd/system/camote-firstboot.service /etc/systemd/system/camote-runtime-reset.service
run_sudo rm -f /etc/sudoers.d/camote-runtime-reset /etc/sudoers.d/camote-terminal /etc/sudoers.d/camote-ota-repair
run_sudo rm -f /usr/local/bin/camotectl
run_sudo rm -f /etc/nginx/sites-enabled/camote /etc/nginx/sites-available/camote
run_sudo systemctl disable --now nginx || true
run_sudo systemctl daemon-reload

run_sudo rm -rf "${TARGET_ROOT}" /tmp/camote-os

if id -u "${CAMOTE_USER}" >/dev/null 2>&1; then
  run_sudo userdel "${CAMOTE_USER}" || true
fi

if getent group "${CAMOTE_GROUP}" >/dev/null 2>&1; then
  run_sudo groupdel "${CAMOTE_GROUP}" || true
fi

if [ "${REMOVE_PACKAGES}" = "1" ]; then
  run_sudo apt-get remove --purge -y avahi-daemon nginx jq || true
  run_sudo apt-get autoremove -y || true
fi

printf 'Pi rollback complete. Local Mac workspace was not modified.\n'
