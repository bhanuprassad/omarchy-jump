# omarchy-jump

`omarchy-jump` is a safety-focused launcher for the unchanged, official [Omarchy](https://omarchy.org/) ISO. It can stage a one-time GRUB boot from an existing Linux installation without a USB drive, or create verified USB media. It supports both newer streaming ISOs (including 4.6.1, which boot with `copytoram=n`) and legacy 4.0.0-style ISOs that copy the live root into RAM.

> [!IMPORTANT]
> **The default Omarchy 4.6.1 ISO needs a second eligible install disk for
> no-USB GRUB boot.** The ISO streams from its original disk, so the installer
> excludes that whole disk. A second partition on it will not work.
>
> With one internal disk, choose one of these options.
> - Use [`--usb`](#low-ram-usb-fallback) to write the signed ISO to an empty
>   removable USB drive and boot from it.
> - Use `--iso` and `--signature` with a signed legacy 4.0.0-style ISO if
>   you have enough RAM to copy the live root into memory.

> [!CAUTION]
> The Omarchy installer can permanently erase the drive you select. A full-disk install removes the current operating system, every file, and every partition on that drive. Make and test a backup first.

## What is different about this launcher

- Verifies the ISO's detached OpenPGP signature against the pinned official Omarchy release-key fingerprint before mounting or booting it.
- Copies local images into root-owned staging storage so another user cannot change the verified boot artifact before reboot.
- Uses the ISO's official `boot/grub/loopback.cfg` contract, targets only its exact `archlinux` live entry, and rejects unsafe or unfamiliar kernel arguments.
- Validates the concrete kernel, initramfs, `airootfs`, and `omarchy-root.sfs`/checksum chain, including the upstream streaming mode and its separate target-disk requirement.
- Locates the ISO filesystem by UUID instead of assuming GRUB's current root contains it.
- Handles single-device Btrfs subvolume paths separately for GRUB and the ArchISO initramfs.
- Writes its GRUB generator and manifest transactionally, validates the resulting config, and restores the prior managed entry if regeneration fails; stale private temporaries from interrupted runs are cleaned only when owned by the launcher.
- Uses a stable menu ID, verifies `next_entry` after arming it, and clears only this launcher's one-shot state.
- Refuses ambiguous bootloaders, unsafe GRUB environment storage, Secure Boot, OSTree/bootc, encrypted/LVM/RAID ISO storage, and other unverified layouts.
- Can write the already verified ISO to an explicitly selected removable USB disk, with wrong-disk guards, sector-alignment checks, full read-back verification, and ownership-marked recovery of an interrupted launcher write.

## Requirements

Common requirements:

- x86-64 UEFI machine running on the real host (not a container, chroot, or
  private user namespace)
- root access and Secure Boot proven disabled
- `awk`, `blkid`, `df`, `efibootmgr`, `fallocate`, `findmnt`, `flock`, `gpg`,
  `gpgv`, `head`, `lsblk`, `mountpoint`, `sha256sum`, `sync`,
  `systemd-detect-virt`, and standard GNU/Linux utilities
- `curl` for downloads; local `--iso` plus `--signature` does not require it
- `mokutil` is optional; the launcher also reads authenticated UEFI variables
  directly and fails closed if neither probe can establish the state

The no-USB GRUB path also requires:

- an active GRUB 2 bootloader, not merely GRUB packages installed beside another bootloader
- a coherent `grub-*` or `grub2-*` tool bundle
- staging storage that GRUB and the Omarchy initramfs can both address; the
  implemented first-release parsers accept plain ext2/3/4, XFS, and
  single-device Btrfs, but only the layouts in the support matrix are verified
- a GRUB environment block on a plain writable ext or FAT filesystem
- mode-appropriate RAM: legacy copy-to-RAM ISOs need enough RAM for the live-root image plus a 2 GiB safety margin, while streaming ISOs require at least 2048 MiB total and 1536 MiB available
- streaming ISOs additionally require a separate eligible install target disk, because the official installer excludes the disk holding the boot medium

Normal UEFI Pop!_OS installations use systemd-boot and are not supported by the no-USB path. The USB-media mode does not require GRUB.

USB mode additionally uses `blockdev`, `dd`, `udevadm`, and `wipefs`. The
script prints a package-manager hint when its coherent GRUB tool bundle is
missing; see [docs/TESTING.md](docs/TESTING.md) for development and QEMU
dependencies.

## Install and inspect

Check out the [latest release tag](https://github.com/bhanuprassad/omarchy-jump/releases/latest)
(`v0.3.0`). Inspect the launcher and pinned key before running the tests.

```bash
git clone --branch v0.3.0 --depth 1 https://github.com/bhanuprassad/omarchy-jump.git
cd omarchy-jump
less omarchy-jump.sh keys/omarchy-release.asc
./test/all
```

The fast-test dependencies beyond normal runtime tools are ShellCheck and
shfmt. Building ISO fixtures and running QEMU also require xorriso; see the
testing guide for the full host list.

## No-USB one-time boot

Stage the current signed official ISO and reboot once into its installer:

```bash
sudo ./omarchy-jump.sh
```

The script prints both disk-erasure warnings, lists every visible disk, and requires the exact word `ERASE` before it arms GRUB. The default GRUB entry is not changed.

Useful variants:

```bash
# Verify and stage without setting next_entry or rebooting
sudo ./omarchy-jump.sh --no-reboot

# Single-disk GRUB option with a legacy copy-to-RAM ISO and enough RAM
sudo ./omarchy-jump.sh \
  --iso /path/to/omarchy-4.0.0.iso \
  --signature /path/to/omarchy-4.0.0.iso.sig

# Use another official signed release URL
sudo ./omarchy-jump.sh --url https://iso.omarchy.org/omarchy-4.6.1-x86.iso

# Non-interactive final confirmation; disk warnings still print
sudo ./omarchy-jump.sh --yes
```

The default release URL is `https://iso.omarchy.org/omarchy-4.6.1-x86.iso`. Its signature is fetched from the same URL with `.sig` appended. Legacy signed 4.0.0-style ISOs remain supported through `--iso` and their official `loopback.cfg` contract.

## Low-RAM USB fallback

For legacy 4.0.0-style ISOs, a USB drive cannot safely substitute for RAM in ArchISO's `copytoram` flow; newer streaming ISOs use `copytoram=n` and check a smaller RAM threshold, but still need a separate install target disk. If the calculated RAM check fails, use the verified ISO as normal boot media instead:

```bash
ls -l /dev/disk/by-id/usb-*
sudo ./omarchy-jump.sh --usb /dev/disk/by-id/usb-YOUR_DEVICE
```

The USB option:

- accepts only a whole block device reported as both USB and removable
- requires media with no partitions, recognized filesystems, or other
  `wipefs` signatures, and validates the ISO size against logical, physical,
  and ISO9660 sector sizes
- rejects mounted partitions, active swap, read-only media, block-stack
  holders, active Btrfs members, and any device backing `/`, `/boot`, the
  active UEFI loader, the staged ISO, or launcher state
- shows the exact size, model, and serial before writing
- requires an interactive `WIPE /dev/DEVICE`; production `--yes` cannot bypass this prompt
- verifies the ISO-sized region from the USB against the signed ISO's SHA-256 after writing
- records an ownership marker before the raw write so an interrupted write can be retried only with the same verified ISO and matching device/prefix, while unrelated media is refused
- does not modify GRUB or automatically change firmware boot order

The empty-media requirement is a wrong-disk safeguard, not a promise that raw
writing is nondestructive: unrecognized residual bytes in the ISO-sized region
are overwritten and there is no rollback. An interrupted or failed write can
leave partially written media. The same `--usb` command can restart the write
from the beginning only if identity, prefix and signature checks still pass.
Recovery refuses any child partitions, including those discovered after
writing a hybrid ISO. If refused, do not boot the device. Verify the device
independently and use a trusted flashing utility. After verification,
reboot and choose it from the firmware's one-time boot menu. The USB is normal
boot media, not swap or temporary RAM; avoiding `copytoram` does not guarantee
that Omarchy will install successfully on an arbitrarily low-RAM machine. Under
streaming mode the USB is the boot medium and the installer excludes it from
install targets, so a separate destination disk is still required.

## Rollback

From the original host OS:

```bash
sudo ./omarchy-jump.sh --rollback
```

Rollback reads and verifies the exact active GRUB environment, clears `next_entry` only when it equals `omarchy-jump`, validates the recorded manifest/config binding, removes only a generator bearing this project's marker (or the strictly recognized legacy entry), regenerates GRUB, and confirms the menu ID is gone. It is rerunnable after `--no-reboot`, after an interrupted transaction, and when a stale managed live entry remains with its generator absent. Cached ISO files remain under `/var/lib/omarchy-jump/images`.

If another program has scheduled a different GRUB one-shot entry, staging and rollback both refuse to regenerate the menu. This preserves index-based one-shots whose meaning could otherwise change.

## Secure Boot

There is deliberately no “Secure Boot password” option. The current official Omarchy ISO uses unsigned EFI, kernel, and initramfs components. A firmware administrator password cannot be passed portably from Linux, while a MOK enrollment code only authorizes enrollment of a signing certificate; it does not make unsigned components trusted.

When Secure Boot is enabled, the launcher exits before downloading an ISO,
creating state, changing GRUB, or writing USB media. The operator may disable
Secure Boot in firmware after accounting for BitLocker/LUKS recovery
requirements, but this project will not automate that policy change. Do not
use `mokutil --disable-validation`, borrow another distribution's shim, or
store firmware/MOK secrets in this script.

Omarchy has an upstream plan for a Microsoft-signed shim, signed bootloader, and signed live UKI. This project can add a matching UEFI `BootNext` backend after that chain is released and verified; the current GRUB loopback path would bypass it.

## Supported configurations

Support claims are based on exact QEMU guests and storage layouts, not distro-family labels. See [docs/SUPPORT.md](docs/SUPPORT.md) for the current matrix and rejected configurations. See [docs/TESTING.md](docs/TESTING.md) for reproduction commands and evidence requirements.

On December 15, 2026, the [4.6.1 launcher test](docs/evidence/2026-12-15-qemu.md)
booted the signed ISO from Ubuntu 26.04.1, verified the mounted streaming
medium, returned to Ubuntu and rolled back. A [separate full install](docs/evidence/2026-12-15-full-install.md)
booted the same ISO directly and installed it on a fresh virtual disk.

The historical [4.0.0 matrix](docs/evidence/2026-08-22-qemu.md) and
[4.0.0 full install](docs/evidence/2026-08-23-full-install.md) remain available.

## How it works

The signed ISO is staged under `/var/lib/omarchy-jump/images`. The launcher reads the official loopback entry and emits a managed GRUB entry that:

1. loads the probed partition-map and filesystem modules;
2. searches for the staging filesystem by UUID;
3. opens the verified ISO with GRUB loopback;
4. boots the ISO kernel/initramfs with storage-aware `img_loop`, optional Btrfs `img_flags`, and the mode required by upstream: `copytoram=y` is injected only for legacy 4.0.0-style ISOs that lack the newer loopback arguments, while newer streaming ISOs keep their validated `copytoram=n` and `initramfs_options=size=90%`; and
5. requires legacy ISOs to copy the live root image to RAM, while streaming ISOs keep the boot medium mounted for root-image verification and installation and therefore exclude its host disk from installer targets.

See [docs/DESIGN.md](docs/DESIGN.md) for trust boundaries, transaction ordering, and failure behavior.

## Upstream status

The official project directs feature proposals to [Omarchy Suggestions](https://github.com/basecamp/omarchy/discussions/categories/suggestions). This community-maintained launcher was submitted there as [discussion #7850](https://github.com/basecamp/omarchy/discussions/7850), requesting—if maintainers want it—a small user-driven guide link under Omarchy's existing “Omarchy on…” page. The launcher does not belong in `basecamp/omarchy/install/`, which contains target-side installation steps; ISO orchestration lives in [`omacom-io/omarchy-iso`](https://github.com/omacom-io/omarchy-iso).

[`v0.3.0`](https://github.com/bhanuprassad/omarchy-jump/releases/tag/v0.3.0)
matches the current code and supports the 4.6.1 streaming ISO.
The upstream proposal referenced
[`v0.2.0`](https://github.com/bhanuprassad/omarchy-jump/releases/tag/v0.2.0),
which supports only 4.0.0-style copy-to-RAM ISOs. Do not use it with 4.6.1+.
The proposal does not imply upstream acceptance. See the
[changelog](CHANGELOG.md) and [proposal record](docs/UPSTREAM.md).

## License

MIT. See [LICENSE](LICENSE).
