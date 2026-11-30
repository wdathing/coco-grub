#!/usr/bin/env python3
# Copyright (C) 2026 William Athing
#
# MIT License

"""Build a coco-grub One ROM firmware image from menu.json.

menu.json lists the menu's entries, and its "machine" the computer whose ROM
socket One ROM sits in - see MACHINES.  "coco2", the default, is a CoCo 2's
16K socket; "coco3" a CoCo 3's 32K one, wired as a CoCo 2's is;
"coco3-nowire" a CoCo 3's with nothing wired to One ROM's X pins.  --menu
names another menu file, such as menu-coco3.json.

Each entry names the ROM for the motherboard socket and, where the machine
wires it, optionally a ROM for the cartridge select (CTS*), which One ROM
answers on X1.  Or it is a submenu instead -
{"name": ..., "submenu": [entries]} - one level deep, its own entries in
the same form.  Each menu has up to nine entries, picked by keys 1-9, and
BREAK goes back from a submenu to the top.  An entry may also give:

- "start": the address to start it at, in hex, where it isn't started through
  its socket ROM's reset vector.  A cartridge that relies on autostart needs
  this, as One ROM doesn't drive CART*.
- "needs_64k", on a CoCo 2 only: true where it needs a 64K machine.  The
  menu refuses it on a smaller one.
- "becker": true where it talks DriveWire through a Becker port at
  $FF41-$FF42, such as toolshed's hdbdw3bck HDB-DOS.  One ROM then answers
  SCS*, wired to X2, with R/W on the socket's pin 22, and the DriveWire plugin
  bridges the port to the FujiNet's UART.  "becker": "dragon" puts its
  registers at a Dragon's $FF49-$FF4A instead, for a Dragon DOS's Becker
  driver, which keeps clear of the WD2797 at $FF40-$FF43.  It needs a
  "cartridge": an entry that puts nothing in the cartridge ROM's window,
  $C000-$FEFF, leaves both CTS* and SCS* to whatever is in the slot.
- "dos", on a CoCo 3 only: an 8K disk ROM for $C000-$DFFF, such as
  toolshed's hdbdw3bc3 HDB-DOS, loaded into RAM, for a CoCo 3 with nothing
  wired to its cartridge select.  CoCo 3 BASIC only takes a DOS from there,
  so the entry's socket ROM must be a stock CoCo 3 BASIC, which this script
  patches to take it from RAM block DOSBLK instead - see coco3_dos_basic().
  The menu has the DOS staged in the socket and copies it into that block,
  then loads the patched BASIC.  Where CTS* is wired, a "cartridge" does the
  same job for any cartridge ROM, 16K ones included.

Every src/*.asm but grub.asm is a test tool of this repository's own, such
as becktest.asm, a DriveWire link test.  Each is assembled to build/<name>.rom,
which menu.json names like any other ROM.

From it this script:

1. Gives every distinct ROM a single-chip flash slot of its own.  A 27128
   slot costs 32KB of flash, where a whole entry stored as a multi-ROM slot
   would cost 512KB.
2. Writes build/menu.inc, the menus grub.asm assembles in: per menu, its
   entry count and title, then per entry the flash slots to load, the
   flags, the entry's reset vector, its start address and its name - or,
   for a submenu, its menu in place of the vector.
3. Assembles src/grub.asm into build/grub.rom.
4. Writes build/onerom.json - flash slot 0 is the boot slot, grub in the
   socket and, where X1 is wired, nothing on X1 - and composes
   build/coco-grub.bin with the onerom CLI - build/coco-grub-<board>.bin where
   --board names a board other than the menu's.

A CoCo 3 build's files carry -coco3 or -coco3-nowire in their names -
build/grub-coco3.rom and so on - so every machine's build can sit in build/
together.

Flash slot numbers count the ROM slots only, as the plugin's
ORA_FLASH_SLOT_FLAG_EXCLUDE_PLUGINS enumeration does: plugins come ahead of
the config's slots and are left out.
"""

import argparse
import json
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent
BUILD = ROOT / "build"

# Shown at the top left of the menu.
VERSION = "0.3"

# CTS* selects all of $C000-$FEFF, so X1's chip is a 27128.  An 8K cartridge
# ROM is stored twice over, as a 2764 appears in that window.  Beside a CoCo
# 3's 27256 it mirrors across A14, as a 16K cartridge appears in a 32K
# external ROM map.
CARTRIDGE_SIZE = 16384
CARTRIDGE_SIZE_8K = 8192
NAME_LEN = 26
MAX_ENTRIES = 9  # keys 1-9, in each menu

# Bit 0 of an entry's flags: One ROM answers the cartridge select.  The
# plugin's drivewire_grub_load() reads the same bit.
FLAG_CTS = 0x01
# Bit 1: the entry needs 64K.  The menu alone reads it.
FLAG_64K = 0x02
# Bit 2: One ROM answers a Becker port on SCS*.  The plugin's drivewire_grub_load()
# reads the same bit.
FLAG_BECKER = 0x04
# Bit 3: that Becker port's registers are at a Dragon's $FF49-$FF4A, not
# $FF41-$FF42.  The plugin's drivewire_grub_load() reads the same bit.
FLAG_BECKER_DRAGON = 0x08
# Bit 4: a staging load - the plugin copies chip 0 and waits for another
# knock.  The menu alone sends it, for a "dos" entry's first load.  The
# plugin's drivewire_grub_payload() reads the same bit.
FLAG_AGAIN = 0x10
# Bit 5: a CoCo 3 entry with a "dos", the staging image's flash slot in place
# of the cartridge's.  The menu alone reads it, and never sends it.
FLAG_DOS = 0x20
# Bit 7: the entry is a submenu.  The menu alone reads it, and never sends it.
FLAG_SUBMENU = 0x80

# The top menu's title.  A submenu's is its name.
TOP_TITLE = "PICK A ROM SET:"

# A config that marks a line "ignore" must say it means it.  On the 26-3134
# OE (pin 22) is tied active, so CE alone selects the socket's ROM and CTS*
# alone the X1 chip - see the README.
CARTRIDGE_CHIP = {"type": "27128", "oe": "ignore"}

# What differs between the machines' builds:
#
# - socket_size, chip: the socket ROM's size and chip type.  Every entry's
#   socket ROM is one, and the menu is one.
# - boot_chip: the menu's chip in the boot slot.
# - x1: whether the boot slot carries a blank X1 chip beside the menu, which
#   the plugin turns off at startup and an entry's cartridge ROM later takes.
#   X1 is wired to CTS* and X2 to SCS*, with R/W on the socket's pin 22.
#   Where nothing is wired to X1, an X pin left unconnected reads as
#   selected, so the boot slot is the menu's chip alone, and its entries use
#   neither select.
# - unsupported: the entry keys the machine's build refuses.
# - define: the symbol grub.asm is assembled with, if any.
# - suffix: put in the build's file names.
MACHINES = {
    "coco2": {
        "socket_size": 16384,
        "chip": "27128",
        "boot_chip": {"type": "27128", "oe": "ignore", "allow_cs_ignore": True},
        "x1": True,
        "unsupported": ("dos",),
        "define": None,
        "suffix": "",
    },
    # The CoCo 3's one ROM socket holds the whole 32K ROM, $8000-$FFFF.  The
    # board ties OE (pin 22) low and selects the ROM on CE (pin 20) alone, so
    # OE is ignored, as on the CoCo 2.  Wired as a CoCo 2's, pin 22 is lifted
    # from the board and takes R/W.
    "coco3": {
        "socket_size": 32768,
        "chip": "27256",
        "boot_chip": {"type": "27256", "oe": "ignore", "allow_cs_ignore": True},
        "x1": True,
        "unsupported": ("needs_64k",),
        "define": "COCO3",
        "suffix": "-coco3",
    },
    "coco3-nowire": {
        "socket_size": 32768,
        "chip": "27256",
        "boot_chip": {"type": "27256", "oe": "ignore", "allow_cs_ignore": True},
        "x1": False,
        "unsupported": ("cartridge", "becker", "needs_64k"),
        "define": "COCO3",
        "suffix": "-coco3-nowire",
    },
}


# The RAM block a "dos" entry's DOS waits in, between the menu copying it there
# and the patched CoCo 3 BASIC copying it to $C000.  A 128K CoCo 3 has blocks
# $30-$3F, and CoCo 3 BASIC's start-up writes nothing to block $30 before it
# reads it - its own code runs in block $34, and $38-$3F take its ROM.
DOS_BLOCK = 0x30
# The staging image's reset vector, which the menu waits for as it waits for an
# entry's own: no ROM it replaces has it there.
DOS_MARK = 0xD05E
DOS_SIZE = 8192

# CoCo 3 BASIC's start-up, in RAM at $40D9-$40F4 once it has copied itself
# there from the ROM's $C118: look for a cartridge's "DK" at $C000 with the
# cartridge port mapped, and where one is there, copy its $C000-$DFFF over the
# RAM copy of the ROM.  The LBSR after it, to the routine that patches a DOS
# in RAM for the CoCo 3, is left alone.
COCO3_PROBE_OFFSET = 0x4118
COCO3_PROBE = bytes.fromhex(
    "7fffde 86c8 b7ff90 fcc000 8144 2610 c14b 260c 8ee000 108ec000 8d76")
# Its replacement, as long: copy block DOS_BLOCK, through MMU slot 1, to
# $C000-$DFFF.  Slot 1 holds block $39 there.  RAM mode, as a cartridge's copy
# leaves it, for the patch routine reads the DOS at $C004.
COCO3_DOS_COPY = bytes([
    0x7F, 0xFF, 0xDF,           # CLR   $FFDF          all RAM
    0x86, DOS_BLOCK,            # LDA   #DOS_BLOCK
    0xB7, 0xFF, 0xA1,           # STA   $FFA1          at $2000-$3FFF
    0x8E, 0x20, 0x00,           # LDX   #$2000
    0xCE, 0xC0, 0x00,           # LDU   #$C000
    0xEC, 0x81,                 # LDD   ,X++
    0xED, 0xC1,                 # STD   ,U++
    0x8C, 0x40, 0x00,           # CMPX  #$4000
    0x26, 0xF7,                 # BNE   the LDD
    0x86, 0x39,                 # LDA   #$39
    0xB7, 0xFF, 0xA1,           # STA   $FFA1          slot 1 as it was
])
assert len(COCO3_DOS_COPY) == len(COCO3_PROBE)


def fail(message):
    sys.exit(f"build.py: {message}")


def rom(path, sizes, what):
    full = (ROOT / path).resolve()
    if not full.is_file():
        fail(f"{what} {path} not found - see fetch.py")
    data = full.read_bytes()
    if len(data) not in sizes:
        fail(f"{what} {path} is {len(data)} bytes, not {' or '.join(map(str, sizes))}")
    return full, data


def cartridge(path):
    """The cartridge ROM at path as X1's 16K chip, mirrored into build/ if 8K."""
    full, data = rom(path, (CARTRIDGE_SIZE, CARTRIDGE_SIZE_8K), "cartridge ROM")
    if len(data) == CARTRIDGE_SIZE:
        return full
    mirrored = BUILD / f"{full.stem}-x2.bin"
    mirrored.write_bytes(data * 2)
    return mirrored


def coco3_dos_basic(path, data):
    """CoCo 3 BASIC at path, patched to take its DOS from RAM block DOS_BLOCK."""
    probe = data[COCO3_PROBE_OFFSET:COCO3_PROBE_OFFSET + len(COCO3_PROBE)]
    if probe != COCO3_PROBE:
        fail(f"{path} isn't the CoCo 3 BASIC a \"dos\" entry patches")
    patched = BUILD / f"{path.stem}-dos.bin"
    patched.write_bytes(data[:COCO3_PROBE_OFFSET] + COCO3_DOS_COPY
                        + data[COCO3_PROBE_OFFSET + len(COCO3_PROBE):])
    return patched


def dos_stage(path, socket_size):
    """The staging image for the DOS at path: it at $C000, DOS_MARK as its vector."""
    full, data = rom(path, (DOS_SIZE,), "DOS ROM")
    image = bytearray(b"\xFF" * socket_size)
    image[0x4000:0x4000 + DOS_SIZE] = data
    image[-2:] = DOS_MARK.to_bytes(2, "big")
    staged = BUILD / f"{full.stem}-dos-stage.bin"
    staged.write_bytes(image)
    return staged


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--onerom", required=True, help="the onerom CLI to compose with")
    parser.add_argument("--base-firmware", required=True, help="One ROM base firmware")
    parser.add_argument("--plugin", required=True, help="the DriveWire plugin binary")
    parser.add_argument("--debug-halt", action="store_true",
                        help="stop the menu straight after its knock, leaving One ROM's "
                             "capture ring holding it")
    parser.add_argument("--menu", default="menu.json",
                        help="the menu file, relative to this directory (default menu.json)")
    parser.add_argument("--board",
                        help="the One ROM board to build for, in place of the menu's "
                             "\"board\"; the image's name then carries it")
    args = parser.parse_args()

    menu = json.loads((ROOT / args.menu).read_text())
    machine_name = menu.get("machine", "coco2")
    if machine_name not in MACHINES:
        fail(f"machine {machine_name!r} isn't one of {', '.join(MACHINES)}")
    machine = MACHINES[machine_name]
    socket_size = machine["socket_size"]
    suffix = machine["suffix"]
    # The composed image is per board, so one built for a board other than
    # the menu's own is named for it, beside the default build's.
    board = args.board or menu["board"]
    board_suffix = f"-{board}" if board != menu["board"] else ""

    BUILD.mkdir(exist_ok=True)

    for tool in sorted((ROOT / "src").glob("*.asm")):
        if tool.name != "grub.asm":
            subprocess.run(["lwasm", "--raw", "-o", str(BUILD / f"{tool.stem}.rom"),
                            "-l" + str(BUILD / f"{tool.stem}.lst"), str(tool)], check=True)

    # Flash slot 0 is the boot slot, so the ROMs take slots 1 onwards, in the
    # order the menus first name them.
    # Each ROM's own slot is never served, only copied from, so it takes the
    # chip type plain.
    slots = []  # (path, chip type)
    slot_of = {}

    def slot_for(path, chip):
        if path not in slot_of:
            slot_of[path] = len(slots) + 1
            slots.append((path, chip))
        return slot_of[path]

    # menus[0] is the top menu.  Each is (title, records), a record either
    # ("rom", socket slot, cartridge slot, flags, vector, start, name) or
    # ("sub", menu index, name).
    menus = []

    def add_menu(title, entries, depth):
        if not 1 <= len(entries) <= MAX_ENTRIES:
            fail(f"menu {title!r} has {len(entries)} entries, wants 1-{MAX_ENTRIES}")
        index = len(menus)
        menus.append(None)
        records = []
        for entry in entries:
            name = entry["name"].upper()
            if len(name) > NAME_LEN:
                fail(f"entry name {entry['name']!r} is longer than {NAME_LEN}")
            if "submenu" in entry:
                if depth > 0:
                    fail(f"submenu {entry['name']!r} is inside another - one level only")
                if set(entry) != {"name", "submenu"}:
                    fail(f"submenu {entry['name']!r} has keys besides name and submenu")
                records.append(("sub", add_menu(f"{name}:", entry["submenu"], depth + 1), name))
                continue
            socket_path, socket_data = rom(entry["socket"], (socket_size,), "socket ROM")
            socket_slot = slot_for(socket_path, machine["chip"])
            for key in machine["unsupported"]:
                if key in entry:
                    fail(f"entry {entry['name']!r} has {key!r}, which a "
                         f"{machine_name} build doesn't support")
            if "becker" in entry and "cartridge" not in entry:
                fail(f"entry {entry['name']!r} has \"becker\" but no \"cartridge\"")
            # Both take the record's cartridge slot.
            if "dos" in entry and "cartridge" in entry:
                fail(f"entry {entry['name']!r} has both \"dos\" and \"cartridge\"")
            cart_slot, flags = 0xFF, 0
            if "dos" in entry:
                socket_slot = slot_for(coco3_dos_basic(socket_path, socket_data), machine["chip"])
                cart_slot = slot_for(dos_stage(entry["dos"], socket_size), machine["chip"])
                flags |= FLAG_DOS
            if "cartridge" in entry:
                cart_slot = slot_for(cartridge(entry["cartridge"]), "27128")
                flags |= FLAG_CTS
            if entry.get("needs_64k", False):
                flags |= FLAG_64K
            becker = entry.get("becker", False)
            if becker not in (False, True, "dragon"):
                fail(f"entry {entry['name']!r} has becker {becker!r}, wants true or \"dragon\"")
            if becker:
                flags |= FLAG_BECKER
            if becker == "dragon":
                flags |= FLAG_BECKER_DRAGON
            vector = int.from_bytes(socket_data[socket_size - 2:], "big")
            start = int(entry["start"], 16) if "start" in entry else vector
            records.append(("rom", socket_slot, cart_slot, flags, vector, start, name))
        menus[index] = (title, records)
        return index

    add_menu(TOP_TITLE, menu["entries"], 0)

    def padded(name):
        return list(name.encode("ascii")) + [0] * (NAME_LEN - len(name))

    inc = [
        "* Generated by build.py from menu.json - do not edit.",
        f"NAMELEN equ     {NAME_LEN}",
        f"DOSBLK  equ     ${DOS_BLOCK:02X}",
        f"DOSMRK  equ     ${DOS_MARK:04X}",
        f"VERSION fcc     \"{VERSION}\"",
        "        fcb     0",
    ]
    for index, (title, records) in enumerate(menus):
        inc.append(f"MENU{index}   fcb     {len(records)}")
        inc.append(f"        fdb     MTITLE{index}")
        for record in records:
            if record[0] == "sub":
                _, sub, name = record
                inc.append(f"        fcb     0,$FF,${FLAG_SUBMENU:02X}")
                inc.append(f"        fdb     MENU{sub},$0000")
            else:
                _, socket_slot, cart_slot, flags, vector, start, name = record
                inc.append(f"        fcb     {socket_slot},${cart_slot:02X},${flags:02X}")
                inc.append(f"        fdb     ${vector:04X},${start:04X}")
            inc.append("        fcb     " + ",".join(f"${b:02X}" for b in padded(name)))
    for index, (title, _) in enumerate(menus):
        inc.append(f"MTITLE{index} fcc     \"{title}\"")
        inc.append("        fcb     0")
    # The menus go in through lwasm's include path, so each build gets its own
    # directory for them.  The CoCo 2's stays build/ itself.
    inc_dir = BUILD / machine_name if suffix else BUILD
    inc_dir.mkdir(exist_ok=True)
    (inc_dir / "menu.inc").write_text("\n".join(inc) + "\n")

    grub = BUILD / f"grub{suffix}.rom"
    defines = [f"-D{machine['define']}"] if machine["define"] else []
    subprocess.run(
        ["lwasm", "--raw", f"-I{inc_dir}"] + defines
        + (["-DDEBUGHALT"] if args.debug_halt else [])
        + ["-o", str(grub), "-l" + str(BUILD / f"grub{suffix}.lst"),
           str(ROOT / "src" / "grub.asm")],
        check=True,
    )
    if grub.stat().st_size != socket_size:
        fail(f"{grub.name} is {grub.stat().st_size} bytes, not {socket_size}")

    if machine["x1"]:
        blank = BUILD / "blank-27128.bin"
        blank.write_bytes(b"\xFF" * CARTRIDGE_SIZE)
        boot = {
            "type": "multi",
            "description": "Boot slot: the menu in the socket, nothing on X1",
            "chips": [
                dict(machine["boot_chip"], file=str(grub)),
                dict(CARTRIDGE_CHIP, file=str(blank)),
            ],
        }
    else:
        boot = {
            "type": "single",
            "description": "Boot slot: the menu in the socket",
            "chips": [dict(machine["boot_chip"], file=str(grub))],
        }

    config = {
        "version": 1,
        "name": "coco-grub",
        "description": f"coco-grub boot menu, generated by build.py from {args.menu}",
        # The DriveWire plugin's UART1 is on SEL_A and SEL_B, and the FujiNet's
        # TX holds SEL_B high, which boot would read as a jumper fitted and
        # serve another slot.  Reserved, boot leaves them alone.
        "reserved_pins": ["sel_a", "sel_b"],
        "chip_sets": [boot]
        + [
            {
                "type": "single",
                "description": f"Flash slot {i + 1}: {path.name}",
                "chips": [{"type": chip, "file": str(path)}],
            }
            for i, (path, chip) in enumerate(slots)
        ],
    }
    onerom_json = BUILD / f"onerom{suffix}.json"
    onerom_json.write_text(json.dumps(config, indent=4) + "\n")

    subprocess.run(
        [args.onerom, "firmware", "build", "--board", board,
         "--config", str(onerom_json), "--base-firmware", args.base_firmware,
         "--plugin", "usb", "--plugin", f"file={args.plugin}",
         "--out", str(BUILD / f"coco-grub{suffix}{board_suffix}.bin")],
        check=True,
    )

    for title, records in menus:
        print(f"  {title}")
        for i, record in enumerate(records, 1):
            if record[0] == "sub":
                print(f"    {i}  {record[2]:<{NAME_LEN}}  >  {menus[record[1]][0]}")
                continue
            _, socket_slot, cart_slot, flags, vector, start, name = record
            cart = "-" if cart_slot == 0xFF or flags & FLAG_DOS else str(cart_slot)
            needs = (("  dos " + str(cart_slot) if flags & FLAG_DOS else "") +("  64K" if flags & FLAG_64K else "") +
                     ("  becker" if flags & FLAG_BECKER else "") +
                     ("@FF49" if flags & FLAG_BECKER_DRAGON else ""))
            print(f"    {i}  {name:<{NAME_LEN}}  socket {socket_slot}  cts {cart}"
                  f"  reset ${vector:04X}  start ${start:04X}{needs}")

if __name__ == "__main__":
    main()
