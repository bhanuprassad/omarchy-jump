# Contributing

Start with an issue or discussion describing the bootloader, firmware mode, distribution version, storage graph, and intended safety property. New support claims require a fresh disposable-QEMU result; a distro name or successful GRUB config generation is not enough.

Keep commits atomic and messages succinct. Shell uses Bash, two-space
indentation, quoted expansions, `[[ ]]`/`(( ))`, and fail-closed checks around
boot or block-device state. Run `./test/all` before opening a pull request and
include the relevant sanitized `matrix.tsv`, `result.env`, and serial-log
excerpts. State whether the result was staging, a synthetic one-shot boot, an
unchanged official-ISO live boot, or a full installation; these are different
claims.

Never test destructive paths against a workstation disk. Use newly created
sparse QEMU disks, dedicated virtual USB media, and fresh OVMF variable stores.
The private QEMU result tree contains an ephemeral test signing key and must
not be committed wholesale. Sanitize serial numbers, usernames, paths,
firmware variables, and credentials before publishing evidence.
