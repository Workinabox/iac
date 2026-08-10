# images — layered Firecracker rootfs builder

Reproducible **headless** Firecracker root filesystem images for WorkInABox agent
sandboxes. A `base` template (common CLI tools + `sshd`) and a `developer` template
that extends it (Rust + `build-essential`). No GUI/desktop — headless by design.

## Layout

```
images/
  base/Dockerfile        FROM ubuntu:24.04 — systemd init, sshd, wiab login user, agent unit
  developer/Dockerfile   FROM wiab-vm-base — adds Rust toolchain + build-essential
  guest/                 in-guest init: NIC bring-up + DNS unit, wiab-agent unit, run-model docs
  build.sh               docker build -> export -> pack into <template>.ext4
  kernel/build.sh        build a pinned custom vmlinux (overlayfs + vsock + cgroups v2) [CI/Linux]
  kernel/fetch.sh        (legacy) fetch a prebuilt Firecracker CI vmlinux
  initramfs/build.sh     build the overlay-assembling initramfs (busybox) [CI/Linux]
  initramfs/init         PID-1 init: assemble overlayfs root, switch_root into systemd
  agent/                 agent-native CONTAINER images for the Docker VmRuntime (see below)
  team/                  container images for the LangGraph agent-team runtime (see below)
  out/                   build artifacts (gitignored)
```

## Agent-native container images (`agent/`)

Separate from the Firecracker rootfs above: these are ordinary OCI images the **Docker
`VmRuntime`** launches (one container per agent) on hosts without KVM — local, CI, and prod.
The wiab-agent binary is the container `ENTRYPOINT` (no systemd), configured via env
(`WIAB_AGENT_ID`, `WIAB_MODEL_ENDPOINT`).

```
agent/
  agent-base/Dockerfile       FROM ubuntu:24.04 — CLI tooling + non-root user + wiab-agent entrypoint
  agent-developer/Dockerfile  FROM wiab-agent-base — adds Rust toolchain + build-essential
  build.sh                    docker build base then developer (stages the wiab-agent binary)
```

```sh
agent/build.sh base        # -> wiab-agent-base:latest
agent/build.sh developer   # builds base first -> wiab-agent-developer:latest
```

The tags (`wiab-agent-<template>:latest`) match the runtime defaults
(`WIAB_DOCKER_IMAGE_PREFIX=wiab-agent-`, `WIAB_DOCKER_IMAGE_TAG=latest`).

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

## Kernel + initramfs (custom boot substrate)

The microVM boots a **custom kernel + initramfs** (not a bare prebuilt CI kernel), because
the run model needs overlayfs, virtio-vsock, and the options systemd needs as PID 1. Both are
built in **CI on Linux** — they compile a Linux kernel / build a cpio and **cannot run on
macOS**.

```sh
./kernel/build.sh        # -> out/vmlinux  (pinned kernel source + config fragment)
./initramfs/build.sh     # -> out/initramfs (busybox cpio.gz that assembles the overlay root)
```

- **`kernel/build.sh`** pins a kernel version at the top and builds `vmlinux` from source with a
  documented config fragment enabling `CONFIG_OVERLAY_FS`, `CONFIG_VIRTIO_VSOCKETS` (guest side
  of vsock — the **host** side is `CONFIG_VHOST_VSOCK` / the `vhost_vsock` module loaded by
  `scripts/provision.sh`), `CONFIG_VIRTIO_BLK`, `CONFIG_VIRTIO_NET`, `CONFIG_EXT4_FS`, and the
  cgroups-v2/namespaces/etc. that systemd needs.
- **`initramfs/build.sh`** packs a static busybox + `initramfs/init` into `out/initramfs`.
  `init` runs as PID 1, mounts the read-only base image, assembles the overlay, and
  `switch_root`s into systemd (see the drive contract below).
- `kernel/fetch.sh` remains as a legacy fallback that downloads a prebuilt Firecracker CI
  kernel; it does **not** guarantee overlayfs/vsock and is not the demo path.

## Artifacts

| Artifact | Description |
|---|---|
| `out/base.ext4` | Headless base rootfs (systemd + sshd + `wiab` login user + agent unit). |
| `out/developer.ext4` | Base + Rust toolchain + build-essential. |
| `out/vmlinux` | Custom pinned guest kernel (overlayfs + vsock + cgroups v2). |
| `out/initramfs` | Overlay-assembling initramfs (busybox cpio.gz). |

## Runtime model — base is READ-ONLY

The `base.ext4` / `developer.ext4` role images are **read-only at runtime** and shared across
all running microVMs; a build never copies the multi-GB image per launch. Each microVM boots:

- **`/dev/vda`** — the role image (`base.ext4` / `developer.ext4`), **read-only** → overlay lowerdir.
- **`/dev/vdb`** — a fresh per-instance overlay ext4 → overlay upperdir + workdir (all writes land here).
- **`/dev/vdc`** — the per-instance **agent drive** (built by the backend runtime, `mke2fs -d`)
  holding `wiab-agent` + its config, mounted read-only at `/opt/agent` by `wiab-agent.service`.

The `initramfs` assembles the overlayfs root (lower=vda ro, upper=vdb) and switch_root's into
systemd, so the base image stays read-only and only per-instance deltas hit `/dev/vdb`. See
[`guest/README.md`](guest/README.md) for the networking + overlay contract and
[`initramfs/init`](initramfs/init) for the exact drive wiring.

## Login user

`base/Dockerfile` creates a passwordless-sudo `wiab` login user. Its `authorized_keys` is baked
from the `SSH_PUBKEY` Docker build ARG (passed by `images.yml` from a repo secret) — **no key is
hardcoded**. Empty ARG ⇒ the account exists but has no key (no ssh login).

## Agent-team images (`team/`)

Container images for the **LangGraph agent-team runtime** (`WIAB_AGENT_RUNTIME=langgraph`)
— the Python team from the `sw-dev-team` repo, one container per team. Both a locally
built and a released image install a **wheel**, so they are produced the same way and the
image is labelled with the version. Consumed by the backend's Docker `VmRuntime`
(`agent_runtime.rs` maps this runtime to the `wiab-team-*` image prefix).

```
team/
  team-base/Dockerfile       base image + the wiab_team wheel ([claude,postgres,forge] extras)
  team-developer/Dockerfile  FROM wiab-team-base — adds a Rust toolchain so a team can build wiab repos
  entrypoint.sh              default mode `work` (poll a board); `WIAB_TEAM_PAYLOAD` switches to one-shot `run`
  build.sh                   builds base then developer from a wheel (TEAM_SRC for local, or a released wheel)
```

## Distribution

Images are intended to be **built in CI** and **uploaded to Azure blob** (the demo
VM pulls them with `azcopy`, mirroring the model-distribution flow). The upload is
**not** implemented here — this directory only produces the artifacts.
