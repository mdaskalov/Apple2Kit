# The hard disk controller

A hard disk controller card in slot 7 with two drives: ProDOS block devices
of up to 65,535 blocks of 512 bytes each (32 MB, ProDOS's largest volume)
(`Sources/Apple2Kit/Peripheral/HardDiskCard.swift`, the images in
`HardDiskImage.swift`). Like the mouse card it is one of the machine's cards
(`PeripheralCard`, Hardware.md *Cards*), in while
`Apple2Machine.hardDiskEnabled` (else the slot is empty; its images stay
attached – `Apple2` detaches them as the card comes out), and like the mouse card it has no 6502 firmware and no I/O switches:
its ROM page has what the slot scan and ProDOS look for, and the machine runs
its boot and its driver in Swift where the CPU gets there (a trap of the
CPU's, before the hooks). A read or a write of a block takes no time.

## The ROM page ($C700‑$C7FF)

| Offset | Bytes | Why |
|---|---|---|
| $00‑$07 | `A2 20 A0 00 A2 03 86 3C` (LDX #$20, LDY #$00, LDX #$03, STX $3C) | $Cn01 $20, $Cn03 $00, $Cn05 $03, $Cn07 $3C: a disk to boot, and a ProDOS block device; the boot (`Entry.boot`, $Cn00) is a trap: these never run |
| $0A | `60` (RTS) | the driver (`Entry.driver`): a trap, returned from like RTS |
| $FC‑$FD | `00 00` | the blocks on the device; 0: ask STATUS |
| $FE | `9F` | the device: bit 7 removable medium, bit 6 interrupts (no), bits 5‑4 volumes − 1 (1: two), bits 3‑0 FORMAT, write, read, STATUS |
| $FF | `0A` | the driver's entry, $Cn00 + this |

$Cn07 = $00 would mark a SmartPort (its entry three bytes after the
driver's); with it the ][+ and the unenhanced //e don't boot the card, their
slot scan checks $Cn07 for $3C. The card is no SmartPort.

## The boot

The autostart ROM (][+, //e, enhanced //e) scans the slots from 7 down:
`$00/$01` = `$00/$Cn`, the bytes at $Cn07, $Cn05, $Cn03, $Cn01 against
$3C, $03, $00, $20 (the enhanced //e checks the last three), and on a match
`JMP ($0000)`. The scan's loop is at **$FABA** (SLOOP: next slot down,
`DEC $01`) in all three ROMs: a card that can't boot jumps back there and
the scan goes on (to the Disk II in slot 6, or BASIC). So with the card in
and an image attached to drive 1 the hard disk boots before the floppy
(drive 2 doesn't boot: as on a ProDOS card, the boot reads drive 1).

At $Cn00 the card does what a ProDOS card's boot does:

* the driver's parameters at $42‑$47: READ, unit $70 (slot 7, drive 1),
  buffer $0800, block 0 – left there for the boot block;
* block 0 read into $0800‑$09FF;
* `JMP $0801` with X = $70 (slot × 16). ProDOS's boot block finds the
  driver from $CnFF and reads on with it.

No image in drive 1, a failed read, or push button 0 held (the open‑apple key: boot the
floppy instead): from the slot scan (`$00/$01` = `$00/$C7`) on to $FABA,
else (`C700G`, `PR#7`, the ][ without autostart) to $C600, the Disk II.
`startBASIC` keeps the card's ROM page out of $C700 until the code reads the
keyboard, as it does the Disk II's, so the scan finds nothing to boot.

## ProDOS's block driver

ProDOS (and loaders that use the card's driver themselves) call
`$Cn00 + $CnFF` with:

| Address | Parameter |
|---|---|
| $42 | command: 0 STATUS, 1 READ, 2 WRITE, 3 FORMAT |
| $43 | unit: `DSSS0000`, D the drive (0: 1, 1: 2), SSS the slot |
| $44‑$45 | buffer (512 bytes) |
| $46‑$47 | block |

Return: carry clear and A = 0, or carry set and A the error. STATUS gives
the blocks in X (low) and Y (high).

| Error | When |
|---|---|
| $27 I/O error | a block past the end, a buffer reaching into $C000‑$CFFF (the I/O switches would be thrown), a command the card doesn't know (a SmartPort's, $80 on) |
| $28 no device | no image in the drive (D: 1 or 2) |
| $2B write‑protected | WRITE or FORMAT to a locked `.2mg`, or a file the host can't write |

The buffer is read and written as the CPU's own loads and stores would
(`cpu.read`/`cpu.write`): on the //e the bank RAMRD/RAMWRT (and ALTZP,
80STORE) pick, the language card's RAM where it is switched in. FORMAT does
nothing but succeed: an image's blocks are all there, and a formatter then
writes the volume's directory with WRITE.

ProDOS asks STATUS for the size ($CnFC‑$CnFD 0). With two volumes in
$CnFE it installs both drives, slot 7 drive 1 (unit $70) and drive 2
(unit $F0), the card's driver for each: seen in ProDOS 2.4.1's device list
(DEVLST $BF32: $F9, $79) booted from drive 1, and `CAT /GAMES` in
BASIC.SYSTEM listing the volume in drive 2. A drive without an image gives
"no device" (ProDOS: `NO DEVICE CONNECTED`); one attached later is seen at
the next call.

## Two drives

`images` (by drive, 0 and 1; `image` is drive 1's), `lastAccesses` (the
cycle of each drive's last read or write; `lastAccess` the latest), the
written blocks and the write protection are each drive's own. The unit's
bit 7 picks the drive. Neither needs the other: drive 2 alone (with drive
1 empty) is a volume to a ProDOS booted from the floppy.

**Blank images.** `HardDiskImage.blank(blocks:)` is one never formatted:
zeros. `HardDiskImage.blankSizes` are the sizes an app offers: 32 MB
(65,535 blocks), 16 MB, 5 MB (a ProFile's 9,728 blocks), 800 KB (a 3.5"
disk's 1,600). `Apple2.newHardDisk(at:blocks:drive:)` makes the file (a
`.hdv` of that length, sparse where the disk lets it) and attaches it,
written in place like any. A formatter does the rest: FORMAT succeeds (the
blocks are there), then it writes the volume.

## Images

| File | Layout |
|---|---|
| `.hdv`, `.po` | the blocks, block 0 first, nothing else (an empty `.hdv` is no image here: it needs one block) |
| `.2mg` | a header, then the blocks: "2IMG" at 0; the header's length at 8 (2 bytes); the format at 12 (4 bytes: 0 DOS order, **1 ProDOS order**, 2 nibbles; only 1 taken); flags at 16 (bit 31 locked: write‑protected); ProDOS blocks at 20; the data's offset at 24 and length at 28 (4 bytes each, little‑endian) |

Bytes past the last whole block are left out. A full 32 MB image is 65,535
blocks (33,553,920 bytes): ProDOS's block numbers are 16 bits, and its
volume bitmap counts 65,535 at most.

**Writing.** A hard disk is written in place, not saved as a copy like a
floppy: `HardDiskImage` notes the blocks written, and `Apple2` puts them in
the file a few times a second (`flushHardDisk`: at their offset, past a
`.2mg`'s header), at a detach, a model switch and `savedState`; an app calls
it as it quits. A file that can't be written (or a locked `.2mg`) attaches
write‑protected for good (`HardDiskStatus.locked`); any other is
write‑protected or not as chosen (`setHardDiskWriteProtected`). The
machine's saved state (`Apple2Machine.State`) has no images, only whether
the card is in: the files are up to date, and a machine restored keeps the
images attached.

## Other designs, for reference

Emulators that run 6502 firmware for such a card give it I/O switches at
$C080 + slot × 16 and do the work there:

| Switch | |
|---|---|
| $C0n0 (read) | execute the command, return the status |
| $C0n1 (read) | status: bit 7 busy (a block's DMA, about 512 cycles), bit 0 error, bits 6‑1 the error code |
| $C0n2 | command |
| $C0n3 | unit |
| $C0n4‑$C0n5 | buffer |
| $C0n6‑$C0n7 | block |
| $C0n8 (read) | the next byte of the block read (old firmware) |
| $C0n9‑$C0nA (read) | the image's size in blocks |

The firmware copies $42‑$47 into these, reads $C0n0 and waits while busy.
A write past the end of the file grows the file there (a ProDOS volume never
writes past its size, so the card here refuses it). Some firmware
also takes SmartPort calls (2 or 4 drives) and keeps old entry points
($Cn46, $Cn61) for boot code that has them hard‑coded. None of this is
needed with the driver run in Swift.

## Use

* `Apple2Machine`: `hardDiskEnabled`, `attachHardDisk(_:drive:)` (an image
  or nil; drive 0 or 1), `hardDisk` (the card: `images`, `lastAccesses`),
  `takeHardDiskWrites(drive:)`, `setHardDiskWriteProtected(_:drive:)`.
* `Apple2`: `hardDisk` (the card in), `attachHardDisk(url, drive:, boot:)`,
  `attachHardDisk(image, drive:, boot:)`, `newHardDisk(at:blocks:drive:)`,
  `detachHardDisk(drive:)`, `setHardDiskWriteProtected(_:drive:)`,
  `hardDiskFileData(drive:)` (for *Save Image As…*), `flushHardDisk()`,
  `hardDisks` (`HardDiskStatus`: name, blocks, the light, protection),
  `hardDiskTypes` (`.hdv`, `.po`, `.2mg`). The card is kept across a model
  switch, with its images.
* Headless: `Data/headless.sh --hdd image.hdv [--hdd2 other.po | --blank-hdd2 BLOCKS]
  --power --run 8 --png s.png` (written in memory only).

Tests: HardDiskTests.swift – the ROM page, STATUS, READ, WRITE, the
errors, the second drive, blank images and `newHardDisk`'s file, a `.2mg`,
copies and states; with the ROMs, the autostart ROM
booting a boot block on the ][+, //e and enhanced //e, the scan going on to
BASIC with no image, `startBASIC`, and the writes reaching the file. Tried
headless: 32 MB ProDOS volumes with a game launcher boot to their menu on
the ][+, //e and enhanced //e and start their games.
