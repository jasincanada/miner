# PXE diskless mining image

Ordered by Jas, Dec 24, 2026. Purpose in his framing: mining on surplus
hardware, heat included — the PXE shape exists so a spare machine with **no
SSD and no wasted components** can be turned into a miner by simply
network-booting it. Everything here is built from hardware already in the
house. No purchases.

## What it is

A machine PXE-boots over the house LAN and comes up as a miner:

- **Fully diskless.** The kernel and initramfs load over HTTP; the root
  filesystem is a squashfs fetched into RAM and mounted read-only under a
  tmpfs overlay. Nothing is written to any local drive — the booted machine
  does not need a drive at all, and no local drive is ever touched.
- **Autodetect at boot.** A real Linux kernel boots, then
  `miner-autodetect` decides what to run:
  - NVIDIA GPU present and driver loads → **SRBMiner-MULTI** GPU mining
    Pearl (`pearlpow.unmineable.com:4444`).
  - CPU always → **XMRig** on RandomX (`rx.unmineable.com:3333`).
  - A machine with both runs both. A machine with no GPU (e.g. the EPYC)
    takes the CPU path only.
- **Huge pages are ON in this image** — reserved on the kernel command line
  (`hugepagesz=1G` + a 2M pool) and used by XMRig in fast mode. This is a
  deliberate, separate ruling for the PXE kernel environment. It does NOT
  change the 5900X `pearl-miner` container, which stays huge-pages-off
  under its containerized limit. The XMRig MSR mod stays OFF everywhere.
- **Worker naming:** `Pearl-salad.<hostname>-cpu` and
  `Pearl-salad.<hostname>-gpu`. If the machine has no real hostname, a
  MAC-derived suffix is used. A per-machine boot file
  (`boot-<mac>.ipxe`, see `tftp/boot.ipxe`) can pin `miner.hostname=epyc`
  to get exactly `Pearl-salad.epyc-cpu`.

## The PXE service (LAN safety)

The service host is a small VM (`pxe-host`) on the 5900X, attached to the
LAN through the existing Hyper-V external switch. It runs **dnsmasq in
proxyDHCP mode only**:

- The house router (**192.168.1.254**) stays the one and only DHCP server.
  dnsmasq never offers addresses; it only answers PXE clients with boot
  information. DNS in dnsmasq is disabled (`port=0`).
- Boot files ride TFTP (iPXE itself, then `boot.ipxe`); everything big
  (kernel, initramfs, squashfs) rides HTTP. `boot.ipxe` fetches from
  `${next-server}`, so the boot script hardcodes no server address — the
  host may sit on DHCP like everything else. The one place a subnet is
  needed, the dnsmasq proxy range, is not hardcoded either:
  `setup-host.sh` derives the subnet and netmask from the pxe-host's own
  LAN interface at setup time and substitutes them into
  `dnsmasq-pxe.conf` (`__SUBNET__` / `__NETMASK__`, alongside `__IFACE__`).

## Files

| Path | What |
| --- | --- |
| `host/user-data.yaml`, `host/meta-data.yaml` | cloud-init seed templates for the pxe-host VM (user-data carries a key placeholder, never a real key — see below) |
| `host/New-PxeHostVm.ps1` | Hyper-V creation scripts (service VM + diskless test VM) and `New-PxeSeedVolume`, the seed builder that injects the operator SSH key |
| `host/setup-host.sh` | installs the dnsmasq proxy config (interface/subnet/netmask derived from the host), iPXE binaries, HTTP service; refuses to run if the seed key placeholder survived |
| `host/dnsmasq-pxe.conf` | the proxyDHCP + TFTP configuration (placeholders only; values substituted by `setup-host.sh`) |
| `host/http-pxe.service` | HTTP server for the boot artifacts |
| `tftp/boot.ipxe` | the iPXE boot script (per-MAC override supported) |
| `image/build-image.sh` | builds kernel + initramfs + squashfs on the pxe-host |
| `image/init` | the hand-rolled initramfs init (fetch squashfs → overlay → switch_root) |
| `image/miner-autodetect.sh` | boot-time GPU/CPU detection |
| `image/xmrig-run.sh`, `image/srbminer-run.sh` | miner launchers (worker naming, huge-page proof trail) |
| `image/*.service` | systemd units (XMRig runs nice 19 / idle IO, per the house shape) |
| `image/config.json.template` | XMRig config template (RandomX, huge pages on, MSR off, read-only API on :18080) |

Miner binaries are **not** in git. `build-image.sh` downloads them at build
time from the official GitHub releases and verifies them against the
publishers' own checksum files (XMRig `SHA256SUMS`, SRBMiner `.md5`):
XMRig 6.27.0, SRBMiner-MULTI 3.8.3 — the same versions proven in the
`pearl-miner` container build (PR #25).

No key material lives in this repo — no private keys, and no public keys
either. Both key paths inject at build time, from the operator's own
files, never from git:

- Client image: the builder's SSH public key is baked into the image at
  build time if one is present on the build host
  (`~/.ssh/authorized_keys`, read by `build-image.sh`).
- pxe-host seed: `host/user-data.yaml` in git contains only the literal
  placeholder `__PXEOPS_SSH_PUBLIC_KEY__` for the `pxeops` account (which
  has passwordless sudo, so a committed key would be a baked-in
  root-equivalent grant). Build the CIDATA seed with `New-PxeSeedVolume`
  in `host/New-PxeHostVm.ps1`, passing the operator's public key or .pub
  file: it substitutes the key into the seed copy only, and fails loudly
  if no key is supplied or the placeholder survives. Never copy
  `user-data.yaml` onto a seed by hand, and never commit the substituted
  file. `setup-host.sh` also refuses to run on a host whose `pxeops`
  authorized_keys still contains the placeholder.

## Guardrails (standing)

- The EPYC's crash/recovery work is sacred: this build never power-cycles
  the EPYC and never touches its drives. PXE is diskless by design, which
  lines up with the rule that every EPYC drive is a read-only source.
- The only drive that may ever be wiped is the Crucial 2TB, serial
  2048E4D38E28, matched by serial in a live session — and this build
  involves no wiping at all.
- No changes to the 5900X `pearl-miner` container.
- Honest verification standard: "proven" means a machine actually
  PXE-booted this image, autodetect took the right path, and the miner
  hashed with an **accepted share**, observed live — with huge pages
  active for XMRig. Anything less is reported as exactly what it is.

## Deployment record

Proven live Dec 24, 2026: the two-VM test on the 5900X (pxe-host serving,
pxe-test diskless). The client PXE-booted over the LAN on the router's
network, autodetect took the CPU path, and XMRig hashed with accepted
shares and huge pages active.

Four fixes from that deployment were applied by hand inside the pxe-host
VM at the time and are now folded back into this branch, so the repo
matches what actually runs:

1. `setup-host.sh` died on Ubuntu 26.04 at the iPXE-binary copy: it ran
   `find` over `/usr/share/ipxe`, which does not exist on 26.04 (the
   binaries live in `/usr/lib/ipxe`), and find's non-zero exit tripped
   `set -e` via pipefail. The script now searches only directories that
   exist, and completes cleanly end to end.
2. dnsmasq needed explicit `pxe-service` (BINL) entries: Hyper-V's EDK2
   firmware PXE stack never acted on the dhcp-boot proxy response alone.
3. The pxe-service entries are scoped to the firmware's exact vendor
   class (`PXEClient:Arch:00007` / `00009` / `00000`, all
   `UNDI:003000`; tags `fwpxe` / `fwbios`). Unscoped, iPXE itself
   (UNDI 003010) matched and looped; iPXE stays governed by
   `dhcp-boot=tag:ipxe,boot.ipxe`.
4. `boot.ipxe` is also served as `autoexec.ipxe` (iPXE's fallback
   name), and the TFTP-root files are chmod 644 — a 640 root-owned copy
   was not readable on the TFTP daemon's serving path. Packaged in both
   `setup-host.sh` and `build-image.sh` (which refreshes the TFTP copy
   on every image build).

SSH debug access: the image bakes the builder key into
`/root/.ssh/authorized_keys` (dir 700, file 600, root-owned) with
`PermitRootLogin prohibit-password`. A deployment-time report said the
booted client rejected the key; re-checked Dec 24, 2026 against the
current image, key login as root works — verified live against the
running pxe-test client, and against the image's own sshd run from the
build rootfs (Accepted publickey, PAM account success). No defect was
found in the build script's key handling, and that code is unchanged.

## Review fixes (Code Judge HOLD on 71a6efa, fixed in the follow-up commit)

A code review of head `71a6efa` returned HOLD on two blockers, plus one
finding taken in the same pass. The design was not changed; the fixes are:

1. **H1 — SSH key in git.** `host/user-data.yaml` committed the operator's
   public key for `pxeops` (passwordless sudo). The key is out of git:
   the file now carries the `__PXEOPS_SSH_PUBLIC_KEY__` placeholder, the
   key is injected at seed-build time by `New-PxeSeedVolume`
   (`host/New-PxeHostVm.ps1`), which fails loudly if the placeholder
   would survive, and `setup-host.sh` refuses to run on a host that
   booted with the placeholder. The "no key material in this repo" claim
   above is now literally true. (The key that was in git is a *public*
   key — nothing private was ever committed — but the baked-in grant
   shape was wrong and is gone.)
2. **H2 — hostname pin could fail silently.** `miner-autodetect.sh` set a
   `miner.hostname=*` pin via `hostnamectl`, from a unit that runs before
   dbus / systemd-hostnamed can be expected (`DefaultDependencies=no`,
   only `After=local-fs.target`), and ignored the failure. It now writes
   `/etc/hostname` and calls `hostname` directly, validates the name,
   and exits non-zero with an error on stderr if the pin cannot be
   applied — so the pinned worker name (`Pearl-salad.epyc-cpu`) either
   really applies or the unit fails visibly. Note this pin path is still
   **unproven on a real boot**: the live VM proof used the MAC-derived
   name.
3. **M3 — hardcoded subnet.** `dnsmasq-pxe.conf` hardcoded the proxy
   range `192.168.1.0,proxy,255.255.255.0` while the docs claimed no
   hardcoded addresses. The config now carries `__SUBNET__` / `__NETMASK__`
   placeholders and `setup-host.sh` derives both from the pxe-host's LAN
   interface at setup time (and fails if a placeholder survives).
