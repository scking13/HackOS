#!/usr/bin/env python3
"""
Generates packages/peanutgb/builtin_rom.h containing an authentic 32 KB
Sharp SM83 (Game Boy DMG) homebrew demo ROM ("HACKBOY DEMO"):
  - Valid Nintendo logo & header checksum (passes Peanut-GB gb_init!)
  - Framed 20x18 BG tile arena
  - 3-tile player paddle sprite controlled by D-Pad Left/Right/Up/Down
  - Bouncing ball sprite with wall & paddle collision
"""
import os
import struct

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "packages", "peanutgb", "builtin_rom.h")

# Official Nintendo logo bitmap (required by Game Boy header check / boot)
NINTENDO_LOGO = bytes([
    0xCE,0xED,0x66,0x66,0xCC,0x0D,0x00,0x0B,0x03,0x73,0x00,0x83,0x00,0x0C,0x00,0x0D,
    0x00,0x08,0x11,0x1F,0x88,0x89,0x00,0x0E,0xDC,0xCC,0x6E,0xE6,0xDD,0xDD,0xD9,0x99,
    0xBB,0xBB,0x67,0x63,0x6E,0x0E,0xEC,0xCC,0xDD,0xDC,0x99,0x9F,0xBB,0xB9,0x33,0x3E,
])


def tile_2bpp(rows):
    """Convert 8x8 list of strings (chars '0','1','2','3') into 16-byte GB 2bpp tile."""
    out = bytearray()
    for r in rows:
        lo = hi = 0
        for ch in r:
            v = int(ch)
            lo = (lo << 1) | (v & 1)
            hi = (hi << 1) | ((v >> 1) & 1)
        out.append(lo)
        out.append(hi)
    return bytes(out)


class SM83Asm:
    def __init__(self, base=0x0150):
        self.base = base
        self.buf = bytearray()
        self.labels = {}
        self.fixups = []  # (offset, kind, label)

    def pc(self):
        return self.base + len(self.buf)

    def label(self, name):
        self.labels[name] = self.pc()

    def db(self, *vals):
        for v in vals:
            self.buf.append(v & 0xFF)

    def dw(self, v):
        self.buf += struct.pack("<H", v & 0xFFFF)

    def emit_abs(self, op, target):
        self.db(op)
        if isinstance(target, str):
            self.fixups.append((len(self.buf), "abs", target))
            self.dw(0)
        else:
            self.dw(target)

    def emit_rel(self, op, target):
        self.db(op)
        self.fixups.append((len(self.buf), "rel", target))
        self.db(0)

    def resolve(self):
        for off, kind, lbl in self.fixups:
            tgt = self.labels[lbl]
            if kind == "abs":
                struct.pack_into("<H", self.buf, off, tgt)
            elif kind == "rel":
                cur_next = self.base + off + 1
                disp = tgt - cur_next
                if not (-128 <= disp <= 127):
                    raise ValueError(f"Relative branch out of range to {lbl}: {disp}")
                self.buf[off] = disp & 0xFF
        return bytes(self.buf)


def build_rom():
    rom = bytearray(32768)
    # 0x0100: nop; jp 0x0150
    rom[0x0100] = 0x00
    rom[0x0101] = 0xC3
    struct.pack_into("<H", rom, 0x0102, 0x0150)

    # 0x0104..0x0133: Nintendo logo
    rom[0x0104:0x0134] = NINTENDO_LOGO

    # 0x0134..0x0143: Title "HACKBOY DEMO"
    title = b"HACKBOY DEMO".ljust(16, b"\x00")
    rom[0x0134:0x0144] = title
    rom[0x0147] = 0x00  # ROM ONLY
    rom[0x0148] = 0x00  # 32 KB
    rom[0x0149] = 0x00  # No cart RAM

    # Header checksum at 0x014D
    x = 0
    for i in range(0x0134, 0x014D):
        x = (x - rom[i] - 1) & 0xFF
    rom[0x014D] = x

    # Game tiles (8 tiles = 128 bytes at 0x0400)
    tiles = b"".join([
        # 0: subtle floor dot
        tile_2bpp([
            "00000000",
            "00000000",
            "00000000",
            "00010000",
            "00000000",
            "00000000",
            "00000000",
            "00000000",
        ]),
        # 1: border brick
        tile_2bpp([
            "33333333",
            "31111112",
            "31222212",
            "31222212",
            "31222212",
            "31111112",
            "32222222",
            "33333333",
        ]),
        # 2: corner block
        tile_2bpp([
            "33333333",
            "30000003",
            "30333303",
            "30322303",
            "30322303",
            "30333303",
            "30000003",
            "33333333",
        ]),
        # 3: paddle left cap (sprite)
        tile_2bpp([
            "00000000",
            "00333333",
            "03111111",
            "31222222",
            "31222222",
            "03333333",
            "00000000",
            "00000000",
        ]),
        # 4: paddle mid (sprite)
        tile_2bpp([
            "00000000",
            "33333333",
            "11111111",
            "22222222",
            "22222222",
            "33333333",
            "00000000",
            "00000000",
        ]),
        # 5: paddle right cap (sprite)
        tile_2bpp([
            "00000000",
            "33333300",
            "11111130",
            "22222213",
            "22222213",
            "33333300",
            "00000000",
            "00000000",
        ]),
        # 6: glowing ball (sprite)
        tile_2bpp([
            "00000000",
            "00333300",
            "03111130",
            "03122130",
            "03122130",
            "03222230",
            "00333300",
            "00000000",
        ]),
        # 7: arena accent block
        tile_2bpp([
            "00000000",
            "02222220",
            "02111120",
            "02100120",
            "02100120",
            "02111120",
            "02222220",
            "00000000",
        ]),
    ])
    TILES_ADDR = 0x0400
    rom[TILES_ADDR:TILES_ADDR + len(tiles)] = tiles

    # WRAM variables
    VAR_PX = 0xC000   # paddle left X (OAM coord, 16..136)
    VAR_PY = 0xC001   # paddle Y (OAM coord, default 140)
    VAR_BX = 0xC002   # ball X
    VAR_BY = 0xC003   # ball Y
    VAR_VX = 0xC004   # ball vx (+1 or -1)
    VAR_VY = 0xC005   # ball vy (+1 or -1)

    a = SM83Asm(0x0150)

    # di; ld sp, 0xFFFE
    a.db(0xF3, 0x31, 0xFE, 0xFF)

    # Wait for VBlank (LY == 144) before disabling LCD
    a.label("wait_vb_init")
    a.db(0xF0, 0x44)          # ldh a, [0x44] (LY)
    a.db(0xFE, 144)           # cp 144
    a.emit_rel(0x38, "wait_vb_init")  # jr c, wait_vb_init

    # Disable LCD
    a.db(0xAF)                # xor a
    a.db(0xE0, 0x40)          # ldh [0x40], a (LCDC = 0)
    a.db(0xE0, 0x42)          # SCY = 0
    a.db(0xE0, 0x43)          # SCX = 0

    # Copy 8 tiles (128 B) from 0x0400 -> VRAM 0x8000
    a.db(0x21); a.dw(TILES_ADDR)  # ld hl, TILES_ADDR
    a.db(0x11); a.dw(0x8000)      # ld de, 0x8000
    a.db(0x06, len(tiles))        # ld b, 128
    a.label("cp_tiles")
    a.db(0x2A)                # ldi a, [hl]
    a.db(0x12)                # ld [de], a
    a.db(0x13)                # inc de
    a.db(0x05)                # dec b
    a.emit_rel(0x20, "cp_tiles")  # jr nz, cp_tiles

    # Clear BG map 0x9800..0x9BFF to tile 0 (subtle floor)
    a.db(0x21); a.dw(0x9800)
    a.db(0x01); a.dw(0x0400)
    a.label("clr_bg")
    a.db(0xAF)
    a.db(0x22)                # ldi [hl], a
    a.db(0x0B)                # dec bc
    a.db(0x78)                # ld a, b
    a.db(0xB1)                # or c
    a.emit_rel(0x20, "clr_bg")

    # Top border (row 0, cols 0..19) = tile 1
    a.db(0x21); a.dw(0x9800)
    a.db(0x06, 20)
    a.label("top_b")
    a.db(0x3E, 1)
    a.db(0x22)
    a.db(0x05)
    a.emit_rel(0x20, "top_b")

    # Bottom border (row 17, cols 0..19) = tile 1
    a.db(0x21); a.dw(0x9800 + 17 * 32)
    a.db(0x06, 20)
    a.label("bot_b")
    a.db(0x3E, 1)
    a.db(0x22)
    a.db(0x05)
    a.emit_rel(0x20, "bot_b")

    # Side borders (rows 1..16, col 0 and col 19) = tile 1
    a.db(0x21); a.dw(0x9800 + 32)
    a.db(0x06, 16)
    a.label("side_b")
    a.db(0x36, 1)             # ld [hl], 1 (left wall)
    a.db(0x11); a.dw(19)
    a.db(0x19)                # add hl, de
    a.db(0x36, 1)             # ld [hl], 1 (right wall)
    a.db(0x11); a.dw(13)
    a.db(0x19)                # next row col 0
    a.db(0x05)
    a.emit_rel(0x20, "side_b")

    # Decorative target bricks row 3 (cols 3..16 step 2) = tile 7
    a.db(0x21); a.dw(0x9800 + 3 * 32 + 3)
    a.db(0x06, 7)
    a.label("brk_r1")
    a.db(0x36, 7)
    a.db(0x23, 0x23)          # inc hl; inc hl
    a.db(0x05)
    a.emit_rel(0x20, "brk_r1")

    # Decorative target bricks row 5 (cols 4..15 step 2) = tile 7
    a.db(0x21); a.dw(0x9800 + 5 * 32 + 4)
    a.db(0x06, 6)
    a.label("brk_r2")
    a.db(0x36, 7)
    a.db(0x23, 0x23)
    a.db(0x05)
    a.emit_rel(0x20, "brk_r2")

    # 4 corner blocks = tile 2
    for row, col in ((0, 0), (0, 19), (17, 0), (17, 19)):
        a.db(0x3E, 2)
        a.emit_abs(0xEA, 0x9800 + row * 32 + col)

    # Clear OAM (0xFE00..0xFE9F = 160 B)
    a.db(0x21); a.dw(0xFE00)
    a.db(0x06, 160)
    a.label("clr_oam")
    a.db(0xAF)
    a.db(0x22)
    a.db(0x05)
    a.emit_rel(0x20, "clr_oam")

    # Initialize sprite tiles in OAM (0..2 = paddle tiles 3,4,5; 3 = ball tile 6)
    for slot, tile in ((0, 3), (1, 4), (2, 5), (3, 6)):
        a.db(0x3E, tile)
        a.emit_abs(0xEA, 0xFE00 + slot * 4 + 2)

    # Initialize WRAM state
    for addr, val in ((VAR_PX, 72), (VAR_PY, 140), (VAR_BX, 84), (VAR_BY, 88), (VAR_VX, 2), (VAR_VY, 2)):
        a.db(0x3E, val)
        a.emit_abs(0xEA, addr)

    # Palettes: BGP = 0xE4, OBP0 = 0xE4, OBP1 = 0xD2
    a.db(0x3E, 0xE4, 0xE0, 0x47)
    a.db(0x3E, 0xE4, 0xE0, 0x48)
    a.db(0x3E, 0xD2, 0xE0, 0x49)

    # Enable LCD: LCDC = 0x93 (LCD on, unsigned 0x8000, BG on, OBJ on)
    a.db(0x3E, 0x93, 0xE0, 0x40)

    # ================= Main Loop (1 step per VBlank) =================
    a.label("main_loop")

    # Wait until LY < 144 (leave current VBlank)
    a.label("wait_nonvb")
    a.db(0xF0, 0x44)
    a.db(0xFE, 144)
    a.emit_rel(0x30, "wait_nonvb")    # jr nc, wait_nonvb

    # Wait until LY == 144 (start of VBlank)
    a.label("wait_vb")
    a.db(0xF0, 0x44)
    a.db(0xFE, 144)
    a.emit_rel(0x38, "wait_vb")       # jr c, wait_vb

    # --- Read JOYP D-Pad (select bit 4 low = 0x20) ---
    a.db(0x3E, 0x20, 0xE0, 0x00)      # ldh [0xFF00], 0x20
    a.db(0xF0, 0x00)                  # read settle
    a.db(0xF0, 0x00)
    a.db(0x47)                        # ld b, a (active-low: bit0=R, bit1=L, bit2=U, bit3=D)

    # Right (bit 0 == 0)
    a.db(0xCB, 0x40)                  # bit 0, b
    a.emit_rel(0x20, "no_right")
    a.emit_abs(0xFA, VAR_PX)
    a.db(0xFE, 136)                   # max X so 24px paddle stays inside wall
    a.emit_rel(0x30, "no_right")
    a.db(0x3C, 0x3C)                  # inc a; inc a
    a.emit_abs(0xEA, VAR_PX)
    a.label("no_right")

    # Left (bit 1 == 0)
    a.db(0xCB, 0x48)                  # bit 1, b
    a.emit_rel(0x20, "no_left")
    a.emit_abs(0xFA, VAR_PX)
    a.db(0xFE, 18)                    # min X inside left wall
    a.emit_rel(0x38, "no_left")
    a.db(0x3D, 0x3D)                  # dec a; dec a
    a.emit_abs(0xEA, VAR_PX)
    a.label("no_left")

    # Up (bit 2 == 0)
    a.db(0xCB, 0x50)                  # bit 2, b
    a.emit_rel(0x20, "no_up")
    a.emit_abs(0xFA, VAR_PY)
    a.db(0xFE, 100)
    a.emit_rel(0x38, "no_up")
    a.db(0x3D)
    a.emit_abs(0xEA, VAR_PY)
    a.label("no_up")

    # Down (bit 3 == 0)
    a.db(0xCB, 0x58)                  # bit 3, b
    a.emit_rel(0x20, "no_down")
    a.emit_abs(0xFA, VAR_PY)
    a.db(0xFE, 144)
    a.emit_rel(0x30, "no_down")
    a.db(0x3C)
    a.emit_abs(0xEA, VAR_PY)
    a.label("no_down")

    # --- Update Ball X ---
    a.emit_abs(0xFA, VAR_VX)
    a.db(0x47)                        # b = vx
    a.emit_abs(0xFA, VAR_BX)
    a.db(0x80)                        # add a, b
    a.emit_abs(0xEA, VAR_BX)
    # Bounce left wall (x <= 16)
    a.db(0xFE, 17)
    a.emit_rel(0x30, "chk_rx")
    a.db(0x3E, 2)
    a.emit_abs(0xEA, VAR_VX)
    a.label("chk_rx")
    # Bounce right wall (x >= 152)
    a.emit_abs(0xFA, VAR_BX)
    a.db(0xFE, 152)
    a.emit_rel(0x38, "upd_by")
    a.db(0x3E, 0xFE)                  # -2
    a.emit_abs(0xEA, VAR_VX)

    # --- Update Ball Y ---
    a.label("upd_by")
    a.emit_abs(0xFA, VAR_VY)
    a.db(0x47)
    a.emit_abs(0xFA, VAR_BY)
    a.db(0x80)
    a.emit_abs(0xEA, VAR_BY)
    # Bounce top wall (y <= 24)
    a.db(0xFE, 25)
    a.emit_rel(0x30, "chk_bot")
    a.db(0x3E, 2)
    a.emit_abs(0xEA, VAR_VY)
    a.label("chk_bot")
    # Bounce bottom wall (y >= 148)
    a.emit_abs(0xFA, VAR_BY)
    a.db(0xFE, 148)
    a.emit_rel(0x38, "chk_pad")
    a.db(0x3E, 0xFE)
    a.emit_abs(0xEA, VAR_VY)

    # --- Simple Paddle Bounce ---
    a.label("chk_pad")
    a.emit_abs(0xFA, VAR_BY)
    a.db(0x47)                        # b = ball_y
    a.emit_abs(0xFA, VAR_PY)
    a.db(0xD6, 6)                     # sub 6
    a.db(0xB8)                        # cp b (py-6 vs ball_y)
    a.emit_rel(0x30, "draw_oam")      # if ball_y <= py-6 skip
    a.db(0xC6, 8)                     # py+2
    a.db(0xB8)
    a.emit_rel(0x38, "draw_oam")      # if ball_y > py+2 skip
    a.emit_abs(0xFA, VAR_BX)
    a.db(0x47)                        # b = ball_x
    a.emit_abs(0xFA, VAR_PX)
    a.db(0xD6, 4)                     # px-4
    a.db(0xB8)
    a.emit_rel(0x30, "draw_oam")
    a.db(0xC6, 30)                    # px+26
    a.db(0xB8)
    a.emit_rel(0x38, "draw_oam")
    a.db(0x3E, 0xFE)                  # bounce up!
    a.emit_abs(0xEA, VAR_VY)

    # --- Write OAM sprites ---
    a.label("draw_oam")
    a.emit_abs(0xFA, VAR_PY)
    a.emit_abs(0xEA, 0xFE00)          # spr0 Y
    a.emit_abs(0xEA, 0xFE04)          # spr1 Y
    a.emit_abs(0xEA, 0xFE08)          # spr2 Y

    a.emit_abs(0xFA, VAR_PX)
    a.emit_abs(0xEA, 0xFE01)          # spr0 X
    a.db(0xC6, 8)
    a.emit_abs(0xEA, 0xFE05)          # spr1 X
    a.db(0xC6, 8)
    a.emit_abs(0xEA, 0xFE09)          # spr2 X

    a.emit_abs(0xFA, VAR_BY)
    a.emit_abs(0xEA, 0xFE0C)          # ball Y
    a.emit_abs(0xFA, VAR_BX)
    a.emit_abs(0xEA, 0xFE0D)          # ball X

    a.emit_abs(0xC3, "main_loop")

    code = a.resolve()
    assert 0x0150 + len(code) <= TILES_ADDR, f"Code overflows tiles: {hex(0x0150 + len(code))}"
    rom[0x0150:0x0150 + len(code)] = code

    # Global 16-bit checksum at 0x014E..0x014F (big-endian)
    gsum = sum(rom[:0x014E]) + sum(rom[0x0150:])
    struct.pack_into(">H", rom, 0x014E, gsum & 0xFFFF)

    return bytes(rom), len(code)


def main():
    rom, code_len = build_rom()
    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    with open(OUT, "w", encoding="ascii", newline="\n") as f:
        f.write("/* Auto-generated by tools/make_gb_demo_rom.py - 32 KB Sharp SM83 ROM */\n")
        f.write("#ifndef BUILTIN_GB_ROM_H\n#define BUILTIN_GB_ROM_H\n")
        f.write("#include <stdint.h>\n")
        f.write(f"static const uint8_t builtin_gb_rom[{len(rom)}] = {{\n")
        for i in range(0, len(rom), 16):
            row = ",".join(f"0x{b:02X}" for b in rom[i:i + 16])
            f.write(f"    {row},\n")
        f.write("};\n#endif\n")
    print(f"Generated {OUT}: {len(rom)} B ROM (SM83 code = {code_len} B, header_chk=0x{rom[0x014D]:02X})")


if __name__ == "__main__":
    main()
