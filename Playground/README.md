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

In Apple2Emu, choose **Load Binary…** (`⌘L`) and select the generated file (DHGR%230661C0.bin). Leave the address field blank so the filename supplies `$61C0`. Then enter `CALL 25024` at the Applesoft prompt.

For a disk-based setup, import the file as `DHGR` with binary file type and load address `$61C0`. Enter `BLOAD DHGR` and then `CALL 25024`.

## Try the commands

```basic
10 HIMEM: 8192
20 &DHGR:&CLS
30 &BOX 4,4,555,187
40 &LINE 4,4,555,187
50 &PLOT 20,20
60 FOR R=16 TO 144 STEP 16
70 &CIRCLE 280,96,R
80 NEXT R
```

`HIMEM: 8192` keeps BASIC allocations below graphics memory. After running the demo, type `TEXT:POKE 49164,0:POKE 49247,0` and press Return to restore 40-column text.

## How it works

The installer at `$61C0` copies the clear routine to `$0331` and sets the ampersand vector at `$03F5` to jump to the handler at `$6200`.

The handler uses Applesoft's expression parser for coordinates and radius, then returns control at the next statement boundary. The line routine uses Bresenham's algorithm, and the box routine draws four lines. The circle routine uses the integer midpoint algorithm and one vertical scanline per two horizontal dots to account for the display's pixel shape. [Merlin assembly source](dhgr.s)

