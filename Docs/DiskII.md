# The Disk II

The controller card with two drives (`Sources/Apple2Kit/Peripheral/DiskII.swift`), and
the disks as they are on the surface: tracks of nibbles
(`Sources/Apple2Kit/Peripheral/DiskImage.swift`).

## The card's switches

Slot 6: $C0E0‑$C0EF (`$C080 + slot × $10 + n`), boot ROM at $C600. A read or a
write throws the switch.

| n | Switch | Effect |
|---|---|---|
| 0‑7 | phase 0‑3 off/on (n/2 = phase, odd = on) | the head's stepper |
| 8 / 9 | motor off / on | off: after a second (below) |
| A / B | drive 1 / drive 2 | |
| C | Q6L | read mode: the next nibble into the latch, returned. Write mode: the latch onto the disk |
| D | Q6H | load mode (with Q7H, a write puts the value in the latch). With Q7L: clears the shift register (*Bit slips*) |
| E | Q7L | read mode. With Q6H: write‑protect in bit 7 (no disk counts as protected) |
| F | Q7H | write mode |

Reading an even switch returns the latch; odd ones read 0.

**DOS reading:** `LDA $C08C,X / BPL` until bit 7, then compare with
D5 AA 96 and so on.

**DOS writing:** `LDA $C08D,X / LDA $C08E,X / BMI protected`, then
`STA $C08F,X` (latch = $FF, write mode) / `ORA $C08C,X` (shift it out), then
each nibble as `STA $C08D,X` / `ORA $C08C,X`, 32 cycles apart.

## The head

A track is two half tracks. Half track h sits under magnet h mod 4. When a
magnet next to it is on (h + 1 or h − 1 mod 4), the head moves half a track
towards it, once per switch access (`step`). The range is 0‑79 (tracks
0‑39). The boot ROM steps 80 times outwards to find track 0 (the "grinding",
about 1.5 s).

What the head reads at half track h is the image's track at quarter track
2h (`DiskImage.trackMap`, `track(atHalfTrack:)`). A `.dsk`/`.nib` track t
is at quarter tracks 4t‑4t+3, so odd half tracks read as the track below,
and tracks 35‑39 are unformatted. A `.woz` has its own map (TMAP): usually
track t at 4t‑1‑4t+1, so odd half tracks are unformatted there, as on a
real disk, and half tracks or extra tracks a protection uses are where the
file puts them. An unformatted track reads as noise
(`DiskImage.unformatted`); writing there makes a track, which the quarter
tracks either side see too.

When the track changes, the head stays at the same fraction of the way
round, which only matters for `.nib` tracks of different lengths.

## A track of nibbles

A byte on the disk ("nibble", "disk byte") has its high bit set and no two
zero bits in a row. A `.dsk` holds the decoded sectors, so each track is
built (`DiskImage.nibblize`) as DOS 3.3 formats it, 6656 nibbles in all:

```
gap 1: 48 × FF
16 times, physical sector 0‑15:
  address field  D5 AA 96  vol vol  trk trk  sec sec  sum sum  DE AA EB    (4-and-4, volume 254)
  gap 2: 6 × FF
  data field     D5 AA AD  343 nibbles (6-and-2)  DE AA EB
  gap 3: 44 × FF
```

The sync bytes are plain FFs, not the 10‑bit self‑sync of a real disk.

**4‑and‑4:** v as `(v >> 1) | $AA`, `v | $AA`. Decoded:
`((a << 1) | 1) & b`.

**6‑and‑2** (`encode62`/`decode62`, as AppleWin's `Code62`):

1. 86 six‑bit values from the bytes' low two bits, swapped (bit 0 ↔ 1).
   Value i holds those of bytes i, i + 86 and i + 172 (if < 256), in bits
   0‑1, 2‑3 and 4‑5.
2. 256 six‑bit values: each byte's high six bits (`b >> 2`).
3. All 342 values, in this order, each EOR'd with the one before (the first
   with 0), then the last value as the checksum. Each value goes through the
   64‑entry table (`writeTable`, $96 … $FF) as one nibble.

## Sector orders and images

DOS 3.3 and ProDOS put their sectors on the physical sectors in different
orders (interleave), and a 140K image keeps one of the two orders. The
physical sector p of a track holds the image's sector `order.imageSector[p]`:

| Physical | 0 1 2 3 4 5 6 7 8 9 A B C D E F |
|---|---|
| DOS order (`.do`, most `.dsk`) | 0 7 E 6 D 5 C 4 B 3 A 2 9 1 8 F |
| ProDOS order (`.po`) | 0 8 1 9 2 A 3 B 4 C 5 D 6 E 7 F |

The physical sector numbers are in the address fields. That's all that
matters to the code reading them, so a DOS disk works from a `.po` and a
ProDOS disk from a `.do` as long as the image's order is known. ProDOS block
k of a track is ProDOS sectors 2k and 2k+1 (physical
0,2,4,6,8,A,C,E,1,3,5,7,9,B,D,F).

**Detecting a `.dsk`'s order** (`SectorOrder.detect`, also `Data/dsk.py`):

1. A DOS 3.3 VTOC at T17 S0 (file offset $11000 in either order) means DOS
   order. VTOC: catalog track 1‑34, sector < 16, 35 tracks, 16 sectors,
   256 bytes a sector.
2. Else, if block 2 read in ProDOS order is a volume directory (previous
   block 0, storage type $F with a name, entry length $27, $0D entries a
   block) and isn't one in DOS order, it is ProDOS order.
3. Else DOS order. Disks with their own loader (no catalog) are almost
   always DOS‑ordered `.dsk`s.

`.do` is always DOS order, `.po` always ProDOS order.

**Formats** (`DiskImage.init`):

| Image | Size | Taken as |
|---|---|---|
| `.dsk`, `.do`, `.po` | 143360 (35 × 16 × 256) | nibblized as above |
| `.nib` | 232960 (35 × 6656) | the nibbles as they are (copy protection in the nibbles survives) |
| `.woz` | any (WOZ1/WOZ2 header) | each track's bits read into nibbles through the latch (below), the file's quarter‑track map and write protection |
| `.d13`, `.2mg`, hard disks | | not yet |

**`.woz`** (`WOZ.swift`, WOZ 1 and 2, 5.25" only; FLUX tracks and the
CRC are not read). A track is its bits as the drive sees them, about 51000.
They are kept as nibbles as the card's latch makes them (`WOZ.nibbles`):
bits shift in, a byte is done when bit 7 is set, and the next byte starts
at the next 1 bit, so the 0s after a 10‑bit self‑sync FF are skipped and
the latch falls into step on a run of them, wherever the track's bits
start. One turn is read to fall into step, the next turn is the track,
with each nibble's length in bits (`bitLengths`): its 8 and the 0s after
it. Nibbles and lengths are the track's bits again, so the drive reads
them bit by bit (*Timing*). A run of 0s longer than about 250 bits is cut
to that. A track with no bytes in it is unformatted.

## Timing: how fast the disk turns

A real disk passes a bit every 4 µs, about 4 CPU cycles, so a nibble every
32 (a self‑sync FF with its two 0s: 40). The card's sequencer shifts the
bits into a register; when bit 7 is set the latch has a nibble, and holds
it through the 0s that follow and about 2 bits more; then the register
starts again at the next 1 bit. A read in that time has bit 7 set, later
ones see a partial byte. The disk turns with the CPU's clock either way.

**A `.woz`** (`readWOZ`) is read as the card reads it, after AppleWin's
`DataLatchReadWOZ`. At each access the bits that passed the head since the
last one (`bitTiming`, in eighths of a cycle) go through the sequencer:
the latch is what the register made of them. Everything below follows from
the bits:

* **Code that times the disk.** A check that reads a sector, polls the
  latch for a fixed number of cycles and expects a certain nibble there
  finds it only if the disk turns no faster than the clock. A check that
  reads a nibble with 0s after it and reads the latch again a few cycles
  later finds it still there (an address prologue `D5` then other marks
  than `AA 96`). A loop too slow for the disk misses nibbles, as on a real
  drive.
* **Bit slips.** $C0nD in read mode with the motor on sets the sequencer
  to state 0: the register is cleared, the hold ends, the latch is the
  write‑protect switch (AppleWin's `LoadWriteProtect`). The next 1 bit
  under the head starts a nibble, wherever it is, and the 0s a `.woz` keeps
  between nibbles can make other nibbles than the track's, until a sync
  run brings the register back in step. "E7 bitstream" protection checks
  this: a data field of E7s, some followed by an extra 0 or two. Read in
  step they are all E7. The check waits for three E7s, touches $C0nD, and
  expects other nibbles (EE, then a signature of E7, FC and EE), which
  appear only when the register restarts 3‑7 bits after the third E7
  (`WOZTests.bitSlip`).
* **Weak bits.** The drive's amplifier (MC3470) sees 4 bits at a time.
  Where they are all 0 it has turned its gain up and reads noise: a random
  1 about 3 times in 10 (the WOZ reference); otherwise it reads the disk,
  a bit late. A stretch with no flux changes reads differently on each turn,
  and copy protection checks that it does: a copy that wrote 0s there
  reads the same (`WOZTests.weakBits`).
* **The drive's speed.** Each time the track comes round, the next bit
  comes up to 2 bits late, at random. A real drive's speed varies far more
  (about 1%). Code that retries a timing check a turn later then meets
  other timing: an E7 check whose read happened to land early fails every
  time on a disk that turns with no variation at all.
* **Bit timing.** A WOZ2's INFO has the disk's bit timing (`bitTiming`, in
  125 ns; 32 is 4 µs). Some disks were written on a drive turning faster
  (28, 3.5 µs); their bits come in faster.

**A `.dsk`/`.nib`** (`readNibble`) has no bits between its nibbles and is
read a nibble at a time: nibble i comes into the latch 32 cycles after
nibble i − 1. The first read of a nibble has bit 7 set, however late it
comes (a slow loop never misses one); later reads have it for one bit more
(4 cycles), then it is shifting (bit 7 clear). Code away for longer finds
the disk turned on.

Both matter to:

* **The "is the motor on?" check.** Before each call, DOS's RWTS reads the
  latch twice ~26 cycles apart, eight times. If it never changes, the drive
  is off and RWTS waits about a second for it to spin up. Without the
  "bit 7 clear" state, the check could read equal FFs in gap 3 and wait every
  time (a DOS boot took 9 s). With it, two reads never agree on a spinning
  disk. DOS 3.3 boots to its prompt in about 5.5 s emulated.
* **The motor's run‑on.** $C0E8 doesn't stop the motor at once: the card's
  timer keeps it on for about a second (`spinDownCycles` = 1,000,000), and
  DOS relies on it between calls.
* **Writing a `.dsk`/`.nib`** goes round at the same 32 cycles a nibble:
  a nibble written fills the time until the next write (`writeNibble`), so
  a sync FF written 40 cycles after the one before fills 1¼ nibbles (every
  4th FF is in two). DOS 3.3's `INIT` writes a track as 128 sync bytes,
  16 sectors with gaps of 40 (38 after track 0) and a check that sector 0
  comes first after the end: on a disk it wraps round into its first sync
  bytes. Moving a nibble per write instead, the track came out 24 nibbles
  short, and what was there before stayed between its end and its start –
  on a blank disk sector 0's address field and the start of its data
  field. RWTS took that sector 0, failed its data and slid past the real
  one, every turn: `I/O ERROR` (on a track depending on where the head
  was, so a second `INIT` often worked). A `.woz` keeps a nibble a
  position with its length in bits (below).
  Only a sync FF is stretched like that. Time past any other nibble's 32
  cycles is 0 bits after it, which a read never sees; it is carried on
  until the next sync FF and filled there. Copy II Plus's formatter
  writes the first nibble of each data field 36 cycles after the
  prologue (9 bits). When those 4 cycles were filled where they fell, now
  and then an extra `96` went into a data field. The fields of sectors 1
  and 9 failed and the format said `ERROR TRACK $00`, in both its DOS 3.3
  and ProDOS modes.

## Writing

What the controller writes goes into the nibble track (`DiskImage.write`),
and the track is marked dirty – unless the drive's write‑protect switch
is on: `Apple2` puts every disk in protected (`setWriteProtected`), and DOS
says `WRITE PROTECTED`. Off, `Apple2` writes a disk that came from a file
(`insert(_ url:)`) back into it once the drive has stopped (checked a few
times a second), and at an eject, a switch back on, `savedState` and
`flushDisks()`; a file that can't be written keeps the switch on.
`fileData` (for the file, or *Save Image As…* via `diskFileData`) decodes the
dirty tracks: it finds every address field of the right track with a good
checksum and the first data field after it (within 64 nibbles) that
decodes, then stores the sectors back in the image's order. Sectors that
don't decode keep their old data. `.nib` images are saved as the nibbles.
`.woz` images are saved as WOZ2 (a WOZ1 file too: its fixed 6646‑byte
tracks have no room for a written one): tracks not written keep their bits
as they were, written ones are their nibbles as bits, each at its length.
A nibble read keeps the length it had (its 8 bits and the 0s after it). A
nibble written is as long as the time until the next write, as on the card:
DOS writes sync FFs 40 cycles apart (10 bits) and fields 32 apart (8 bits).
This matters: an FF inside a field (the volume, 254, is `FF FE` in 4‑and‑4)
saved as 10 bits stays in the latch 8 µs longer, and RWTS, reading the
second nibble of a pair a few cycles later, can take the FF twice: the
address checksum fails at random and a bit‑level emulator gives `I/O ERROR`. INFO and META are kept, the TMAP is the image's (with
tracks written where there were none), WRIT and FLUX are dropped, and the
CRC is written. A `.woz` whose INFO says write protected stays so: DOS says
`WRITE PROTECTED`.

DOS 3.3's `SAVE` checked: boot, save a program, save the image, boot it,
`LOAD` and `RUN`. The VTOC bitmap, catalog, T/S list and data sector were
all written as DOS does it (`dsk.py catalog`/`list` read them back).
Copy II Plus 7.2's *Format Disk* (on the ProDOS 2.4.1 disk), DOS 3.3 and
ProDOS, checked on a blank disk in drive 2 (`--save-disk2`, then `dsk.py`).
DOS 3.3's `INIT HELLO` checked on an all‑zero `.dsk` from several head
positions: all 35 tracks of 16 sectors (none left over), the VTOC with
496 free sectors, HELLO in the catalog (`Data/headless.sh`, then
`dsk.py catalog`). The same on a blank disk (`DiskImage.blank`, `--blank`):
35 tracks of noise, never formatted, a `.dsk` with no sectors on it. Booted,
the boot ROM looks for sector 0 for ever, the drive turning, as with a real
blank disk; after `INIT` it boots and runs HELLO.

The image file is never written. The app reads it once, and you choose
where to save.

## By sector, without the Disk II

A program whose RWTS or block driver is replaced by native code (a hook)
doesn't need the drive: `DiskSectors` reads any image the kit reads
(`.dsk`/`.do`/`.po`, `.nib`, `.woz`) into its 560 sectors once
(`currentSectors`, as `fileData` decodes), kept in DOS order (`data`, a
`.dsk`'s bytes). A sector is addressed by track and physical sector, the
number in its address field (`sector(track:physical:)`,
`offset(track:physical:)`); a program's own sector numbers (DOS 3.3's
logical sectors, a game's own interleave) are the program's to map. ProDOS
blocks are two physical sectors of track n / 8 as ProDOS interleaves them
(`block(_:)`, `offsets(block:)`, `read(block:length:)`).

What is written (`write(_:track:physical:)`, `write(block:_:)`) goes into
`data` and into the image's nibble track as the Disk II would write it: the
sector's data field (the one `denibblize` reads) gets the 343 new nibbles,
each 8 bits long, and the track is dirty. So `fileData()` is the disk in its
own format: a `.woz` stays a `.woz` (its other tracks' bits untouched), a
`.po` a `.po`. A write‑protected `.woz`, an unformatted track or a sector
the track doesn't have refuse the write, and nothing changes
(`DiskSectorsTests`).
