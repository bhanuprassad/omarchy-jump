# Security and failure design

## Trust boundaries

The publisher trust anchor is the armored Omarchy release key in
`keys/omarchy-release.asc`. The script pins primary fingerprint
`40DFB630FF42BCFFB047046CF0134EE680CAC571`, matching the key published by the
official `omacom-io/omarchy-iso` repository. HTTPS protects transport; the
detached OpenPGP signature authenticates the ISO.

The key fingerprint is checked before every verification. An ISO is never
mounted, parsed, or written to USB until `gpgv` reports `VALIDSIG` for that
exact fingerprint. Local images and signatures are copied with bounded reads
into root-owned mode-`0700` state, then verified there. This closes the
user-writable artifact race between verification and reboot.

ISO input is capped at 16 GiB and detached signatures at 1 MiB. Before staging,
the launcher allocates a real 512 MiB emergency reserve plus bounded overhead
on the state filesystem. Temporary files are published atomically and synced;
the reserve is released only after the signed artifacts are durable.

Disposable QEMU payload creation patches a copied script and copied key file to
trust an ephemeral synthetic-fixture key. The production script and committed
release key are never modified and expose no runtime trust-anchor override.

## Ordered phases

The no-USB path is deliberately ordered:

1. Parse and validate options without mutation.
2. Confirm x86-64 UEFI, a real host context, and Secure Boot disabled.
3. Resolve the exact active UEFI `BootCurrent` disk, ESP, loader, vendor stub,
   GRUB config, and environment block; refuse ambiguity.
4. Lock root-owned launcher state and prove the GRUB environment is on storage
   suitable for a self-clearing one-shot.
5. Refuse an unrelated active one-shot or unsafe persistent default.
6. Download or bounded-copy the ISO/signature into root-owned staging storage.
7. Verify the detached publisher signature and calculate SHA-256.
8. Mount read-only and validate the exact `archlinux` loopback entry, its
   concrete kernel/initramfs paths, and the `airootfs` plus optional
   `omarchy-root.sfs`/checksum chain.
9. Calculate the mode-appropriate RAM threshold: copy-to-RAM for legacy ISOs or
   the streaming `copytoram=n` floor for newer ISOs.
10. Probe the staging filesystem, unique UUID, partition map, abstraction,
    mount root, and Btrfs subvolume.
11. For streaming ISOs, resolve the whole disk backing the staged ISO and prove
    that at least one other eligible install target disk is attached.
12. Render and syntax-check a menu entry in private temporary files.
13. Snapshot the prior manifest, atomically install the managed generator,
    regenerate GRUB transactionally, validate exactly one stable menu ID, and
    commit the manifest.
14. Ask for the destructive-installer confirmation.
15. Arm `next_entry`, read back the exact value, sync it, and request reboot.

If the reboot request fails or the process exits after arming but before reboot
is accepted, cleanup clears only this launcher's one-shot and verifies that it
has no value. Signals use the same cleanup path.

## Active bootloader binding

Installed GRUB packages are not proof that firmware boots GRUB. On UEFI, the
launcher maps `BootCurrent` to exactly one GPT EFI System Partition, checks the
allowlisted shim/GRUB executable under the distribution's vendor directory,
and parses a small allowlisted vendor-stub grammar. The stub UUID and prefix
must resolve to the canonical `/boot/grub/grub.cfg` or
`/boot/grub2/grub.cfg` selected by a coherent GRUB tool bundle.

The active config must reference the matching implicit `$prefix/grubenv`.
Ubuntu/Debian, Fedora, and Enterprise Linux emit slightly different but exact
recognized grammars. Enterprise Linux's mutually exclusive
`${config_directory}/grubenv` then `$prefix/grubenv` fallback is treated as one
logical loader only after both paths have been proven to identify the same
environment block. Unrecognized commands, duplicated search options, explicit
arbitrary `--file` paths, multiple UUID matches, or path disagreement stop the
launcher.

## GRUB transaction and one-shot semantics

The project owns `/etc/grub.d/40_omarchy` only when it bears the exact managed
marker or matches the narrowly defined legacy generator created by version
0.1. A symlink, extra entry, or unrelated content causes a refusal.

Before replacement or deletion, the generator, canonical GRUB config, and any
existing manifest are copied into the root-owned transaction area and synced.
If regeneration, syntax checking, syncing, or exact-entry validation fails, the
prior generator and config are restored and GRUB is regenerated again; cleanup
restores the previous manifest (or removes a first-run manifest) so a failed
transaction cannot redirect rollback. A root-owned manifest records the exact
config/environment binding needed for later rollback. The launcher never writes
a Fedora/RHEL vendor EFI stub or invents a config path.

The transaction is rerunnable. Staging after a completed `--no-reboot` replaces
only an owned generator and one exact managed menu ID; it recovers a stale
strictly-owned live entry whose generator is absent only when the manifest
validates and names the same active config and environment. Rollback is
likewise rerunnable, clears only this launcher's `next_entry`, and can remove a
stale managed live entry under the same manifest proof. Rerunning either path
never removes unrelated generators, live entries, or one-shots. Stale private
temporary files are cleaned after the lock is acquired only when they are
regular files or safe directories owned by root/the current UID and match the
exact `mktemp` suffix patterns.

Rollback does not blindly unset `next_entry`: it reads the active environment
and removes the variable only if its value is exactly `omarchy-jump`. A
different program's one-shot is preserved. GRUB may serialize a consumed value
as an empty `next_entry=` record; the safety invariant is an empty value, not
the physical absence of that record.

Index-based persistent defaults and unrelated active one-shots are refused
because adding or removing a menu entry can change what an index means. Stable
Boot Loader Specification identifiers are accepted only through the validated
identifier grammar and are never allowed to equal the launcher's reserved ID.

## Storage and RAM model

GRUB and the ArchISO initramfs see Btrfs paths differently. GRUB reads from the
top-level filesystem, so its ISO path includes `findmnt FSROOT`. The initramfs
mounts the selected subvolume with `img_flags=subvol=...`, so `img_loop` is
relative to that subvolume. On plain ext/XFS, both paths are relative to the
filesystem root.

The first release rejects storage abstractions that have not passed boot and
one-shot-clear tests. Finding an ISO through GRUB is insufficient when the
Omarchy initramfs cannot activate the host's LVM/LUKS/RAID stack. Separately,
`grubenv` must be on a plain writable ext or FAT filesystem; stock Fedora Btrfs
and Rocky XFS environment blocks are therefore safe rejections even though
GRUB can read their configs.

The loopback parser accepts the upstream grammar for both architectures. On
x86-64 it validates the default kernel and paired initrd plus the SMBIOS-gated
`linux-t2` pair. GRUB staging selects the latter when the host DMI system
vendor is `Apple Inc.` and the signed ISO defines the branch. This selection
has fixture coverage only. The parser also accepts aarch64 literal paths
for USB media. The x86-64 GRUB path refuses aarch64 images.
It resolves only the exact `--id 'archlinux'` live entry, rejects duplicate,
malformed, or unrelated entry forms, and checks that concrete kernel, initrd,
`airootfs`, and `omarchy-root.sfs`/sibling checksum files exist and pass their
declared hashes. `archisobasedir=arch`, `img_dev=UUID=${archiso_img_dev_uuid}`,
and `img_loop="${iso_path}"` are required exactly once; unexpected or
conflicting `copytoram`/`initramfs_options` values fail closed.

Boot mode is derived from the signed ISO, never forced by the launcher. Legacy
4.0.0-style ISOs lacking `copytoram` and `initramfs_options` receive
`copytoram=y` so the live root can release its backing storage before
installation; their required RAM is the signed ISO's live-root image plus
2 GiB, and installed RAM must be strictly greater than that threshold. Newer
ISOs that pin `copytoram=n` and `initramfs_options=size=90%` retain those
upstream values, because the installer's root-image verification and install
stages require `/run/archiso/bootmnt` to remain mounted. Streaming mode requires
at least 2048 MiB total RAM and 1536 MiB available rather than the legacy
copy-to-RAM threshold. Swap or a USB block device cannot safely substitute for
either contract.

In streaming mode the official installer excludes the disk that holds the boot
medium from install targets. When staging from an internal host disk, that disk
is therefore ineligible after reboot. The launcher requires a distinct eligible
target disk and fails closed with a warning if the staging disk would be the
only candidate; `--usb` supplies a separate boot medium instead.

## Secure Boot boundary

The current official Omarchy ISO does not provide a complete signed EFI,
kernel, and initramfs chain that this loopback backend can preserve. OpenPGP
verification does not satisfy UEFI Secure Boot; the two trust systems solve
different problems. Secure Boot is therefore checked before state creation or
artifact download and causes a hard stop.

A firmware administrator password cannot authorize unsigned components, and a
MOK password merely authorizes enrollment of a signing certificate. Capturing
either secret would expand the attack surface without making this boot chain
trusted, so the launcher never asks for, stores, or passes one.

If upstream releases a Microsoft-signed Omarchy shim, signed bootloader, and
signed live UKI, a future backend must preserve firmware → shim → bootloader →
UKI and can schedule the verified loader through UEFI `BootNext`. It must not
reuse the current direct GRUB `linux`/`initrd` loopback entry.

## USB wrong-disk model

USB mode requires a caller-specified stable `/dev/disk/by-id/usb-*` path and
resolves it to the canonical whole disk. It requires `TYPE=disk`, `TRAN=usb`,
`RM=1`, `RO=0`, udev USB identity and serial, no partitions, no recognized
filesystem/signature, no block holders, no active Btrfs membership, no mounts,
and no active swap.

The launcher resolves the active UEFI boot disk and every ancestor of storage
backing `/`, `/boot`, `/boot/efi`, `/home`, the repository, launcher state, and
the staged ISO. Any relationship to the proposed target is a refusal. It
records stable path, canonical device, serial, udev path, sysfs path, device
number, and capacity; repeats the checks after the device-specific interactive
prompt, locks an open block-device descriptor, and repeats the safety and
identity checks under the lock. The lock is advisory. Keep automounters
and other disk tools away from the device throughout the write.

Only after publisher-signature verification does it validate ISO-size
alignment against the device's logical sector, physical sector, and ISO9660
sector sizes, then raw-write to that pinned descriptor, flush device buffers,
and read back exactly the ISO-sized region for SHA-256 comparison. The
empty-media precondition is a selection guard; unrecognized bytes in the
written region are still destroyed and an unrelated failed write has no
rollback.

Before the raw write the launcher publishes a root-owned mode-0600 partial-write
marker recording the device identity, ISO SHA-256 and size, and original media
prefix hash. The marker is removed only after successful read-back. A rerun with
the exact same verified ISO and device may recover that owned partial write,
but only when the media has no partitions or filesystems except allowed
ISO9660/partition-table signatures and its prefix still matches either the
original media or the staged ISO. Any unrelated media, different ISO, or
ambiguous state is refused.

The script never guesses a USB target and never alters UEFI boot order. The
operator selects the verified boot media from the firmware one-time menu. USB
is an alternative source for the live environment, not temporary RAM.
