# Guest init — WorkInABox Firecracker microVMs

In-guest pieces baked into every role image. Kept deliberately small: these run
inside a **headless** Firecracker microVM (systemd as PID 1, virtio-net + virtio-blk,
no graphics device).

## Contents

| File | Role |
|---|---|
| `wiab-guest-net.sh` | Brings up the guest NIC from the kernel cmdline `ip=` and writes a static `/etc/resolv.conf` (installed to `/usr/local/sbin/`). |
| `wiab-guest-net.service` | systemd oneshot that runs the script early at boot, before `sshd`. |
| `wiab-agent.service` | Mounts the `/dev/vdc` agent drive (ro) at `/opt/agent` and execs `/opt/agent/wiab-agent`, ordered `After=wiab-guest-net.service`. Fails gracefully (no restart) if the drive/binary is absent. |

`sshd` itself is provided by `openssh-server` and enabled in `base/Dockerfile`
(`systemctl enable ssh`), so it starts automatically on boot after the network unit. The
`base/Dockerfile` also creates the passwordless-sudo `wiab` login user whose `authorized_keys`
is baked from the `SSH_PUBKEY` build ARG (see the top-level `images/README.md`).

DNS: `systemd-resolved` is masked in the base image, so `wiab-guest-net.sh` writes a static
`/etc/resolv.conf` (`nameserver 1.1.1.1`) so name resolution works over the NAT'd link.

## Networking contract

The host allocates a tap device + IP per microVM and passes the guest's static
address on the kernel command line via the standard Linux `ip=` boot argument:

```
ip=<client-ip>::<gateway>:<netmask>::eth0:off
```

The kernel's built-in IP autoconfiguration applies this at boot; `wiab-guest-net.sh`
ensures the link is up and (re)applies the address/route if needed. No DHCP,
netplan, or NetworkManager is involved. The guest is then reachable (e.g. `sshd`)
on that IP over virtio-net.

## Run model — read-only base + per-instance overlay (overlayfs)

Images produced by `../build.sh` are **read-only at runtime**. Booting a microVM must
never copy the multi-GB role image, so each instance boots the shared role image
read-only plus a small per-instance writable overlay:

- **`/dev/vda`** — the role image (`base.ext4` / `developer.ext4`), mounted **read-only**.
  Shared across all running microVMs.
- **`/dev/vdb`** — a small **writable overlay/scratch** ext4, created fresh per instance.

The guest presents a writable root via **overlayfs** (lower = read-only role image,
upper = the overlay), so the base/role image is shared and only per-instance deltas
land on `/dev/vdb`.

- **`/dev/vdc`** — the per-instance **agent drive** (built by the backend runtime, `mke2fs -d`),
  mounted **read-only** at `/opt/agent` by `wiab-agent.service`, holding `wiab-agent` + its config.

### How the overlay is arranged (the contract)

The overlay is assembled by the **custom initramfs** (`../initramfs/init`), not the host kernel
cmdline: the kernel boots `vmlinux` + `initramfs`, and `init` (PID 1) mounts `/dev/vda` ro,
mounts `/dev/vdb` rw, assembles

```
lowerdir=<vda ro role image>  upperdir=<vdb>/upper  workdir=<vdb>/work  ->  /
```

and `switch_root`s into `/sbin/init` (systemd). The kernel therefore must have `overlayfs`,
`virtio-net`, `virtio-blk`, `virtio-vsock` and `ext4` built in — see `../kernel/build.sh`.

This directory owns the network bring-up + DNS, sshd, and the in-guest agent unit; the overlay
assembly itself lives in `../initramfs/`. GUI/desktop is out of scope (headless by design).
