"""Ultima V music disk: a copy of the program disk (side 1) that boots straight
into the music player, its setup (MUPARMS) kept on the disk itself.

usage: ultima5music.py SIDE1.dsk OUT.dsk [SLOT=TYPE ...]
  TYPE: 1 Mockingboard A, 2 Sound I, 3 Mockingboard C, 4 Sound II,
        5 Sound/Speech I, 6 Phasor (default: 4=3, a Mockingboard C in slot 4)
"""
import sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parent))
import dsk  # noqa: E402

CHIPS = {1: 2, 2: 1, 3: 2, 4: 2, 5: 1, 6: 4}   # AY chips per card type (MUSIC $803C)


class Disk(dsk.Image):
    def write_block(self, n, data):
        assert len(data) == 512 and self.order == "dos" and not self.blocks
        t, k = divmod(n, 8)
        d = bytearray(self.data)
        for half, s in enumerate((2 * k, 2 * k + 1)):
            o = t * 4096 + dsk.DOS_ORDER[dsk.PRODOS_TO_PHYSICAL[s]] * 256
            d[o:o + 256] = data[half * 256:(half + 1) * 256]
        self.data = bytes(d)

    def file(self, name):
        return next(f for f in self.prodos_files() if f["name"] == name)

    def patch(self, name, address, new, old):
        """Bytes `old` at `address` of file `name` (a BIN at its aux type) become `new`."""
        f = self.file(name)
        assert f["storage"] == 2, "a sapling"
        ib = self.block(f["key"])
        offset = address - f["aux"]
        n, o = divmod(offset, 512)
        b = ib[n] | ib[256 + n] << 8
        blk = bytearray(self.block(b))
        assert o + len(new) <= 512
        assert bytes(blk[o:o + len(old)]) == old, f"{name} ${address:04X}: {blk[o:o + len(old)].hex()}"
        blk[o:o + len(new)] = new
        self.write_block(b, bytes(blk))

    def add_seedling(self, name, data, ftype, aux, access=0xE3):
        assert len(data) <= 512 and all(f["name"] != name for f in self.prodos_files())
        head = bytearray(self.block(2))
        bitmap_block = head[4 + 0x23] | head[4 + 0x24] << 8     # bit_map_pointer
        total = head[4 + 0x25] | head[4 + 0x26] << 8            # total_blocks
        bm = bytearray(self.block(bitmap_block))
        free = next(n for n in range(total) if bm[n // 8] & 0x80 >> n % 8)
        bm[free // 8] &= ~(0x80 >> free % 8) & 0xFF
        self.write_block(bitmap_block, bytes(bm))
        self.write_block(free, bytes(data) + bytes(512 - len(data)))
        b, first = 2, True
        while b:
            blk = bytearray(self.block(b))
            for i in range(13):
                o = 4 + i * 0x27
                if (first and i == 0) or blk[o] >> 4:
                    continue
                e = bytearray(0x27)
                e[0] = 0x10 | len(name)
                e[1:1 + len(name)] = name.encode()
                e[0x10] = ftype
                e[0x11:0x13] = free.to_bytes(2, "little")
                e[0x13:0x15] = (1).to_bytes(2, "little")
                e[0x15:0x18] = len(data).to_bytes(3, "little")
                e[0x1E] = access
                e[0x1F:0x21] = aux.to_bytes(2, "little")
                e[0x25:0x27] = (2).to_bytes(2, "little")             # header pointer: the volume dir
                blk[o:o + 0x27] = e
                self.write_block(b, bytes(blk))
                head = bytearray(self.block(2))
                count = head[4 + 0x21] | head[4 + 0x22] << 8                 # file_count at +$25
                head[4 + 0x21:4 + 0x23] = (count + 1).to_bytes(2, "little")
                self.write_block(2, bytes(head))
                return
            first = False
            b = blk[2] | blk[3] << 8
        sys.exit("volume directory full")


def main(src, out, *cards):
    d = Disk(src)
    # STARTUP: after loading TEMP.SUBS, MAIN.SUBS, HTXT ($891D) and setting up ($E06F),
    # go to the menu's "Activate Music" ($890E: DINKEYDOS runs MUSIC) instead of the intro;
    # clear the type-ahead count ($B8) as the intro does ($83EB) – else, with RAM not zeroed at
    # power-on (AppleWin's), the menus take the buffer's garbage ($07E0: spaces) as keys
    d.patch("STARTUP", 0x81A4, bytes.fromhex("A90085B84C0E89"), bytes.fromhex("AD00C0C992D014"))
    # MUSIC: no switch to /BRITANNIA for MUPARMS ($8504 returns at once): load and
    # save it on this disk (the prefix stays /ULTIMA5)
    d.patch("MUSIC", 0x8504, bytes([0x60]), bytes.fromhex("20"))
    # MUPARMS: $0360 AY chips in use, $0361-$0367 card type by slot, $0369 MIDI
    setup = bytearray(128)
    for card in cards or ("4=3",):
        slot, kind = map(int, card.split("="))
        assert 1 <= slot <= 7 and kind in CHIPS
        setup[slot] = kind
    setup[0] = sum(CHIPS[k] for k in setup[1:8] if k)
    assert setup[0] <= 4, "at most 4 AY chips (12 voices)"
    d.add_seedling("MUPARMS", setup, 0x06, 0x8000)
    open(out, "wb").write(d.data)
    print(f"{out}: setup {setup[:8].hex(' ')}")


if __name__ == "__main__":
    main(*sys.argv[1:])
