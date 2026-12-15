#!/bin/bash
# Rebuild node6 as repo.lab.example.com for an EX294 practice lab.
# Run as root on node6, with the RHEL DVD ISO attached as the VM's CD drive.
set -euo pipefail
WWW=/var/www/html
C=$WWW/content
TMP=$(mktemp -d)

echo "== 1. Copy packages from the ISO"
if [ -d "$WWW"/BaseOS/repodata ] && [ -d "$WWW"/AppStream/repodata ]; then
  echo "   already there, skipping (delete $WWW/BaseOS to force a fresh copy)"
else
  mkdir -p /mnt/iso "$WWW"
  mountpoint -q /mnt/iso || mount -o ro /dev/sr0 /mnt/iso
  cp -a /mnt/iso/BaseOS /mnt/iso/AppStream "$WWW"/
  cp /mnt/iso/RPM-GPG-KEY-redhat-release "$WWW"/
  umount /mnt/iso
fi

echo "== 2. Let node6 install from its own copy"
cat > /etc/yum.repos.d/local.repo <<EOF
[local-baseos]
name=Local BaseOS
baseurl=file://$WWW/BaseOS
gpgcheck=0

[local-appstream]
name=Local AppStream
baseurl=file://$WWW/AppStream
gpgcheck=0
EOF

echo "== 3. Web server and tools"
dnf install -y httpd rhel-system-roles ansible-core
systemctl enable --now httpd
firewall-cmd --permanent --add-service=http
firewall-cmd --reload
mkdir -p "$C"

echo "== 4. Collections"
( cd /usr/share/ansible/collections/ansible_collections/redhat/rhel_system_roles \
  && tar czf "$C"/redhat-rhel_system_roles.tar.gz $(ls -A) )   # top-level names incl. hidden files; not "." (adds ./) or "*" (skips dotfiles)
if ansible-galaxy collection download ansible.posix community.general -p "$TMP"/coll; then
  cp "$TMP"/coll/ansible-posix-*.tar.gz     "$C"/ansible-posix.tar.gz
  cp "$TMP"/coll/community-general-*.tar.gz "$C"/community-general.tar.gz
else
  echo "!! Could not download from Galaxy (no internet on node6?)."
  echo "!! Download ansible.posix and community.general on another machine and copy them to $C"
fi

echo "== 5. Roles: phpinfo and haproxy"
mkdir -p "$TMP"/roles && cd "$TMP"/roles
ansible-galaxy role init phpinfo >/dev/null
ansible-galaxy role init haproxy >/dev/null

cat > phpinfo/tasks/main.yml <<'EOF'
---
- name: Install web and php
  ansible.builtin.dnf:
    name: [httpd, php]
    state: present
  notify: Restart httpd
- name: Start php-fpm
  ansible.builtin.service:
    name: php-fpm
    state: started
    enabled: true
- name: Start httpd
  ansible.builtin.service:
    name: httpd
    state: started
    enabled: true
- name: Open http
  ansible.posix.firewalld:
    service: http
    permanent: true
    immediate: true
    state: enabled
- name: PHP info page
  ansible.builtin.copy:
    content: "<?php phpinfo(); ?>\n"
    dest: /var/www/html/hello.php
EOF

cat > haproxy/tasks/main.yml <<'EOF'
---
- name: Install haproxy
  ansible.builtin.dnf:
    name: haproxy
    state: present
- name: Allow haproxy to connect to backends
  ansible.posix.seboolean:
    name: haproxy_connect_any
    state: true
    persistent: true
- name: Config
  ansible.builtin.template:
    src: haproxy.cfg.j2
    dest: /etc/haproxy/haproxy.cfg
  notify: Restart haproxy
- name: Start haproxy
  ansible.builtin.service:
    name: haproxy
    state: started
    enabled: true
- name: Open http
  ansible.posix.firewalld:
    service: http
    permanent: true
    immediate: true
    state: enabled
EOF

cat > haproxy/handlers/main.yml <<'EOF'
---
- name: Restart haproxy
  ansible.builtin.service:
    name: haproxy
    state: restarted
EOF

cat > haproxy/templates/haproxy.cfg.j2 <<'EOF'
global
    daemon

defaults
    mode http
    timeout connect 5s
    timeout client  30s
    timeout server  30s

frontend web
    bind *:80
    default_backend webservers

backend webservers
    balance roundrobin
{% for host in groups['webservers'] %}
    server {{ host }} {{ hostvars[host]['ansible_facts']['default_ipv4']['address'] }}:80 check
{% endfor %}
EOF

cat > phpinfo/handlers/main.yml <<'EOF'
---
- name: Restart httpd
  ansible.builtin.service:
    name: httpd
    state: restarted
EOF

tar czf "$C"/phpinfo.tar.gz phpinfo
tar czf "$C"/haproxy.tar.gz haproxy

echo "== 6. Practice files"
printf 'HOST=inventory hostname\nMEMORY=total memory in MB\nBIOS=BIOS version\nDISK_SIZE_NVME0N1=size of disk nvme0n1\nDISK_SIZE_NVME0N2=size of disk nvme0n2\n' > "$C"/hwreport.empty

cat > "$C"/user_list.yml <<'EOF'
users:
  - name: bob
    job: developer
    password_expire_max: 10
  - name: sally
    job: manager
    password_expire_max: 20
  - name: fred
    job: developer
    password_expire_max: 30
EOF

echo 'insecure8sure' > "$TMP"/vaultpass
echo 'salary_bob: 5000' > "$TMP"/salaries.yml
rm -f "$C"/salaries.yml
ansible-vault encrypt "$TMP"/salaries.yml --vault-password-file "$TMP"/vaultpass --output "$C"/salaries.yml

echo "== 7. Permissions and SELinux labels"
chmod 644 "$C"/*
restorecon -R "$WWW"
rm -rf "$TMP"

echo "== Done. Files served:"
ls -lh "$C"
curl -s -o /dev/null -w 'BaseOS repo check: HTTP %{http_code}\n' http://localhost/BaseOS/repodata/repomd.xml
