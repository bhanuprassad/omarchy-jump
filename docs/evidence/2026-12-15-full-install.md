# Omarchy 4.6.1 full installation and first boot

**PASS on 2026-12-15.** The [upstream installer](https://github.com/omacom-io/omarchy-iso/tree/852c7d27ca675006745ccf584aa25c327e628926)
installed the signed x86 ISO onto a fresh 40 GiB qcow2 disk. The VM booted
from that disk, unlocked the encrypted root, completed console SSH setup
and shut down. The harness saved the installed base and the adapter passed
`qemu-img check`. Both exit statuses were zero.

## Run and inputs

Run `./test/qemu/upstream-install` as described in [Testing](../TESTING.md).
This run used clean launcher commit `f415139e92cc78e7a83f9c93d306daa41e12f668`,
8192 MiB RAM, KVM, a fresh OVMF variable store and the upstream
`--install-only --no-preview` flow. It ran from 17:45:42 to 17:49:02 EST.

| Verified input | SHA-256 |
| --- | --- |
| [Official ISO](https://iso.omarchy.org/omarchy-4.6.1-x86.iso) | `9421056d1963885737e2748ccd8e4c64776a04c335588c8dd70c97b621d4a594` |
| Detached signature | `91564e2e57ea2ff8adba7b3e0c37cff2ef963406c0237a98d0df7711ff374fae` |
| Upstream acceptance harness | `ec2d9286e37c461ebaa8db8e5fc35e672d33e5b92c781afd8c3f1743b8e791a3` |
| Harness with Ubuntu OVMF paths | `80fcc49bc061123f88c447347055215cb552ea2d1172a914ff96eeb7e585d97f` |

The adapter verified the detached signature against fingerprint
`40DFB630FF42BCFFB047046CF0134EE680CAC571`. It adapted two OVMF paths,
preflighted dependencies and supplied ImageMagick 6 compatibility. Upstream
code drove the greeter, configurator, disk warning, installer and first boot.

## Evidence and limits

All nine phases in the [timing record](2026-12-15-full-install/omarchy-install-timing.json)
reported `ok`, including writing the root image and validating boot setup.
The [result record](2026-12-15-full-install/result.env) includes the disk,
firmware, harness, serial and screenshot digests. Both published records
matched their private originals byte for byte. The actual VM, keys, logs
and screenshots remain private.

This VM booted the ISO directly. The [launcher test](2026-12-15-qemu.md)
used a separate guest and stopped before installation. This run did not
exercise the later installed-package acceptance suite.
