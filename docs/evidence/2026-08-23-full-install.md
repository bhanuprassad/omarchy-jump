# Official Omarchy full-install evidence

## Scope and outcome

On 2026-08-23 EDT, the unchanged, signed Omarchy 4.0.0 ISO completed the
official ISO repository's interactive QMP/OCR installation flow onto a newly
created 40 GiB qcow2 disk. The installed system then booted through Limine,
reached an Omarchy console, completed the harness's SSH bootstrap, and shut
down cleanly. The upstream harness and this repository's adapter both returned
zero.

The run was started from clean launcher commit
`195599d80281c37cc942c2dbebb44a6ed0292205` with:

```bash
./test/qemu/upstream-install
```

The exact sanitized [result record](2026-08-23-full-install/result.env) was
byte-compared with its private original before publication. The parsed
[installer timing record](2026-08-23-full-install/omarchy-install-timing.json)
was structurally compared with its private original; the published copy adds
only a final line-feed byte. The installed disk, firmware-variable store,
screenshots, SSH key, serial output, package-manager log, and complete harness
log remain in the ignored private result tree.

## Immutable inputs and harness boundary

- Official ISO: `https://iso.omarchy.org/omarchy-4.0.0.iso`
- ISO SHA-256:
  `9224fab3720560f771969a99a499e5f7e0f8e2d6a0681d872d52f05fb5003da4`
- Detached-signature SHA-256:
  `05a2765f7ec223473e1390c608ea1fa771fdabf9f90287fe5b448d7c32ceb727`
- Required signing fingerprint:
  `40DFB630FF42BCFFB047046CF0134EE680CAC571`
- Upstream `omacom-io/omarchy-iso` commit:
  `0c1333837f73835ee34c9310b94bb38c0a2250c7`
- Upstream `bin/omarchy-iso-test` SHA-256:
  `fbc236a674464743c6ff8e4cc53be932dc36a16c9fcb159932006e9d7452439c`
- Adapted private harness SHA-256:
  `8061133b0447b86f10f52f6ab90ad16fbc9af1f70bcbea707b8350640fa6ff44`

The adapter verified all of those values before QEMU started. It archived the
exact upstream commit, changed only the two Arch-host OVMF package paths to the
equivalent Ubuntu host paths, supplied a private ImageMagick command-name
compatibility wrapper, and made the upstream Arch package-helper call a no-op
after explicitly checking the required host commands. The official
configurator, destructive-disk confirmation, installation dashboard, reboot,
installed-system boot, console login, SSH bootstrap, and shutdown logic ran
unchanged. See [`test/qemu/upstream-install`](../../test/qemu/upstream-install)
for the reproducible adapter and [TESTING.md](../TESTING.md) for prerequisites.

## Observed result

- Start: `2026-08-23T00:39:45-04:00`
- Finish: `2026-08-23T00:44:14-04:00`
- Harness status: `PASS`; process and harness exit statuses both `0`
- Guest memory: 9216 MiB
- Target: fresh 40 GiB qcow2 disk and fresh OVMF variable store
- Installer dashboard: all 14 recorded phases had status `ok`
- Recorded phase time: 71.523 seconds in total
- Installed boot: UEFI loaded Limine, Linux
  `7.1.8-arch1-3` reached an Omarchy console, and the test SSH service was
  enabled
- Disk integrity: `qemu-img check` reported no errors; 14.44% of the virtual
  disk was allocated
- Installed-disk SHA-256:
  `ea3ae239a15da2918604d1595a51530bc5985370a4b5f3e8f924efe41134b9a9`
- Final OVMF-variable-store SHA-256:
  `8f1586ff39958a64e270b80552e47daa913f02962e05a3d0b170cecd311588c6`
- Install serial-log SHA-256:
  `b94f2f7a21de9a36ecb1e0f8423332c796d88f84e8d574a92cacae4b8b5557b1`

The timing record contains `installed_packages=938` and
`expected_packages=939`. This is recorded verbatim rather than normalized.
The pinned upstream builder explicitly documents that its expected count
normally over-counts by about one because the offline mirror includes both AMD
and Intel microcode while an installed target needs only the applicable one.
All installation phases nevertheless reported `ok`, the installer completed,
and the installed system booted. This install-only run did not execute the
upstream desktop acceptance phase or independently compare the complete
installed package manifest.

## What this proves—and what it does not

This result proves that the exact signed ISO above can complete the official
repository's automated full-install path and boot its newly installed system
under the recorded QEMU conditions. The earlier
[launcher matrix](2026-08-22-qemu.md) separately proves that `omarchy-jump`
boots the same unchanged ISO to its real greeter, releases the host staging
filesystem, consumes its one-shot state, returns to the host, and rolls back.

These are compositional tests, not one uninterrupted VM test: this full install
boots the ISO directly with the official harness rather than entering it
through `omarchy-jump`. It therefore does not extend host-layout support beyond
the exact launcher matrix, validate real hardware, validate Secure Boot, or
prove that the official installer will accept a user's disk choices. The
installer remains destructive to the selected target disk.
