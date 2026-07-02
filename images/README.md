# images — layered Firecracker rootfs builder

Reproducible **headless** Firecracker root filesystem images for WorkInABox agent
sandboxes. A `base` template (common CLI tools + `sshd`) and a `developer` template
that extends it (Rust + `build-essential`). No GUI/desktop — headless by design.

## Layout

```
images/
  base/Dockerfile        FROM ubuntu:24.04 — systemd init, sshd, common CLI tools
  developer/Dockerfile   FROM wiab-vm-base — adds Rust toolchain + build-essential
  guest/                 in-guest init: NIC bring-up unit + overlay run-model docs
  build.sh               docker build -> export -> pack into <template>.ext4
  kernel/fetch.sh        fetch/pin a Firecracker-compatible x86_64 vmlinux
  out/                   build artifacts (gitignored)
```

## Build

Requires `docker`, `e2fsprogs` (`mke2fs -d`), and `tar`.

```sh
./build.sh base          # -> out/base.ext4
./build.sh developer     # builds base first, then -> out/developer.ext4
```

`developer` extends `base`, so `build.sh developer` always builds `base` first
(tagged `wiab-vm-base:latest`) so the child `FROM` resolves.

Size is configurable (`SIZE_MB`, defaults: base 2048, developer 6144 MiB) and the
output dir via `OUT_DIR` (default `./out`):

```sh
SIZE_MB=8192 OUT_DIR=/var/tmp/wiab-images ./build.sh developer
```

## Kernel

```sh
./kernel/fetch.sh        # -> out/vmlinux (pinned Firecracker CI kernel)
```

The kernel version/URL is pinned at the top of `kernel/fetch.sh` (Firecracker CI
S3 bucket, matching `scripts/provision.sh`). After download it prints a reminder to
verify the kernel has `overlayfs`, `virtio-net`, `virtio-blk`, and `ext4`; if
`overlayfs` is missing a custom kernel build is required (not done here).

## Artifacts

| Artifact | Description |
|---|---|
| `out/base.ext4` | Headless base rootfs (systemd + sshd + CLI tools). |
| `out/developer.ext4` | Base + Rust toolchain + build-essential. |
| `out/vmlinux` | Pinned Firecracker-compatible kernel. |

## Runtime model

Images are **read-only at runtime**: each microVM boots the shared role image
read-only as `/dev/vda` plus a small per-instance writable overlay as `/dev/vdb`,
combined via overlayfs so only per-instance deltas are written. See
[`guest/README.md`](guest/README.md) for the networking + overlay contract.

## Distribution

Images are intended to be **built in CI** and **uploaded to Azure blob** (the demo
VM pulls them with `azcopy`, mirroring the model-distribution flow). The upload is
**not** implemented here — this directory only produces the artifacts.
