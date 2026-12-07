# Double Hi-Res Drawing in Applesoft BASIC

This library adds double hi-res commands for an Apple IIe with extended auxiliary RAM.

- `&DHGR` enables full-screen double hi-res graphics.
- `&CLS` clears both graphics banks.
- `&PLOT X,Y` sets one pixel.
- `&LINE X,Y,X1,Y1` draws a line including both endpoints.
- `&BOX X,Y,X1,Y1` draws an outline between opposite corners in either order.
- `&CIRCLE X,Y,R` draws a circle outline and clips it at the screen edges. The radius ranges from 0 to 255 horizontal dots.

X coordinates range from 0 to 559 and Y coordinates range from 0 to 191.

## Build and load the binary

Run this from the repository root to assemble `dhgr.s` into an installable binary. The file could be pasted directly in merlin (or big-mac) too.

```sh
python3 Playground/build-dhgr.py
```

In Apple2, choose **Load Binary…** (`⌘L`) and select the generated file (DHGR%230661C0.bin). Leave the address field blank so the filename supplies `$61C0`. Then enter `CALL 25024` at the Applesoft prompt.

For a disk-based setup, import the file as `DHGR` with binary file type and load address `$61C0`. Enter `BLOAD DHGR` and then `CALL 25024`.

## Try the commands

```basic
10 HIMEM: 8192
20 PRINT  CHR$ (4);"BRUN DHGR"
30 &DHGR:&CLS
40 &BOX 4,4,555,187
50 &LINE 4,4,555,187
60 &PLOT 20,20
70 FOR R=16 TO 144 STEP 16
80 &CIRCLE 280,96,R
90 NEXT R
```

`HIMEM: 8192` keeps BASIC allocations below graphics memory. After running the demo, type `TEXT:POKE 49164,0:POKE 49247,0` and press Return to restore 40-column text.

## How it works

The installer at `$61C0` copies the clear routine to `$0331` and sets the ampersand vector at `$03F5` to jump to the handler at `$6200`.

The handler uses Applesoft's expression parser for coordinates and radius, then returns control at the next statement boundary. The line routine uses Bresenham's algorithm, and the box routine draws four lines. The circle routine uses the integer midpoint algorithm and one vertical scanline per two horizontal dots to account for the display's pixel shape. [Merlin assembly source](dhgr.s)


# Clock checks

Two Applesoft programs to paste in (DOS 3.3, ProDOS's BASIC.SYSTEM, or no disk):

- `thunderclock.bas` finds a ThunderClock Plus in any slot (its ID bytes), reads it through its firmware as ProDOS does (`#` to $Cn0B, then $Cn08 puts `MO,DW,DT,HR,MN,SC` in $200).
- `noslotclock.bas` opens a No-Slot Clock (under the //e's $C300 ROM, the ][+'s $F800 ROM) with NS.CLOCK.SYSTEM's pattern and reads its 8 BCD bytes, the year included.

Under ProDOS both then say whether ProDOS has a clock driver ($BF06 a JMP) and print the date from GET_TIME. ProDOS finds the ThunderClock by itself; the No-Slot Clock needs a driver on the boot disk, so without one ProDOS's date stays 0. `NS.CLOCK.SYSTEM` is one: it is in a2stuff's ProDOS drivers, [https://github.com/a2stuff/prodos-drivers](https://github.com/a2stuff/prodos-drivers) (the *Releases* have a disk image, `prodos-drivers.po`). Copy it to the boot disk as the first `.SYSTEM` file; it installs the driver and starts the next one (`BASIC.SYSTEM`).

# Mockingboard check

`mockingboard.bas` (paste it in and type `RUN`, no disk needed) checks
both VIA timers in slots 4 and 5 and plays the classic iMac startup
chord. Apple describes it as F♯ major tuned about 30 cents flat. [Apple’s trademark filing and recording](https://ised-isde.canada.ca/cipo/trademark-search/1586637?lang=eng)

The program follows Andrew Wrangell’s piano arrangement, with three
successive roots under the third and fifth. It uses the bass register
of dylanjwlee’s F-major score, transposed into F♯. The result is F♯1,
F♯2, F♯3, A♯3 and C♯4. [Wrangell’s piano tutorial](https://www.youtube.com/watch?v=VEeSEO3ypjo&t=6s) [Written arrangement](https://musescore.com/user/70018921/scores/15093868)

One board plays the bass on the left and the upper notes on the right,
with F♯3 in both channels. A second board doubles the parts on opposite
sides with a shorter decay.

`mockingboard-test.bas` (paste it in) takes the Mockingboard C in slot 4,
and a second one in slot 5 if there is one, and plays their parts one by
one, naming each on the screen: each card's six voices alone (SLOT 4 LEFT
A, B, C, RIGHT A, B, C: the first chip on the left), noise on all chips,
each card's envelope (a triangle on its left A) and a chord fading out –
six voices, or twelve with two cards (slot 4 C‑E‑G, slot 5 G‑B‑D). It
stops at once if slot 4's timer doesn't run (no card there).

## Microsoft BASIC 1.1 for the Apple II

BASIC-M6502%23060800.bin is an
8,318-byte RAM build of Microsoft's 6502 BASIC 1.1 for the Apple II
(`REALIO=4`)from [Historical Microsoft BASIC-M6502 repository](https://github.com/microsoft/BASIC-M6502)

The filename tag `#060800`
specifies binary file type `$06` and load address `$0800`. Apple2Kit starts
the interpreter at that address.

To run enter `BRUN BASIC-M6502` (or `BLOAD BASIC-M6502` and `CALL 2048`)
at the Applesoft prompt.

Once started, press Return at both `MEMORY SIZE?` and `TERMINAL WIDTH?` to accept the defaults. At `APPLE BASIC V1.1` and `OK`, enter `PRINT 2+2` to see `4`.

