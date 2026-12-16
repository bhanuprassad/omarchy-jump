# Upstream proposal checklist

This project is not currently affiliated with or accepted by Omarchy. Do not
open a code pull request or describe it as an official installer option before
maintainers agree on scope.

## Current contribution route

Checked against the `quattro` branches on 2026-08-22:

- `basecamp/omarchy` disables blank GitHub issues and directs feature requests
  to its [Suggestions discussion category](https://github.com/basecamp/omarchy/discussions/categories/suggestions).
- The Omarchy manual calls linked non-default configurations “user-driven
  guides” under
  [Omarchy on...](https://github.com/basecamp/omarchy/blob/quattro/manual/49-omarchy-on.md).
- The official
  [`omacom-io/omarchy-iso`](https://github.com/omacom-io/omarchy-iso)
  repository says its ISO is the only supported installation path and that the
  installer itself lives there.
- The official ISO repository's current Secure Boot plan states that its live
  ISO still boots an unsigned GRUB, kernel, and initramfs and must be used with
  Secure Boot disabled. That plan—not this launcher—owns the future signed
  shim/UKI design.

The first upstream action was therefore a Suggestions discussion proposing a
community-maintained launcher for the unchanged official ISO. It was submitted
as [discussion #7850](https://github.com/basecamp/omarchy/discussions/7850) on
2026-08-23. Submission is not acceptance, support, or endorsement. If
maintainers want documentation, the smallest follow-up is a link under
`manual/49-omarchy-on.md`. If they want first-class ISO integration, design and
acceptance work belongs with `omacom-io/omarchy-iso`; do not place host-side
boot orchestration under `basecamp/omarchy/install/` without explicit
direction.

## Release gates for the v0.2.0 proposal

- [x] `./test/all` passes from a clean commit.
- [x] The complete `./test/qemu/matrix` passes, including positive,
  expected-rejection, Secure Boot, USB, and actual synthetic one-shot rows.
- [x] Sanitized `matrix.tsv`, per-row `result.env`, and relevant serial markers
  are published with hashes and exact cloud-image sources.
- [x] The unchanged current official ISO and detached official signature pass
  a real one-shot live-environment boot and return to the host exactly once.
- [x] A disposable full-install test uses a newly created target disk and the
  official ISO acceptance path; the installed Omarchy system boots.
- [x] A security review finds no signature bypass, GRUB injection, wrong-disk,
  unrelated-one-shot, persistence, signal-cleanup, or artifact-race issue.
- [x] README, support limits, rollback steps, privacy guidance, license, and
  vulnerability reporting are current.
- [x] The standalone repository has a tagged release whose script, pinned key,
  and evidence hashes match the proposal.

Expected safe rejections count as passing their row but do not create a support
claim. A synthetic signed fixture proves the launcher's state machine, not the
official ISO or installer.

The launcher-matrix results above are bound to commit
`e09fbb6bf54fb2329002ab5ec0173b7dceda7d17` in the
[sanitized QEMU evidence report](evidence/2026-08-22-qemu.md). The separate
official full-install result is bound to clean commit
`195599d80281c37cc942c2dbebb44a6ed0292205` in the
[full-install evidence report](evidence/2026-08-23-full-install.md). Those two
tests are compositional rather than one continuous VM run. Release `v0.2.0`
is the immutable proposal target. Completing the checklist does not imply
upstream review, acceptance, support, or endorsement.

## Current release and Omarchy 4.6.1 compatibility

[`v0.3.0`](https://github.com/bhanuprassad/omarchy-jump/releases/tag/v0.3.0)
matches the current launcher code. The upstream proposal in discussion
[#7850](https://github.com/basecamp/omarchy/discussions/7850) referenced
[`v0.2.0`](https://github.com/bhanuprassad/omarchy-jump/releases/tag/v0.2.0).
That version supports only 4.0.0-style copy-to-RAM ISOs. Do not use it
with Omarchy 4.6.1 or later.

The compatibility work for the stable `omarchy-4.6.1-x86.iso` release is
validated against upstream `omacom-io/omarchy-iso` commit
`852c7d27ca675006745ccf584aa25c327e628926`. Its acceptance harness SHA-256 is
`ec2d9286e37c461ebaa8db8e5fc35e672d33e5b92c781afd8c3f1743b8e791a3`; the
official 4.6.1 ISO SHA-256 is
`9421056d1963885737e2748ccd8e4c64776a04c335588c8dd70c97b621d4a594` and the
detached signature SHA-256 is
`91564e2e57ea2ff8adba7b3e0c37cff2ef963406c0237a98d0df7711ff374fae`.
The pinned publisher fingerprint is unchanged.

The 4.6.1 ISO keeps `copytoram=n` and `initramfs_options=size=90%` on its
exact `archlinux` live entry, requires the mounted boot medium and an
`omarchy-root.sfs`/checksum chain, and uses the greeter text “Linux by DHH”.
Its installer excludes the boot-medium disk from install targets, so no-USB
streaming staging requires a separate eligible target disk. The launcher
retains legacy 4.0.0-style copy-to-RAM injection only for older ISOs that lack
the newer loopback arguments. The [launcher run](evidence/2026-12-15-qemu.md) and
[upstream installation](evidence/2026-12-15-full-install.md) passed in
separate VMs on December 15, 2026.

## Submitted proposal outline

The published discussion expands this outline with immutable `v0.2.0` source,
CI, support-matrix, security, and full-install evidence links.

**Title:** Community-tested launcher to boot the official Omarchy ISO once from
an existing Linux host

**Problem**

Some prospective users have one machine and no spare USB media, while others
have too little RAM for a reliable ISO loopback `copytoram` boot. They still
want to use the unchanged, signed official Omarchy ISO rather than install
Omarchy over another distribution.

**Proposal**

Would maintainers be open to listing a community-maintained launcher as a
user-driven guide under “Omarchy on...”? The launcher verifies the official
detached ISO signature against a pinned release-key fingerprint and either:

1. stages a stable-ID, one-time GRUB entry on a narrowly verified x86-64 UEFI
   host, without changing the persistent default; or
2. writes the same verified ISO to an explicitly selected empty removable USB
   disk and performs a full ISO-sized read-back.

It does not modify the ISO, port Omarchy to another distribution, partition a
host disk, or bypass the official installer.

**Safety boundaries**

- Secure Boot enabled is rejected before download or persistent state; no
  firmware/MOK password is collected because it cannot authorize today's
  unsigned live boot chain.
- Unknown bootloaders, ambiguous UEFI/GRUB bindings, unsafe `grubenv` storage,
  LUKS/LVM/RAID staging, unrelated one-shots, and unsupported layouts fail
  closed.
- Low-RAM USB mode treats USB as boot media, never swap or temporary RAM, and
  requires a stable device path, empty-media checks, a device-specific
  interactive confirmation, descriptor-pinned writing, and read-back.
- The Omarchy installer's existing disk-erasure warning remains prominent.

**Evidence**

Link the tagged source, concise security design, exact distro/storage matrix,
sanitized result metadata, official-ISO live-boot result, and disposable full
installation result. State positive layouts and expected rejections separately.

**Requested maintainer decision**

Is a community-maintained manual link appropriate? If not, would the ISO team
prefer this experiment to remain entirely external, or evaluate a supported
host-side media/BootNext workflow in `omacom-io/omarchy-iso`?

## Follow-up pull request, only if invited

Target the current default `quattro` branch and keep the commit atomic. Omarchy's
repository guidance requires full unwrapped Markdown lines, two-space
indentation, Bash 5 conditionals, `#!/bin/bash`, and focused tests. A manual-only
change should be one small paragraph under `manual/49-omarchy-on.md`, label the
launcher a user-driven guide, link its tagged release rather than a moving
branch, and repeat that the official ISO remains the supported installer.

If maintainers request code integration, re-scope before opening a PR. Their ISO
repository already has a headless, real-interaction acceptance runner
(`./bin/omarchy-iso-test`) and integration scenarios built from disposable
overlays and fresh firmware variable stores; any official path should extend
those tests rather than substitute this project's matrix.
