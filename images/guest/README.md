# Guest init — WorkInABox Firecracker microVMs

In-guest pieces baked into every role image. Kept deliberately small: these run
inside a **headless** Firecracker microVM (systemd as PID 1, virtio-net + virtio-blk,
no graphics device).

## Contents

| File | Role |
|---|---|
| `wiab-guest-net.sh` | Brings up the guest NIC from the kernel cmdline `ip=` (installed to `/usr/local/sbin/`). |
| `wiab-guest-net.service` | systemd oneshot that runs the script early at boot, before `sshd`. |

`sshd` itself is provided by `openssh-server` and enabled in `base/Dockerfile`
(`systemctl enable ssh`), so it starts automatically on boot after the network unit.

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

### How the overlay is arranged (the contract)

For this iteration the overlay mount is expected to be arranged by the **host** via the
kernel command line, keeping the image itself generic (no per-run root logic baked in).
The host boots the role image as the read-only root and points the kernel at an
overlay whose upper/work dirs live on `/dev/vdb`, e.g. (illustrative):

```
root=/dev/vda ro overlay_root=/dev/vdb init=/sbin/init ip=...
```

with an initramfs/`overlay` root hook assembling:

```
lowerdir=<ro role image>  upperdir=<vdb>/upper  workdir=<vdb>/work  ->  /
```

The kernel must therefore have `overlayfs`, `virtio-net`, `virtio-blk` and `ext4`
built in — see `../kernel/fetch.sh`. This directory only owns the network bring-up
and sshd; the overlay assembly itself is a host/kernel-cmdline concern and is
documented here so the contract is explicit. GUI/desktop, the in-guest agent
runtime, and vsock comms are explicitly out of scope for this iteration.
