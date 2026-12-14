# EX294 Home Lab

A small, self-hosted lab for practising the **Red Hat Certified Engineer (RHCE, EX294)** exam.

It recreates the exam's shape on your own PC: one Ansible control node, five managed nodes, and a repo server that hands out packages, collections and roles over HTTP, the way the exam environment does.

> **Not affiliated with Red Hat.** This repository contains no Red Hat software and no exam content: you download RHEL yourself with a free Red Hat Developer account.

## What's inside

```
lab/
  inventory         lab inventory: dev, test, prod, balancers, webservers, nodes, repo
  ansible.cfg       config for lab maintenance (run lab commands from lab/)
  hosts.example     /etc/hosts lines for every VM
  bootstrap.yml     one-time: exam user, SSH key, passwordless sudo on all nodes
  preflight.yml     checks the whole lab is ready before practising
kickstart/
  lab.conf          your network, password and key settings
  make-ks.sh        makes an unattended-install kickstart + ISO for every VM
repo-server/
  build-repo.sh     turns node6 into repo.lab.example.com in one run
```

## Lab layout

| VM | Role | Groups | Extra disks | RAM |
|---|---|---|---|---|
| control | Ansible control node | — | — | 2 GB |
| node1 | managed | dev | 2nd: 2 GB, VG `research` | 1–1.5 GB |
| node2 | managed | test | 2nd: **1 GB**, VG `research`; 3rd: 1 GB | 1–1.5 GB |
| node3 | managed | prod, webservers | 2nd: 2 GB; 3rd: 1 GB | 1–1.5 GB |
| node4 | managed | prod, webservers | 2nd: 2 GB, VG `research`; 3rd: 1 GB | 1–1.5 GB |
| node5 | managed | balancers | — | 1 GB |
| node6 | repo server (`repo.lab.example.com`) | repo | — | 1 GB |

node2's VG is deliberately under 1500 MiB, and node3/node5 deliberately have no `research` VG, so every branch of the logical-volume task gets tested.

**Fewer VMs?** Four is the minimum: control, node1 (`dev`), node2 (`test` + `balancers`), node3 (`prod`). You lose the load balancer alternating between two backends and a real `serial: 1` rolling update. Don't put `dev` and `test` on one node, or a balancer on a web server (both want port 80).

## Fast path: automated install

Instead of installing and cloning VMs by hand (steps 1 and 2 below), let the RHEL installer build each VM by itself. On any Linux machine:

```bash
cd kickstart
cp ../lab/hosts.example ../lab/hosts      # put your real IPs in ../lab/hosts
vim lab.conf                              # HOSTS_FILE=../lab/hosts, gateway, DNS, password
sudo dnf install -y xorriso               # or: apt install xorriso
./make-ks.sh
```

This writes `out/<vm>.ks` and a small `out/<vm>-ks.iso` for control and node1–node6. Each kickstart gives its VM:

- its hostname and static IP
- every lab host in `/etc/hosts`
- the exam user with passwordless sudo (and your SSH key, if `SSH_PUBKEY_FILE` is set)
- a minimal install on the first disk only, so the extra lab disks stay blank
- extra packages for its role: `ansible-core`, `podman`, `pip` and `git` on control; `httpd` on node6

**For each VM:** create it with the RAM and disks from the table above, attach the **RHEL DVD ISO** as the first CD drive and **that VM's `-ks.iso`** as a second CD drive, then power on. The installer finds the kickstart on the disc labelled `OEMDRV` and installs without any input, then reboots.

**No second CD drive?** Serve the files from any machine (`cd out && python3 -m http.server 8000`), and at the installer's boot menu press `e` (UEFI) or `Tab` (BIOS) and add `inst.ks=http://<that-machine-ip>:8000/node1.ks` to the kernel line.

After all VMs are installed, continue at step 2 (from `pip3 install --user ansible-navigator`; skip `bootstrap.yml` if you set `SSH_PUBKEY_FILE`), then steps 3–6.

## Build it

All VMs run RHEL 9 or 10, minimal install, no GUI. Get the **DVD ISO** (not the Boot ISO) from <https://developers.redhat.com/products/rhel/download>. The free developer subscription covers up to 16 systems.

### 1. Make a template, then clone it

1. Install one VM: Minimal Install, create user `greg` and tick "Make this user administrator".
2. Shut it down and take a snapshot named `base`. **Never power the template on again.**
3. Create node1–node6 as **linked clones of the template's `base` snapshot**.

> **Never** make linked clones of a VM you keep using (for example node1). The moment its disk changes, every clone fails to start with *"The parent virtual disk has been modified since the child was created"*.

4. Add each node's extra disks (table above) **after** cloning, so each clone gets its own blank disks.
5. Start the clones **one at a time** and give each its own identity before starting the next:

   ```bash
   hostnamectl set-hostname node1.lab.example.com      # node2, node3, ...
   rm -f /etc/machine-id && systemd-machine-id-setup
   rm -f /etc/ssh/ssh_host_* && systemctl restart sshd
   reboot
   ```

6. Add the lines from `lab/hosts.example`, with your real IPs, to `/etc/hosts` on every VM.

Build the controller as a separate full install or full clone.

### 2. Set up the controller (as greg)

```bash
sudo dnf install -y ansible-core podman python3-pip sshpass   # sshpass may need EPEL
pip3 install --user ansible-navigator
ansible-galaxy collection install ansible.posix community.general
ssh-keygen -t ed25519
git clone <this repo> ~/ex294-lab
cd ~/ex294-lab/lab
ansible-playbook bootstrap.yml -u root -k      # or: -u greg -k -K
ansible all -m ping
```

Check that podman works before using navigator:

```bash
podman run --rm registry.access.redhat.com/ubi9/ubi-minimal echo ok
```

If this fails with `netavark: failed to load network options ... expected a map`, podman and netavark come from different releases. Run `rpm -q podman netavark aardvark-dns` and bring them to matching versions (`dnf update` the helpers, or `dnf downgrade podman`).

### 3. Build the repo server (node6, as root)

Attach the RHEL DVD ISO to node6's CD drive, copy `repo-server/build-repo.sh` over and run:

```bash
bash build-repo.sh
```

It copies BaseOS and AppStream from the ISO, installs and opens httpd, and publishes under `/var/www/html/content/`:

- collections: `ansible-posix`, `community-general` (downloaded from Galaxy, so node6 needs internet once) and `redhat-rhel_system_roles` (packed from the `rhel-system-roles` RPM)
- roles: `phpinfo` and `haproxy` (small roles the script writes itself)
- practice files: `hwreport.empty`, `user_list.yml`, `salaries.yml` (vault password `insecure8sure`)

### 4. Create the volume groups

```bash
cd ~/ex294-lab/lab
ansible node1,node2,node4 -a 'vgcreate research /dev/nvme0n2'
```

Use your real second-disk name (see *Device names* below).

### 5. Check everything

```bash
cd ~/ex294-lab/lab
ansible-playbook preflight.yml
```

Every check runs even if one fails. In `PLAY RECAP`, `ignored=N` is the number of failed checks on that host. `ignored=0` everywhere means you're ready. Edit `expected_disks` at the top of the second play if your disk names differ.

### 6. Snapshot

Shut everything down and take a `clean lab` snapshot of the controller, node1–node5 and node6 (not the template). Restore it before each practice session.

## Practising

- Work as **greg** in an empty **`/home/greg/ansible`**, and write `ansible.cfg` and the inventory there yourself, as on the exam. Keep lab maintenance in `~/ex294-lab/lab`.
- Run playbooks with `ansible-navigator run site.yml -m stdout`.
- When you finish a practice set, reboot all nodes and check your results still hold.

### Device names

Most practice material uses KVM-style names. Map them to your hypervisor:

| Exam says | VMware NVMe | VMware/VirtualBox SATA |
|---|---|---|
| `vda` | `nvme0n1` | `sda` |
| `vdb` | `nvme0n2` | `sdb` |
| `vdc` | `nvme0n3` | `sdc` |

Check with `ansible all -a 'lsblk -dn -o NAME,SIZE'`.

## Troubleshooting

| Problem | Fix |
|---|---|
| `REMOTE HOST IDENTIFICATION HAS CHANGED` after rebuilding nodes | `ssh-keygen -R node1` (and the IP), or empty `~/.ssh/known_hosts` |
| `Permission denied (publickey,...,password)` | The key belongs to another user (root vs greg). Run `ssh-copy-id greg@nodeN` as the user who runs Ansible |
| `No inventory was parsed` | Wrong folder, or `ansible.cfg` points to a moved inventory. Check `ansible --version \| grep 'config file'` |
| `403 Forbidden` for a file on the repo | `chmod 644` it and `restorecon -Rv /var/www/html` on node6 |
| `No route to host` to the repo | httpd not running or firewall closed on node6, or wrong IP in `/etc/hosts` |
| Python interpreter warnings | `interpreter_python = auto_silent` in `[defaults]` |
| `delegate_to: localhost` or file lookups behave oddly under navigator | They run inside the execution environment container. Keep every file a playbook needs inside the project folder |

## License

MIT. See [LICENSE](LICENSE).
