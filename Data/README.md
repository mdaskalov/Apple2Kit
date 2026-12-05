# Data – tools

Run them from this folder. Python 3 with no dependencies; Swift via `swiftc`
(Xcode). The MOS6502 sources are cloned from GitHub (tag `$MOS6502_REF`,
default `1.3.0`; `main` works too), or taken from `$MOS6502_PACKAGE` (a local
working copy) if set. The ROMs: `--roms DIR`, `$APPLE2_ROMS`, else
`../roms` (README.md).

| Script | Purpose |
|---|---|
| `headless.sh`, `headless.swift` | the emulator core (`Sources/Apple2Kit/Emulator`) without an app, about 100× real time, driven by a script of actions (below) |
| `mos6502.sh` | sourced by `headless.sh`: compiles the MOS6502 package into a module and sets `$MOS6502` (swiftc flags) |
| `dsk.py` | inside a 140K floppy or a ProDOS hard disk image (`.hdv`/`.po`/`.2mg`, up to 32 MB): `info` (order, DOS 3.3/ProDOS), `catalog`, `extract` a file (a binary named `NAME#06XXXX.bin` for *Load Binary*), `list` an Applesoft program, hex dump a `sector`/`block`, `convert` between DOS and ProDOS order |
| `dis6502.py` | 6502 disassembler: `dis6502.py FILE START END [BASE]` |
| `hexdump.py` | hex dump with the Apple text column: `hexdump.py FILE START END [BASE]` |
| `hires.py` | hi‑res page → PNG: `hires.py MEM.bin OUT.png [2000\|4000]`; also `row_addr`, `write_png` |
| `chime_analysis.py` | measure the Mac startup chime's volume and pitch peaks from a 16-bit PCM WAV |
| `ultima5music.py` | a Mockingboard test disk from Ultima V's program disk (side 1): boots straight into the game's music player, its setup (MUPARMS: card type by slot) on the disk itself, preset from `SLOT=TYPE` arguments (default `4=3`, a Mockingboard C in slot 4; `4=3 5=3` two of them). Needs a 128K //e: without, the game hides its music and the player loops beeping |

## chime_analysis.py

Download the reference MP3 from Apple's trademark filing. On macOS,
convert it to PCM and run the analysis from this folder.
[Apple’s trademark filing and recording](https://ised-isde.canada.ca/cipo/trademark-search/1586637?lang=eng)

```sh
afconvert -f WAVE -d LEI16 1586637.mp3 chime.wav
python3 chime_analysis.py chime.wav
```

## headless.sh

```
./headless.sh [--roms DIR] [--model plus|ii|e|ee] ACTION...
  --disk PATH / --disk2 PATH   insert a disk image in drive 1 / 2
  --blank / --blank2           insert a blank (never formatted) disk in drive 1 / 2
  --eject / --eject2           take it out
  --hdd PATH / --hdd2 PATH     the hard disk controller in slot 7, the image (.hdv, .po, .2mg;
                               written in memory only) in its drive 1 / 2; drive 1 boots first at --power
  --blank-hdd2 BLOCKS          the controller, a blank (never formatted) image of BLOCKS in its drive 2
  --no-language-card           the ][ / ][+ without its language card (48K)
  --no-aux-card                the //e without its extended 80-column card (64K)
  --no-disk-card               no Disk II card in slot 6
  --thunderclock               a ThunderClock Plus in slot 5 (needs ThunderClockPlus.rom)
  --mouse                      a mouse card in slot 4
  --mockingboard               a Mockingboard in slot 4 (5 with --mouse, 2 with --thunderclock as well;
                               put the others in first)
  --slot N KIND                put a card in slot N (1-7), the one there out: diskII, hardDisk, mouse,
                               thunderClock, mockingboard (two of them), or empty; a single card moves
  --nsc                        a No-Slot Clock under the ROM (needs a driver: NS.CLOCK.SYSTEM, Docs/Hardware.md "Clocks")
  --date 'YYYY-MM-DD HH:MM:SS' the clocks' time, from now on (else the host's)
  --prodos-date                print ProDOS's date and time ($BF90-$BF93)
  --power                      power cycle (the ][+ boots drive 1)
  --basic                      power cycle into BASIC, disks or not
  --reset                      the RESET key
  --run SECONDS                run the CPU that long (emulated time)
  --until TEXT [SECONDS]       run until TEXT is on the text screen (at most 30 s)
  --type TEXT                  type TEXT (\n: RETURN) and run until it is taken
  --screen                     print the text screen
  --status                     print CPU, switches, drives
  --style color|filled|mono    how --png colours the screen (default color)
  --png PATH                   write the display as a PNG (560 x 384)
  --wav PATH                   write the speaker since the start (or the last --wav) as a WAV
  --mb-wav PATH                write the Mockingboards since the first write (or the last --mb-wav)
                               as a stereo WAV
  --dump PATH                  write the 64K memory (and PATH.lc: the language card's 16K)
  --save-disk PATH             write drive 1's image with what was written to it
  --save-disk2 PATH            the same for drive 2
  --nib PATH                   write drive 1's nibble tracks as a .nib
```

The machine powers on before the first action. The text screen and the
speed are printed at the end. Examples:

```sh
./headless.sh --run 1 --type 'PRINT 2+2\n'                       # Applesoft, no disk
./headless.sh --model ii --run 1 --type 'F800L\n'                # the old monitor
./headless.sh --disk dos33_master.dsk --power --until 'GLAD TO MEET' 10 \
    --type 'CATALOG\n' --run 1                                  # DOS 3.3
./headless.sh --disk game.dsk --power --run 12 --status --png /tmp/game.png \
    --style filled --png /tmp/game_filled.png --style mono --png /tmp/game_mono.png
./headless.sh --run 1 --wav /tmp/beep.wav --type 'PRINT CHR$(7)\n' --wav /tmp/bell.wav   # the speaker
# six-voice Macintosh startup chord with a Mockingboard in slot 5 and the mouse in slot 4
./headless.sh --mouse --mockingboard --basic --run 1 \
    --type "$(cat ../Playground/mockingboard.bas)
RUN
" --run 6 --mb-wav /tmp/chord.wav
# twelve-voice Macintosh startup chord with Mockingboards in slots 4 and 5
./headless.sh --slot 4 mockingboard --slot 5 mockingboard --basic \
    --run 1 --type "$(cat ../Playground/mockingboard.bas)
RUN
" --run 6 --mb-wav /tmp/two.wav
./headless.sh --disk game.dsk --power --run 20 --dump /tmp/mem.bin && \
    python3 dis6502.py /tmp/mem.bin 0800 0900                    # look at its code
# the date ProDOS reads from the ThunderClock as it boots
./headless.sh --disk ProDOS_2_4_1.dsk --thunderclock --date '2026-11-29 18:05:30' --power --run 8 --prodos-date
# writing: save a program, keep the image, check it
./headless.sh --disk copy.dsk --power --run 5 --type 'NEW\n10 PRINT "HI"\nSAVE T\n' \
    --run 3 --save-disk /tmp/saved.dsk && python3 dsk.py list /tmp/saved.dsk T
```

`--until` looks at the whole text screen: `]` matches "APPLE ][", so wait
for something the program prints instead.

## dsk.py

```sh
python3 dsk.py info disks/*.dsk                 # which are DOS 3.3, ProDOS, own loader
python3 dsk.py catalog disk.dsk
python3 dsk.py extract disk.dsk MYPROG          # B files: MYPROG#06XXXX.bin, XXXX the load address
python3 dsk.py list disk.dsk HELLO              # Applesoft listing
python3 dsk.py sector disk.dsk 17 0             # the VTOC
python3 dsk.py convert disk.dsk disk.po         # same disk, ProDOS order
```

A hard disk image (`.hdv`, a `.po` that isn't 140K, a `.2mg` of ProDOS
blocks) works the same, with `PATH/NAME` for files in folders: no need to
copy a file to a floppy to get it out. The emulator writes the hard disk's
blocks into its file as it runs, so the file is up to date.

```sh
python3 dsk.py catalog hd.po
python3 dsk.py extract hd.po GAMES/MYGAME/MYGAME   # MYGAME#06XXXX.bin
```

Disks with their own loader (most games) have no catalog: use
`sector`/`block`, or boot them with `headless.sh --dump` and disassemble.
