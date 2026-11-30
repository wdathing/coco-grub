# To do

## A NitrOS-9 disk for the CoCo 3's NitrOS-9 entry

The entry boots whatever NitrOS-9 disk is in DriveWire drive 0, through One
ROM's Becker port. Its boot track and OS9Boot need NitrOS-9's Becker modules,
`boot_dw_becker` and `dwio_becker.sb`. The Ease of Use 1.0.1 "FUJINET" images
use the bit-banger `dwio`, for a FujiNet on the serial port, so they can't boot
this way. NitrOS-9's `recipes/coco3/dw` recipe builds a Becker disk with those
two modules overridden:

    make -C recipes/coco3/dw DW_BOOT_MODULE=boot_dw_becker \
         DWIO_MODULE=dwio_becker.sb RECIPE=coco3_dw_becker FUJINET=1

That needs `nitros9-languages` checked out beside `nitros9`, and writes
`recipes/coco3/dw/l2_coco3_dw_becker.dsk` (built 2026-11-27 in
`~/Workspace/nitros9`, HEAD 1af16fd).

To test it under XRoar: copy the disk into fujinet-pc's `SD/`, add a
`[Mount1]` (`hostslot=1`, `path=/<disk>`, `mode=w`) to fnconfig.ini, start the
machine, then `curl 'http://localhost:8000/mount?mountall=1'`. fujinet-pc
doesn't mount `[MountN]` by itself at start-up.

Status, 2026-11-27: boots to the Shell+ prompt from the menu, through One
ROM's Becker port, against fujinet-pc built with a fix to `op_dwinit()`
(fujinet-firmware `lib/bus/drivewire/drivewire.cpp`, uncommitted). NitrOS-9's
dwio sends OP_DWINIT with a driver-version byte, 1, which fujinet-pc left
unread and took for opcode $01, OP_NAMEOBJ_MNT, putting every byte after it out
of step (and, with that tree's local change, switching it to Dragon mode).
That fix wants offering upstream. The disk is in fujinet-pc's `SD/` as
`nitros9-becker.dsk`, to mount from CONFIG.

A FujiNet starts with CONFIG's disk in drive 0 and keeps it there until
asked for another, so the entry's dw3dos is built with FUJIBOOT, added in the
wdathing toolshed fork, uncommitted. It mounts `/NITROS9.DSK` from the
FujiNet's first host (SD) in slot 1 itself - mount host, set device path,
mount image, the commands CONFIG uses - then boots drive 0. The FujiNet saves
slot 1 to fnconfig.ini as a side effect, which Bill accepted. A missing disk
shows "PUT NITROS9.DSK ON FUJINET SD" under FAILED. Verified 2026-11-27 from a
fresh start with no mounts, and with the disk missing.

### The Ease of Use image as NITROS9.DSK

NitrOS-9 Ease of Use 1.0.1 (6809, FujiNet build, from the Color Computer
Archive) has GShell/Multi-Vue, `ls`, and its apps and games, which NitrOS-9's
own recipes don't. Its "FujiNet" build talks to the bit-banger port, so two
modules were swapped for the Becker builds from `recipes/coco3/dw`'s `.mods`,
in `~/Workspace/nitros9-eou/`:

- the kernel track's Boot module (LSN 612 + $130, 464 bytes) for
  `boot_dw_becker`, the same size, keeping EOU's REL and Krn;
- `dwio` in OS9Boot for `dwio_becker.sb` (922 -> 801 bytes).

`os9 gen` couldn't place the new OS9Boot contiguously on the 134MB image, so
the new boot file was written into the old one's sectors (DD.BT), zero padded,
with DD.BSZ set to its length. Verified 2026-11-27: boots from the menu's
NitrOS-9 entry to the EOU shell, DriveWire active, and `gshell` opens the
desktop. The result, `NITROS9-EOU-becker.dsk`, is fujinet-pc's
`SD/NITROS9.DSK`.

## More CoCo 3 entries

- A "CoCo 3 BASIC (fixed)" built from toolshed's `cocoroms/coco3.asm`, with
  chosen bug fixes from Super Extended BASIC Unravelled.
- James Diffendaffer's 2022 CoCo 3 BASIC patch (6309 native mode, hardware
  multiply), applied at build time, with his permission and a copy of it.
- A FujiNet submenu, should the top menu fill up.

## FujiDOS over One ROM's own FujiNet transport

FujiDOS (~/Workspace/fujidos-coco) is HDB-DOS 1.5's CoCo 3 build with FujiNet
commands, built for a Becker port. On a CoCo 3 wired as a CoCo 2 is, the menu's
FujiDOS entry uses One ROM's Becker port on SCS\*.

A build on toolshed's `dwoneread.asm`/`dwonewrite.asm`, as `hdbonerom` has,
would talk to the FujiNet through One ROM with only CTS\* wired, or from a One
ROM cartridge board.

On a CoCo 3 with no wires (`coco3-nowire`) it would also need loading into
RAM. It is 16K, and its upper 8K overlaps Super Extended BASIC at $E000. At
start-up it fetches that half from the cartridge, into block $2F on a 512K
machine, and below 512K runs it from the cartridge. A `"dos"` entry stages 8K
into block $30 for the patched CoCo 3 BASIC to copy to $C000, so FujiDOS would
need to find its upper half already in RAM instead, and `build.py` to stage it
there.
