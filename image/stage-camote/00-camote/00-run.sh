#!/usr/bin/env bash
set -euo pipefail

rsync -a files/ "${ROOTFS_DIR}/"

install -d -m 0755 "${ROOTFS_DIR}/opt/camote" "${ROOTFS_DIR}/opt/camote"/{apps,bin,models,state,config,llama,nginx,systemd}
chmod 0755 "${ROOTFS_DIR}/opt" "${ROOTFS_DIR}/opt/camote" "${ROOTFS_DIR}/opt/camote"/{apps,bin,models,state,config,llama,nginx,systemd}

chmod +x "${ROOTFS_DIR}"/opt/camote/bin/*.sh
chmod +x "${ROOTFS_DIR}/opt/camote/bin/camotectl"
chmod +x "${ROOTFS_DIR}/opt/camote/bin/camote-web-shell"
# Expose the management CLI on PATH (/usr/local/bin) so `camotectl` works out of
# the box. Runtime-valid absolute target, not a pi-gen build path.
ln -sf /opt/camote/bin/camotectl "${ROOTFS_DIR}/usr/local/bin/camotectl"

install -m 0644 "${ROOTFS_DIR}/opt/camote/systemd/camote.service" "${ROOTFS_DIR}/etc/systemd/system/camote.service"
install -m 0644 "${ROOTFS_DIR}/opt/camote/systemd/camote-firstboot.service" "${ROOTFS_DIR}/etc/systemd/system/camote-firstboot.service"
install -m 0644 "${ROOTFS_DIR}/opt/camote/systemd/camote-runtime-reset.service" "${ROOTFS_DIR}/etc/systemd/system/camote-runtime-reset.service"

install -m 0644 "${ROOTFS_DIR}/opt/camote/nginx/camote.conf" "${ROOTFS_DIR}/etc/nginx/sites-available/camote"
# Create runtime-valid symlink inside rootfs (not an absolute pi-gen build path).
ln -sf /etc/nginx/sites-available/camote "${ROOTFS_DIR}/etc/nginx/sites-enabled/camote"
rm -f "${ROOTFS_DIR}/etc/nginx/sites-enabled/default"

printf 'camote\n' > "${ROOTFS_DIR}/etc/hostname"
hosts_tmp="$(mktemp)"
awk '
  BEGIN { printed = 0 }
  /^127\.0\.1\.1[[:space:]]/ {
    if (!printed) {
      print "127.0.1.1 camote.local camote"
      printed = 1
    }
    next
  }
  { print }
  END {
    if (!printed) {
      print "127.0.1.1 camote.local camote"
    }
  }
' "${ROOTFS_DIR}/etc/hosts" > "${hosts_tmp}"
mv "${hosts_tmp}" "${ROOTFS_DIR}/etc/hosts"

if [ -f "${ROOTFS_DIR}/etc/avahi/avahi-daemon.conf" ]; then
  if grep -q '^[#[:space:]]*host-name=' "${ROOTFS_DIR}/etc/avahi/avahi-daemon.conf"; then
    sed -i "s/^[#[:space:]]*host-name=.*/host-name=camote/" "${ROOTFS_DIR}/etc/avahi/avahi-daemon.conf"
  else
    printf '\nhost-name=camote\n' >> "${ROOTFS_DIR}/etc/avahi/avahi-daemon.conf"
  fi
fi

on_chroot <<'EOF'
if ! getent group camote >/dev/null 2>&1; then
  groupadd --system camote
fi
if ! id -u camote >/dev/null 2>&1; then
  useradd --system --home /opt/camote --shell /usr/sbin/nologin --gid camote camote
fi
if getent group video >/dev/null 2>&1; then
  usermod -a -G video camote
fi

if [ ! -x /opt/camote/venv/bin/python ]; then
  python3 -m venv /opt/camote/venv
fi
/opt/camote/venv/bin/pip install --upgrade pip
/opt/camote/venv/bin/pip install -r /opt/camote/core/requirements.txt

chown -R camote:camote /opt/camote
chmod 0755 /opt /opt/camote

cat > /etc/sudoers.d/camote-runtime-reset <<'SUDOERS'
camote ALL=(root) NOPASSWD: /bin/systemctl start --no-block camote-runtime-reset.service
camote ALL=(root) NOPASSWD: /usr/bin/systemctl start --no-block camote-runtime-reset.service
SUDOERS
chmod 0440 /etc/sudoers.d/camote-runtime-reset

cat > /etc/sudoers.d/camote-terminal <<'SUDOERS'
camote ALL=(pi) NOPASSWD: /opt/camote/bin/camote-web-shell
SUDOERS
chmod 0440 /etc/sudoers.d/camote-terminal

cat > /etc/sudoers.d/camote-ota-repair <<'SUDOERS'
camote ALL=(root) NOPASSWD: /bin/chown -R camote\:camote /opt/camote/core
camote ALL=(root) NOPASSWD: /usr/bin/chown -R camote\:camote /opt/camote/core
camote ALL=(root) NOPASSWD: /bin/chown -R camote\:camote /opt/camote/bin
camote ALL=(root) NOPASSWD: /usr/bin/chown -R camote\:camote /opt/camote/bin
camote ALL=(root) NOPASSWD: /bin/chown -R camote\:camote /opt/camote/apps
camote ALL=(root) NOPASSWD: /usr/bin/chown -R camote\:camote /opt/camote/apps
SUDOERS
chmod 0440 /etc/sudoers.d/camote-ota-repair

systemctl enable camote-firstboot.service camote.service nginx avahi-daemon ssh
EOF
