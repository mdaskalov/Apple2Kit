# The machine as emulated

An Apple ][ or ][+ with 48K of RAM, a 16K language card in slot 0 and a
Disk II controller in slot 6; or a //e (unenhanced or enhanced) with 128K:
64K and an extended 80‑column card (*The //e*, below); a mouse card (slot
4, *Mouse*, below), a ThunderClock Plus (*Clocks*, below), a
hard disk controller with two drives (slot 7, HardDisk.md) and two
Mockingboards (*Mockingboard*, below) to put in, a
No‑Slot Clock under the ROM to switch on (*Clocks*), the language card and
the Disk II to take out or move (*Cards*, below). Code: `Sources/Apple2Kit/Emulator/Apple2Machine.swift`,
the cards in `Sources/Apple2Kit/Peripheral/`.

## Memory map

| Range | What | In the code |
|---|---|---|
| $0000‑$BFFF | RAM | `cpu.mem`, read and written by the CPU directly |
| $0400‑$07FF / $0800‑$0BFF | text and lo‑res page 1 / 2 | (RAM) |
| $2000‑$3FFF / $4000‑$5FFF | hi‑res page 1 / 2 | (RAM) |
| $C000‑$C0FF | soft switches, slot I/O | `io` |
| $C100‑$C7FF | slot ROMs: $C600 (Disk II boot ROM) and the cards' (`insert`, their page in `cpu.mem`), the rest reads 0; the Mockingboard's VIAs in place of a ROM (`PeripheralCard.pageAccess`) | `read`/`write` |
| $C800‑$CFFF | slots' shared ROM: the expansion ROM (`PeripheralCard.expansionROM`, the ThunderClock's) of the card whose $Cn00‑$CnFF was read or written last, until $CFFF is; else 0 | `read` |
| $D000‑$FFFF | ROM (12K; without ROMs RAM in its place), or the language card's RAM | `read`/`write`, `LanguageCard`; the card's RAM read and written: `cpu.mem` |

The `MOS6502` CPU has a flat 64K `mem`. Every page from $C0 up is one of its
*I/O pages* (`cpu.ioPages`): reads and writes there go through
`Apple2Machine.read`/`write`, which picks the switch, the ROM or the language card's
RAM – but while the language card's RAM is read and written, it lies in
`mem` itself (the selected $D000 bank and $E000‑$FFFF, `mapLanguageCard`;
a bank switch swaps $D000‑$DFFF) and $D0‑$FF are no I/O pages: code in the
card's RAM runs as fast as below $C000, and a host reads it in place.
Without ROMs (`Apple2Machine(model:, rom: nil, diskROM: nil)`, `ROMs.Source.none`, a host's machine)
12K of RAM stands in the ROM's place: read where the ROM would be, and
written there too (a write that also goes to the card's RAM, when that is
write-enabled, goes to both). The language card switches over it as
usual, and the ][/][+'s comes out as usual. `writeROM` fills it,
`romContents` reads it, and power‑on and RESET keep it, as they would a
ROM, so a ROM image loaded there runs and can be changed while it runs.
Power‑on fills the text page with spaces ($A0), not zeros (inverse `@`).  A host's own switches go first (`ioHook`). Below $C000 nothing is in the way: the hot path (zero page, stack,
program code in RAM) is a plain array access. Code running in ROM (BASIC,
the monitor) goes through a closure on every fetch. That is fast enough
(about 100× real time in a release build).

The stack (`push`/`pull` in the CPU) reads `cpu.mem` directly. On the //e
`cpu.mem` holds, page by page, the bank the CPU reads (*Aux memory*,
below), so that stays right; the display reads both banks
(`withMemory`).

## ROMs

Not part of the package: the app provides them (`ROMs`, README.md), or
runs a program that needs none without them (`roms: .none`: nothing
boots, the CPU's vectors are RAM, the app loads the program and starts it).

| File | Size | Contents |
|---|---|---|
| `apple2plus.rom` | 12K | $D000‑$FFFF of the ][+: Applesoft + autostart monitor; RESET $FA62 |
| `apple2.rom` | 12K | $D000‑$FFFF of the ][: (Programmer's Aid at $D000), Integer BASIC at $E000, original monitor; RESET $FF59 |
| `disk2.rom` | 256 | the Disk II boot ROM (P5, 16 sectors) at $C600 |
| `apple2e.rom` | 16K | $C000‑$FFFF of the unenhanced //e: its firmware at $C100‑$CFFF (80 columns at $C300/$C800), Applesoft and the monitor at $D000 |
| `apple2ee.rom` | 16K | $C000‑$FFFF of the enhanced //e, laid out the same; its code uses the 65C02's instructions |
| `ThunderClockPlus.rom` | 2K | the ThunderClock Plus's firmware: its first page at $Cn00, all of it at $C800 (optional: without it there is no ThunderClock) |

**Booting:** at power‑on the ][+'s autostart ROM scans the slots from 7
down for a disk controller ($Cn01 = $20, $Cn03 = $00, $Cn05 = $03) and jumps
to the first. If there is none, it starts Applesoft. To get BASIC with no
disk, the Disk II's ROM is visible only while a drive has a disk.
*Start BASIC* hides it until the code first reads the keyboard with no key
waiting. By then the slot scan is over and BASIC waits at `]`, and `PR#6`
works again. Only a read counts: the //e's reset writes $C000‑$C00B (its
memory switches, 80STORE off…) before the scan, which would otherwise
bring the ROM back in time to boot the disk. `load` relies on the same
start‑up for a machine that hasn't run yet.

Power‑on clears RAM to 0. Applesoft then sees $03F4 ≠ $03F3 EOR $A5 and does
a cold start. On the ][, whose monitor doesn't clear the screen, 0 shows as
a screen of inverse `@`.

## Soft switches ($C000‑$C0FF)

A read or a write of the address throws the switch (`io`). Reads return 0
where nothing drives the bus. There is no floating‑bus emulation.

| Address | Read/write | Effect |
|---|---|---|
| $C000‑$C00F | R | keyboard: last key, bit 7 set while new |
| $C010 | R/W | clear the keyboard strobe (bit 7); the //e reads any‑key‑down in bit 7 |
| $C020 | | cassette out (ignored) |
| $C030‑$C03F | R/W | speaker click: its cycle into `clicks` (the app's sound, below) |
| $C040 | | utility strobe (ignored) |
| $C050 / $C051 | R/W | graphics / text |
| $C052 / $C053 | R/W | full screen / mixed (graphics + 4 text lines) |
| $C054 / $C055 | R/W | page 1 / page 2 (the //e with 80STORE: the bank of page 1, below) |
| $C056 / $C057 | R/W | lo‑res / hi‑res |
| $C058‑$C05D | | annunciators 0‑2 (ignored) |
| $C05E / $C05F | R/W | annunciator 3 off / on: the //e's DHIRES on / off (double hi‑res, double lo‑res with 80COL); off then on clocks !80COL into an RGB card's mode |
| $C060 | R | cassette in (0) |
| $C061‑$C063 | R | push buttons 0‑2, bit 7 (⌥ left/right = 0/1, a joystick's) |
| $C064‑$C067 | R | paddle timers 0‑3, bit 7 set while running (Game port, below) |
| $C070 | R/W | start the paddle timers |
| $C07F | R | the //e: DHIRES in bit 7 (RDDHIRES) |
| $C080‑$C08F | R/W | language card (below) |
| $C090‑$C0FF | | slot n I/O at $C080 + n × $10; slot 6 = $C0E0‑$C0EF: the Disk II (DiskII.md); slot 4: the mouse card (Mouse, below); slot 5 = $C0D0: the ThunderClock's clock chip (Clocks, below); slot 7: the hard disk controller has none (HardDisk.md); an empty slot's read 0 |

## Cards

Every card is a `PeripheralCard` (Peripheral/PeripheralCard.swift), a
class the machine asks for its ROM page ($Cn00‑$CnFF, in `cpu.mem` while
it is in), its 16 switches ($C080 + slot × 16), firmware run in Swift at
trapped addresses in its ROM page (`firmwareEntries`, `runFirmware`: the
mouse card's routines, the hard disk's boot and driver), a 2K expansion
ROM at $C800 (`expansionROM`: the ThunderClock's; in from an access to
$Cn00‑$CnFF until one to $CFFF, as each card switches its own), an IRQ line
asked before each instruction (`isServed`, `serve`: the mouse card's,
the Mockingboard's), registers at $Cn00‑$CnFF in place of a ROM page
(`hasPageRegisters`, `pageAccess`: the Mockingboard's),
power‑on and RESET, and a `copy` for `Apple2Machine.copy`.

| Kind (`CardKind`) | Card | How many | Slots | Usual slot (the switch) | At first | Out |
|---|---|---|---|---|---|---|
| – | `LanguageCard` | 1 | 0 | 0 (`languageCardEnabled`) | in | the ][/][+ only (the //e's is built in): 48K, the ROM at $D000‑$FFFF, $C080‑$C08F nothing – ProDOS says *REQUIRES 64K* |
| `diskII` | `DiskII` | 1 | 1‑7 | 6 (`diskIIEnabled`) | in | nothing boots from it, its switches read 0; the disks stay in the drives (`Apple2` ejects them) |
| `hardDisk` | `HardDiskCard` | 1 | 7 | 7 (`hardDiskEnabled`) | out | its images stay attached (`Apple2` detaches them) |
| `mouse` | `MouseCard` | 1 | 4 | 4 (`mouseEnabled`) | out | |
| `thunderClock` | `ThunderClockCard` | 1 | 1‑7 | 5 (`thunderClockEnabled`) | out | only with `ThunderClockPlus.rom` (else not among the cards) |
| `mockingboard` | `MockingboardCard` | 2 | 1‑7 | the first free of 4, 5, 2 (`mockingboardEnabled`) | out | |
| – | a host's (`insert(_:slot:)`) | | 1‑7 | | in | the machine's card in its slot comes out, and none goes in |

The mouse card's and the hard disk's firmware is written for their slot
(the mouse's screen holes, the hard disk's unit number), so they go there
only. On the //e, slot 3's ROM page is the internal 80‑column firmware's
unless a program sets SLOTC3ROM.

`put(_:inSlot:)` puts a card of a kind in a slot (nil: empties it), the
card there out; one of a kind the machine has one of moves from its slot.
`canPut(_:inSlot:)` says whether it can go: one of its slots, no host's
card there, and one left of the kind (a third Mockingboard can't) – a
menu greys out the rest. `slotKinds` has the kind in each slot. The
switches (`mouseEnabled`, …) put one in its usual slot, or all of the
kind out; a Mockingboard in their way moves on to the first free of 4, 5,
2 (as it did when that was its only rule).

`Apple2Machine.cards` lists them all, plugged in or not (`isPlugged`,
each with its `slot` – out, the last it was in – `name` and `kind(of:)`);
`plug(_:_:)` puts one in its `slot` or takes it out (`canUnplug`), and
`slots` has the ones in. The machine's own start afresh as they go in or
out (the language card's RAM cleared), a host's goes as it is. The state
keeps which are in, and where. `Apple2` has them for a menu: `slots`
(`SlotStatus`: the kind in each of 1‑7, a host's card, the `choices`),
`put(_:inSlot:)`, `cardSlots` (the layout, kept across a model switch: a
host keeps it for its next launch) and `languageCard`. As the Disk II
comes out of the machine (not just moves to another slot), `Apple2` ejects
its disks, and as the hard disk controller does, it detaches its images –
what was written put in their files first, as `eject` and
`detachHardDisk` do.

The Disk II's switches go to it straight, and the language card's flags
are kept in the machine (`cardReadsRAM`, `cardWritesRAM`): code reading
$C0EC or running in the ROM goes no slower than before the cards were
classes.

## Language card ($C080‑$C08F)

16K of RAM for $D000‑$FFFF: $E000‑$FFFF once, $D000‑$DFFF twice (bank 1 and
bank 2). Address bits of $C080 + n:

| n | Read | Write |
|---|---|---|
| 0 / 8 | RAM | protected |
| 1 / 9 | ROM | RAM, after two reads in a row |
| 2 / A | ROM | protected |
| 3 / B | RAM | RAM, after two reads in a row |

Bit 3 picks the bank: 0‑3 are bank 2, 8‑B bank 1. Write‑enable ("pre‑write")
needs two *reads* of an odd switch in a row. A write to an odd switch
doesn't count and clears pre‑write. Any access to an even switch protects
the RAM. This follows AppleWin and *Understanding the Apple II* 5‑23. RESET
and power‑on: read ROM, write RAM, bank 2.

## Keyboard

`Keyboard` is the latch at $C000 (the last key, bit 7 – the strobe – set
until $C010 clears it) and the keys held down. The host tells the machine
keys going down and up (`keyDown(ascii, id:)`, `keyUp(id:)`, `releaseKeys`
when it loses the keyboard, the id its own number for the key) and drops
its own repeats; `press(ascii)` types a key that doesn't stay down (the
on‑screen keyboard, scripts).

* **Any key down.** On the //e, $C010 reads bit 7 set while a key is held,
  the latch's key below.
* **Auto‑repeat** is the //e's keyboard encoder's: the newest key held is
  typed again after `Keyboard.repeatDelay` (half a second), then every
  `repeatPeriod` (15 a second); letting go of it stops the repeat. It is
  worked out where the latch is read, at that cycle, so it is the same
  however the CPU is run. The ][ and ][+ don't repeat (their REPT key isn't
  emulated).

`KeyMap` maps the Mac's keys (and a hardware keyboard's on
iOS, tvOS, visionOS: the same) to ASCII:

| Mac | Apple | Code |
|---|---|---|
| letters | capitals (the ][+ has no lower case) | $41‑$5A |
| Return, Enter | RETURN | $0D |
| ←, delete | ← (backspace) | $08 |
| → | → (retype) | $15 |
| ↑ / ↓ | Ctrl‑K / Ctrl‑J (as the //e's arrows) | $0B / $0A |
| esc | ESC | $1B |
| Ctrl + letter or @ [ \ ] ^ _ | control code | $00‑$1F |

Characters come from the Mac's layout (`event.characters`), so `[ ] @ \ |`
typed with ⌥ (German layout) arrive as themselves. ⌘ keys go to the menus.

`Apple2Machine.type(text)` (*Paste as Keys*) queues keys. Each one goes in when the
latch is clear and 2000 cycles have passed since the code cleared it.

## Game port

`GamePort`: four paddles (`paddles`, 0‑255, nil: nothing plugged in), three
push buttons (`buttons`: the host's keys) and a two‑axis joystick
(`joystick`: paddles 0 and 1, buttons 0 and 1).

* $C070 starts each paddle's timer (a 558) for its position ×
  `GamePort.cyclesPerStep` cycles: 2816 / 255 ≈ 11.04, as AppleWin (from
  KEGS) – PREAD's loop counts 11 cycles a step. A paddle at 255 counts as
  287 (KEGS): a joystick all the way over outlasts a program's count of
  0‑255, as real sticks do. $C064 + n reads bit 7 set up to and at the
  timer's last cycle.
* A timer still running isn't restarted by $C070 (AppleWin, GH#985).
* Nothing plugged in: the timer never runs out (bit 7 stays set, PREAD
  reads 255), as on the Apple with an open input.
* A game controller is the joystick (`GameControllers`, UI): the left stick
  or the d‑pad, its round gate stretched to the square one, a fifth of the
  way out the middle; A/X button 0, B/Y button 1. `Apple2` reads it every
  frame (`readGameController`). `Apple2.joystick` (on by default) plugs a
  joystick in: the controller's, or one let go in the middle while none is
  connected. Off, nothing is plugged in: a program reads the paddles as all
  the way right and down (some games take that for a joystick held right,
  others for no joystick and use the keys), and a controller is ignored.
* `Apple2.joystickMode` `.paddles`: the stick steers paddles that stay where
  they are left (`PaddleSteering`), as `Apple2.paddleSettings` has it: the
  speed all the way over, the curve up to it, the time to go up it, and how
  far they go to both sides of the middle (`range`, 0-1). The defaults fit Galaxian: its ship moves a step a round of the
  game's loop, about 18 a second, which a paddle at 20 steps a second
  matches (its read loop takes 12 cycles a step, not 11), and only between
  paddle positions 83 and 190 (a `range` of 0.49 is 65 to 190).

A host's own routine reads them at a cycle of its own: `triggerPaddles(at:)`,
`paddleRunning(_:at:)`, `readKeyboard(at:)`, `clearKeyStrobe(at:)`.

## Clocks

Two, each keeping the host's time (`Apple2Machine.clockTime`, for a test
its own): a card ProDOS finds by itself, and a chip a program needs its
own driver for, which has the year as well.

**ThunderClock Plus** (`ThunderClockCard`, slot 5, `thunderClockEnabled`;
`Apple2.thunderClock`). Its own firmware runs (`ThunderClockPlus.rom`):
the first page at $Cn00, where ProDOS looks for $08 $28 $58 $70 at $Cn00,
$Cn02, $Cn04, $Cn06, and the 2K at $C800. ProDOS's driver writes `#`
(numeric) to $Cn0B, then $Cn08 puts the time in the input buffer, $200:
`MO,DW,DT,HR,MN,SC` and RETURN (month, day of the week 00 Sunday, day,
hour, minute, second). The firmware talks to a NEC µPD1990AC
(`UPD1990AC`) through $C080 + slot × 16: written, bit 0 DATA IN, 1 CLK, 2
STB, 3‑5 the command C0‑C2; read, bit 7 DATA OUT. Its 40‑bit register, low
bit first: seconds, minutes, hours, day (BCD), day of the week and month
(4 bits each). The commands, taken as STB goes high: 0 hold, 1 shift (at
each rise of CLK, DATA IN in at the top, DATA OUT the low bit), 2 set the
time from the register (kept as how far it is from the host's: the chip is
battery‑backed, a power cycle keeps it), 3 the time into the register; 4‑7
(test pulses) nothing. Holding or reading, DATA OUT is a 1 Hz signal.

The chip has **no year**: ProDOS works it out from the date and the day
of the week with a table of 7 years in its driver. ProDOS 2.4.1's is
1993‑1998, so it dates files in 2026 as 1998 (the day and time right);
a ProDOS with a newer table gets the year right while it lasts.

**No‑Slot Clock** (`NoSlotClock`, a Dallas SmartWatch DS1216,
`noSlotClockEnabled`; `Apple2.noSlotClock`). Under a ROM, reached through
its addresses as in AppleWin: the //e's internal ROM at $C300‑$C3FF
(while it is the one there) and at $C800‑$C8FF with INTCXROM on; the
][/][+'s at $F800‑$FFFF while the ROM is read and the language card's RAM
isn't written. An access with A2 low writes the bit on A0, one with A2
high reads the bit on D0, the rest of the byte the ROM's. Until 64 bits
written match $5CA33AC55CA33AC5 (low bit first; a read starts over, a bit
that doesn't match ignores the rest) the ROM reads as it is; then 64 bits
come out, low first, two BCD digits each: hundredths, seconds, minutes,
hours, day of the week (1 Sunday), day, month, year (00‑99). Written, the
bits go nowhere (the host's time stays). ProDOS has no driver for it:
`NS.CLOCK.SYSTEM` on the boot disk is one – from a2stuff's ProDOS drivers,
https://github.com/a2stuff/prodos-drivers (*Releases*: a disk image, `prodos-drivers.po`, with it and the
others). Copy it to the boot disk as the first `.SYSTEM` file: it installs
the driver if it finds the clock and starts the next `.SYSTEM` file (put
`BASIC.SYSTEM` or `QUIT.SYSTEM` after it). The 1990 original (AppleWin's
`docs/NoSlotClock`) looks at $C300, $C100‑$C700 and $C800 only, so on a
][/][+ (the clock at $F800) it finds none; `Playground/noslotclock.bas`
reads the clock without a driver.

## Mouse

`MouseCard`, an AppleMouse II in slot 4, is one of the machine's cards
(*Cards*), in while `mouseEnabled` (else the slot is empty); put in, it
starts afresh. The card's ROM and microcontroller aren't
emulated (AppleWin runs Apple's firmware): its ROM page has what programs
look for – the Pascal firmware's bytes ($Cn05 $38, $Cn07 $18, $Cn0B $01),
the mouse's ID ($Cn0C $20, $CnFB $D6), the firmware's table at $Cn12‑$Cn19 –
and an RTS at each routine ($Cn80 on), where the machine runs it (a trap of
the CPU's, before the hooks) and returns, the carry clear (set:
failed).

| Routine | Does |
|---|---|
| SETMOUSE | mode = A (0‑$0F; carry set past): bit 0 on, bits 1‑3 interrupt on movement, button, VBL |
| SERVEMOUSE | the card's interrupt: its bits 1‑3 into the status hole, the IRQ line let go; carry set if it wasn't the card's |
| READMOUSE | position and status into the screen holes; moved and pressed cleared |
| CLEARMOUSE | position 0, 0 |
| POSMOUSE | position from the screen holes |
| CLAMPMOUSE | A = 0: x bounds, 1: y bounds, from slot 0's holes ($0478/$0578 low, $04F8/$05F8 high) |
| HOMEMOUSE | position at the bounds' top left |
| INITMOUSE | as at power‑on: bounds 0‑1023, position 0, mode 0 |

Screen holes of slot 4: X $047C/$057C, Y $04FC/$05FC (low, high), status
$077C, mode $07FC. The status: bit 7 the button down (or pressed since the
last read, so a click between two reads isn't lost), bit 6 down at the last
read, bit 5 moved since the last read, bits 1‑3 the interrupts SERVEMOUSE
found. `reportsClickOnce` (a program's own way, not the card's): bit 7 only
at the first read after a press, never bit 6.

The host moves it in the card's counts (`moveMouse(dx:dy:)`, y down) and
presses its button (`mouseButton(down:)`); the mouse moves only while on.
`Apple2` has the same, in fractions of a count kept for the next move, and
`Apple2View` drives them: 280 counts across the view.  On macOS a click in
the screen captures the pointer (hidden and held still) until ⌘ is pressed
or the window goes to the back; on iOS, iPadOS and visionOS a finger or the
pointer moved moves the mouse, a tap or click clicks, a touch held (or a
click held) drags, and a two-finger tap brings up the keyboard.  Programs
look for the card as they start: put it in, then boot.

**Interrupts.** The card holds the IRQ line while an interrupt waits
(movement or the button, with their mode bits; a vertical blank, at line
192 of each frame, with bit 3). `Apple2Machine.step` takes it (unless I is
set) before each instruction: a host running the CPU itself steps there,
not `cpu.step`. A call takes no time.

## Mockingboard

`MockingboardCard` (Peripheral/MockingboardCard.swift), a Mockingboard C
without its speech chip (an SSI‑263): two 6522 VIAs, each driving an
AY‑3‑8913 sound chip – the first the left channel, the second the right.
After AppleWin (`Mockingboard.cpp`, `6522.cpp`).

**Two cards** (`mockingboards`), each in any of slots 1‑7 it is put in
(`put(.mockingboard, inSlot:)`): 12 voices, as Ultima V plays at most.
The switch (`mockingboardEnabled`, `Apple2.mockingboard`) puts the first
in the first free one of 4, 5 and 2: 4, where programs look first (most
scan all slots for it); 5 while the mouse card is in 4 (mouse programs
expect it there only); 2 while the ThunderClock is in 5 as well. None
free, it stays out; off, both come out. Programs find a card by its timer
(two reads of $Cn04 differ); Ultima V doesn't look, it is told the slots
(Data/README.md, `ultima5music.py`).

**Registers.** It has no ROM: $Cn00‑$Cn7F are the first VIA's 16
registers, $Cn80‑$CnFF the second's (repeated every 16 bytes). A read or
write there is timed at the instruction's 4th cycle, where an absolute
LDA/STA makes it (the CPU doesn't say which cycle; detection code compares
two reads of the same kind, so their difference is exact).

| Reg | | |
|---|---|---|
| 0 / 1 (F) | ORB / ORA | the ports: port A the sound chip's data bus, port B bits 0‑2 its BC1, BDIR, /RESET; inputs read high |
| 2 / 3 | DDRB / DDRA | the pins driven (1) |
| 4 / 5 | T1C‑L / T1C‑H | timer 1: read, its counter (L clears its flag); written, the latch, H then starts it |
| 6 / 7 | T1L‑L / T1L‑H | timer 1's latch (H clears its flag) |
| 8 / 9 | T2C‑L / T2C‑H | timer 2: read, its counter (L clears its flag); written, L the latch, H starts it |
| B | ACR | bit 6: timer 1 free‑running (else one‑shot) |
| D | IFR | the flags (bit 6 timer 1, 5 timer 2); bit 7 any enabled; writing 1s clears them |
| E | IER | bit 7 set: enable the bits given, else disable them; reads with bit 7 set |

The timers count at the CPU's clock, worked out from the cycle they were
last at rather than ticked. Timer 1 counts down from its latch to $FFFF (it
flags there) and reloads: every latch + 2 cycles. Free‑running it flags
each time, one‑shot only the first. Timer 2 flags once, then counts on from
$FFFF. At power‑on timer 1's latch is $FFFF (as in AppleWin: detection code
times it). A VIA holds the IRQ line while an enabled flag is set; the card
is served before each instruction, and only works the timers out at the
cycle the next enabled one times out.

**The sound chips.** With /RESET low a chip clears its registers. Else BDIR
BC1 (BC2 tied high) say what it does with port A, from inactive (00) only:
11 latch a register's number (0‑15), 10 write it, 01 read it (port A's
inputs then read it), 00 back to inactive. A program writes a register as
`ORA ← n; ORB ← 7; ORB ← 4; ORA ← value; ORB ← 6; ORB ← 4`
(`Playground/mockingboard.bas`, `mockingboard-test.bas`). Registers: 0‑5 the
three tones' periods (12 bits), 6 the noise's (5), 7 the mixer (tone off bits 0‑2, noise off
3‑5), 8‑10 the amplitudes (4 bits, bit 4: the envelope's), 11‑12 the
envelope's period, 13 its shape.

**Sound** (`Emulator/PSGSound.swift`). The card records every register
write with its cycle (`MockingboardCard.writes`, when not nil, as the
speaker's clicks; `takePSGWrites`). `PSGRenderer` runs a chip from its
registers a tick (8 cycles; the AY runs at the Apple's clock) at a time:
the tones flip every `period` ticks (clock / (16 × period) Hz), the noise
(a 17‑bit shift register, bit 0 ⊕ bit 3) and the envelope (16 levels, the
CONT/ATT/ALT/HOLD shapes) step every 2 × `period` ticks, and a channel is
on while its tone and its noise are high, each unless the mixer leaves it
out (both out: on, its amplitude a level – how samples are played). The
16 amplitudes are measured ones (Matthew Westcott's, as AppleWin and FUSE
have them), not the data sheet's. `MockingboardStream` puts the writes in
at their ticks, averages the ticks of each 44.1 kHz sample, takes out the
DC (a high pass at about 35 Hz) and gives left and right in turn. Two
cards: `takePSGWrites` numbers the second's chips 2 and 3, in cycle order
with the first's; each card's first chip is on the left, its second on the
right, the cards summed (chips 2 and 3 rendered only once written to). A
stretch starts with a write or with the chips sounding, and rests once
they are silent and nothing was written for ¼ s; paused, it fades out.
`SoundPlayer` plays it on a stereo node of its own, at the same `volume`.

`Data/headless.sh --mockingboard … --mb-wav PATH` writes it as a stereo
WAV. `mockingboard.bas` checks both VIA timers in slots 4 and 5 and plays
the iMac startup chord, F♯ major tuned about 30 cents flat, with six voices
on either card or twelve voices across both. `mockingboard-test.bas`
with cards in 4 and 5 (`--slot 4 mockingboard --slot 5 mockingboard`):
each card's voices on its side (260/328/388 Hz left, 524/656/788 right,
the second card the same), noise on both, the envelope, and a 12‑voice
chord in both channels (louder, not clipped).

## The display

`Screen.render` draws the screen from memory once per frame, in the mode the
switches are in at that moment. It draws the video's dots: 560 × 192, two
dots a pixel, shown twice as high (560:384). Text uses two dots a pixel.
Hi‑res needs the dots, because a byte with the palette bit set is shown half
a pixel to the right, and lo‑res and double hi‑res *Color* because a
colour lies on them as a pattern of lit dots. Three styles (`Screen.Style`, `Apple2View`'s `style`):

| Style | Hi‑res | Double hi‑res | Lo‑res | Text |
|---|---|---|---|---|
| Color | colours with dark gaps, the half‑pixel shift | a colour a dot, dark gaps, fringes | 16 colours, their dots lit, dark gaps, fringes | white |
| Color Filled | colours filled in, no shift | 140 pixels of 4 dots | 16 colours, solid | white |
| Mono | green dots, the half‑pixel shift | green dots | the colours' dots in green (lines down a block) | green |

**Text rows** are interleaved: row r starts at
`page + (r mod 8) × $80 + (r div 8) × $28`. Bytes $x78‑$x7F of each $80 are
the "screen holes" (used by the firmware and the slots).

**Character codes** (][ and ][+):

| Code | Shows |
|---|---|
| $00‑$1F | inverse @ A‑Z [ \ ] ^ _ |
| $20‑$3F | inverse space ! " … 0‑9 … ? |
| $40‑$7F | the same, flashing (inverse about 2 times a second) |
| $80‑$BF | normal @…_ then space…? |
| $C0‑$FF | normal, as $80‑$BF (no lower case: $E0‑$FF show as $A0‑$BF) |

The font is `Charset.glyphs`: 96 glyphs (ASCII $20‑$7F, 8 rows × 7 dots,
bit 0 leftmost), made by `Data/charset.py` from a bitmap
font file, then the enhanced //e's 32 MouseText glyphs (from glyph
`Charset.mouseText` on, as its video ROM has them). The //e shows the
lower case at $E0‑$FF; with ALTCHARSET ($C00F) $40‑$7F are inverse instead
of flashing, $60‑$7F lower case. The enhanced //e shows MouseText at
$40‑$5F then, as it is, not inverse (the unenhanced //e inverse capitals):
apples, pointer, hourglass, check marks, a running man (two glyphs),
arrows, scroll arrows, a folder (two), lines and corners for windows and
menus.

**80 columns** (the //e's 80COL, $C00D): each text row is 80 characters,
aux memory's byte then main memory's at each of the 40 addresses, 7 dots
each. With mixed graphics the last 4 rows too.

## The //e

`Apple2.Model.apple2e`, the unenhanced //e (6502), and
`.apple2eEnhanced`, the enhanced //e (65C02, its ROM: lower case in
Applesoft, MouseText in its firmware), both with 128K: an extended
80‑column card in the aux slot (to take out: `auxCardEnabled`, *Without
the 80‑column card* below).

* **ROM:** 16K from $C000. $D000‑$FFFF as on the ][+. $C100‑$CFFF is
  its own firmware when INTCXROM ($C007) is on; $C300 is (unless
  SLOTC3ROM, $C00B), and reading it brings in $C800‑$CFFF until $CFFF is
  touched. Otherwise the slots' ROMs (the Disk II's at $C600).
* **Switches** ($C000‑$C00F written): 80STORE, RAMRD, RAMWRT, INTCXROM,
  ALTZP, SLOTC3ROM, 80COL, ALTCHARSET, off/on. Read at $C011‑$C01F, bit 7,
  with BSRBANK2, BSRREADRAM, VBL ($C019: 1 outside the vertical blank,
  from the cycle count) and the video switches; only $C010 clears the
  keyboard strobe. RESET turns them all off (and 80COL, ALTCHARSET).
* **Aux memory:** 64K more, the bank picked page by page
  (`Apple2Machine.banks(of:)`):

  | Pages | Read from / written to aux |
  |---|---|
  | $00‑$01 (zero page, stack) and the language card ($D000‑$FFFF, its own 16K) | ALTZP |
  | $04‑$07 (text page 1) | with 80STORE: PAGE2; else RAMRD / RAMWRT |
  | $20‑$3F (hi‑res page 1) | with 80STORE and HIRES: PAGE2; else RAMRD / RAMWRT |
  | the rest of $02‑$BF | RAMRD / RAMWRT |

  With 80STORE, PAGE2 picks the bank and page 1 is shown
  (`Apple2Machine.displayMode`).
* **Keyboard:** lower case from the Mac's keys and in `type` once
  `Apple2.capsLock` is off (it starts on). The unenhanced //e's Applesoft
  takes commands in capitals only; the enhanced //e's takes them in lower
  case too.

**Without the 80‑column card** (`Apple2Machine.auxCardEnabled` false,
`Apple2.auxCard`; headless `--no-aux-card`): a 64K //e. The switches
still switch and read back, but aux memory – below $C000 and the
language card's aux banks – reads `noAuxByte` ($A0; the real machine's
floating bus) and its writes go nowhere: the aux half of `banks` holds
$A0, a page written to aux is one of the `ioWritePages` and `write`
drops the byte, and the language card's RAM with ALTZP on isn't put in
flat memory (`read` gives $A0, `write` nothing). The firmware's test
finds no card: PR#3 gives slot 3 to a card there (SLOTC3ROM; an empty
slot hangs, as on the real //e), and ProDOS's MACHID has 64K and no
80‑column card (`10100000` against `10110010`). Aux memory is cleared
as the card goes in or out; states keep it.

**Aux memory in flat memory.** The CPU's `mem` is 64K, so each page below
$C000 holds the bank the CPU reads there; the other bank's copy of the
page is in `banks` (main at 0, aux at $C000; the copy of the bank in
`mem` is stale there). After every switch of the memory (`mapAuxMemory`),
a page whose read bank changed is swapped: `mem`'s 256 bytes to `banks`,
the other bank's from `banks`. A page read from one bank and written to
the other (RAMRD ≠ RAMWRT) is one of the CPU's `ioWritePages`: its reads
come from `mem` at full speed, its writes go through `write` to `banks`.
ALTZP swaps the language card's RAM for the other bank's
(`otherLanguageCardRAM`). As in AppleWin, a switch costs a few page
copies; code that flips PAGE2 with 80STORE on for every byte it writes
(double hi‑res drawing) swaps 32 pages each time, still far faster than
real time. The display (`withMemory`) copies the pages in `mem` to
`banks` first, then draws from both.

**Double hi‑res** (80COL, DHIRES, HIRES, graphics): each line is 560 dots,
40 bytes of aux memory and 40 of main in turn (aux first), 7 dots a byte,
bit 0 first, from the hi‑res page's addresses (page 2 at $4000 in both
banks). A dot's place in the colour cycle (its position mod 4) gives it
its bit of a lo‑res colour (`Screen.loresColours`): dot 0 → bit 1, dot 1 →
bit 2, dot 2 → bit 3, dot 3 → bit 0. That is how lo‑res colours lie on the
dots, so double hi‑res shows lo‑res colour n where its dots repeat n's
pattern.

* *Color Filled*: as an RGB card (the Video‑7 kind: Apple's Extended
  80‑Column Text/AppleColor card, Le Chat Mauve) shows it on an RGB
  monitor, in the card's mode (`VideoMode.rgb`). A program sets the mode
  by turning annunciator 3 off then on ($C05E, $C05F) twice, 80COL off
  for a 1 and on for a 0 each time; RESET sets 00.
  * 00 (and 01, 160 pixels a line on some cards): every 4 dots, from the
    line's start, are one of 140 pixels, of the colour their bits make. No
    fringes between pixels.
  * 11: the 560 dots in black and white – sharp text.
  * 10, mixed: a byte with bit 7 set in colour, else its 7 dots in black
    and white (text beside pictures). A colour pixel ends where a black
    and white byte starts; one begun in a black and white byte shows its
    last dot until the next pixel.
* *Color*: as a composite monitor shows it (and as hi‑res *Color*): each
  dot takes the colour of the 4 dots from the one before it to the second
  after it, so colours fringe where they meet and detail finer than 4 dots
  shows. A lit dot is in that colour, an unlit one with lit dots within 3
  on both sides (a gap) at 40 % (`gapShade`), any other black.
* *Mono*: the dots.

**Double lo‑res** (80COL, DHIRES, lo‑res): 80 × 48 blocks, aux memory's
then main's, 7 dots wide; an aux block's colour is its nibble rotated a bit
to the left, as AppleWin has it (it is 7 dots, a phase of 3, ahead).

**Lo‑res:** each text byte is two blocks, low nibble on top. 16 colours
(`Screen.loresRGB`), from their luma and chroma (`Screen.loresYIQ`: Y in
quarters, I and Q in halves) by the NTSC YIQ matrix, the chroma at 0.52
(`Screen.chroma`), clipped:

| n | Colour | Y | I | Q | RGB |
|---|---|---|---|---|---|
| 0 | black | 0 | 0 | 0 | 0, 0, 0 |
| 1 | magenta | 0.25 | 0.5 | 0.5 | 168, 3, 103 |
| 2 | dark blue | 0.25 | −0.5 | 0.5 | 42, 39, 250 |
| 3 | purple (hi‑res violet) | 0.5 | 0 | 1 | 210, 42, 255 |
| 4 | dark green | 0.25 | −0.5 | −0.5 | 0, 125, 24 |
| 5 | grey 1 | 0.5 | 0 | 0 | 128, 128, 128 |
| 6 | medium blue (hi‑res blue) | 0.5 | −1 | 0 | 1, 164, 255 |
| 7 | light blue | 0.75 | −0.5 | 0.5 | 169, 166, 255 |
| 8 | brown | 0.25 | 0.5 | −0.5 | 86, 89, 0 |
| 9 | orange (hi‑res orange) | 0.5 | 1 | 0 | 254, 91, 0 |
| 10 | grey 2 | 0.5 | 0 | 0 | 128, 128, 128 |
| 11 | pink | 0.75 | 0.5 | 0.5 | 255, 130, 231 |
| 12 | light green (hi‑res green) | 0.5 | 0 | −1 | 45, 213, 0 |
| 13 | yellow | 0.75 | 0.5 | −0.5 | 213, 216, 5 |
| 14 | aquamarine | 0.75 | −0.5 | −0.5 | 87, 252, 152 |
| 15 | white | 1 | 0 | 0 | 255, 255, 255 |

Hi‑res's four colours (`Screen.hiresRGB`) and double hi‑res's sixteen are
these. *Color Filled* draws each block solid in its colour.
*Color* draws it as a composite monitor shows it, the same as double
hi‑res *Color*: the colour lies on the block's dots as its bits (dot d
shows bit (d + 1) mod 4, as above), lit dots in the colour, unlit ones
between them at 40 % (`gapShade`). Every colour but black and white gets
the vertical lines hi‑res *Color* shows, and colours fringe where blocks
meet.

**Hi‑res lines:** line y starts at
`page + (y mod 8) × $400 + ((y div 8) mod 8) × $80 + (y div 64) × $28`.
Each byte holds 7 pixels (bit 0 leftmost) plus a palette bit (bit 7).
Colours (`Screen.HiresLine`: `draw`, `filledColour`):

* a lit pixel next to another lit one: white;
* a lit pixel alone: violet/green (palette bit clear) or blue/orange (set),
  by even/odd column;
* an unlit pixel between two lit ones (a gap in a colour): their colour,
  at 40 % brightness in *Color* (`gapShade`), full in *Color Filled*.

The pixels are then placed on the dots (`hiresDots`). A byte's 7 pixels
take the 14 dots from column × 14. With the palette bit set, the byte is one
dot later: the dot it skips repeats the dot before it, and its last half
pixel takes the next byte's first dot when that byte isn't shifted.
*Color Filled* doesn't shift: each pixel is two dots where its column is.
There are no NTSC artefacts beyond that.

**Mixed:** graphics for rows 0‑19 (lines 0‑159), text rows 20‑23.

## The speaker

Each access to $C030 flips the speaker's cone. The machine records the
CPU cycle of each click (`Apple2Machine.clicks`, when not nil). `Apple2` takes
them each frame (`takeClicks`) and renders them to the cycle
(`Emulator/Speaker.swift`, `SpeakerRenderer`):

* the sound is a square wave with an edge at every click;
* each 44.1 kHz sample (23.14 cycles) is the average of the wave over it;
* a high pass at about 35 Hz takes out the DC, as the speaker's coupling
  does, so the cone settles after the last click.

`SpeakerStream` keeps the cone and the filter from frame to frame. A
stretch of sound goes on through silences of up to ¼ s, then rests. A new
stretch starts with 1/25 s of silence ahead, so a late frame doesn't break
it up. `UI/SoundPlayer.swift` queues the samples on an `AVAudioPlayerNode`;
a new stretch first drops what is still queued, so it plays at once.

The Mockingboard's sound chips play alongside, in stereo (*Mockingboard*).

The ][+ beeps at power‑on: the monitor's BELL, 192 clicks in about 0.1 s,
about 940 Hz (`Data/headless.sh --run 1 --wav beep.wav`).
