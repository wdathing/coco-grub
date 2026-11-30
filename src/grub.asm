* Copyright (C) 2026 William Athing
*
* MIT License
*
* coco-grub: the boot menu One ROM serves from the CoCo's motherboard ROM
* socket ($8000-$BFFF) at power-on.
*
* It sets the machine up as Color BASIC's reset would, shows the menus
* build.py generated into menu.inc, and waits for a key 1-9.  An entry can
* be a submenu, one level deep, which BREAK leaves for the top menu again.
* Choosing any other entry hands over to a stub in RAM, which knocks
* "!GRUBGO!" and the entry's four payload bytes to One ROM's plugin
* (plugins/user/drivewire, drivewire_grub_payload()), then polls the reset
* vector until the plugin has copied the entry's ROMs over this one, and
* cold-starts it.
*
* Signalling: byte b is sent as a read of SIGPAGE+b, a page of this ROM
* nothing else reads.  One ROM captures every cycle the socket is selected,
* the 6809's dead cycles at $FFFF included, and the plugin
* (drivewire_grub_byte()) picks the reads of this page out of them.  The stub
* runs from RAM, so that once it starts, its signals are the only reads of
* this page.
*
* With the plugin running, nothing answers the cartridge select while the
* menu does - the plugin disables X1 at startup - so whatever is read at
* $C000 is a cartridge in the slot.  Entries that would put a ROM on the
* cartridge select are then shown and refused, as are entries needing 64K on
* a smaller machine.  A status line under the title gives the RAM size and
* the CPU found.
*
* Assembled with COCO3 defined, it is the CoCo 3's instead: a 32K image for
* the CoCo 3's single ROM socket ($8000-$FFFF), started through the vector
* at its top as CoCo 3 BASIC is.  The GIME is set up as CoCo 3 BASIC sets it
* for its text screen, and the RAM size comes from the MMU.  Its X1 and X2
* are wired as a CoCo 2's are, or, in build.py's coco3-nowire build, not at
* all, and then no entry uses them.  All of the code sits in the image's
* lower half: the plugin's signal filter matches A8-A13 alone, so a read of
* $FC00-$FCFF would look like a signal, and nothing here reads there.  That
* also keeps it in when the cartridge check maps the cartridge at $C000.

SCREEN  equ     $0400
PIA0    equ     $FF00
PIA1    equ     $FF20
SAMREG  equ     $FFC0
SAMTY0  equ     $FFDE           SAM map type 0: ROM at $8000-$FEFF
SAMTY1  equ     $FFDF           SAM map type 1: all RAM
RSTFLG  equ     $71             Color BASIC's warm start flag - $55 means warm
CARTROM equ     $C000
        IFDEF   COCO3
INIT0   equ     $FF90           GIME: mode, MMU enable, ROM map
INIT1   equ     $FF91           GIME: MMU task select, timer rate
VIDREG  equ     $FF98           GIME: video mode registers, $FF98-$FF9F
MMUREG  equ     $FFA0           GIME: MMU, task 0 $FFA0-$FFA7, task 1 $FFA8-$FFAF
PALREG  equ     $FFB0           GIME: palettes, $FFB0-$FFBF
IRQENR  equ     $FF92           GIME: IRQ enables; a read returns and clears flags
TMRMSB  equ     $FF94           GIME: timer bits 8-11; a write restarts it
TMRLSB  equ     $FF95           GIME: timer bits 0-7
SLOW    equ     $FFD8           any write: 0.89 MHz
FAST    equ     $FFD9           any write: 1.79 MHz, or a turbo board's turbo
* CoCo compatible video, MMU on, constant RAM at $FExx, the standard SCS,
* and the whole 32K ROM in: COCO+MMUEN+MC3+MC2+MC1, as CoCo 3 BASIC sets it.
INITMNU equ     $CE
* The same, but 16K of ROM and the cartridge at $C000-$FEFF, for the
* cartridge check.
INITCRT equ     $CC
MMUWIN  equ     MMUREG+2        task 0's $4000-$5FFF, the RAM probe's window
PRBADR  equ     $5FF0           the RAM probe's test byte, in that window
* The chosen entry's reset vector, at the top of the 32K ROM.
VECADR  equ     $FFFE
        ELSE
VECADR  equ     $BFFE           the chosen entry's reset vector
        ENDC

* RAM, all below 16K so a 16K machine has it too.
STUB    equ     $3000           the loader stub runs here
KBUF    equ     $3100           knock and payload, 12 bytes
VEC     equ     $310C           the chosen entry's reset vector
CARTIN  equ     $310E           non-zero when a cartridge is fitted
EXEC    equ     $3110           the chosen entry's start address
        IFDEF   COCO3
RAMSZ   equ     $3112           RAM size: 0-4, 128K, 256K, 512K, 1M or 2M
        ELSE
RAMK    equ     $3112           RAM size in K: 16, 32 or 64
        ENDC
CPU63   equ     $3113           non-zero on a 6309
MENUP   equ     $3114           the menu shown
MENUN   equ     $3116           its entry count
        IFDEF   COCO3
GIMEV   equ     $3118           the GIME: 0-3, 1986, 1987, GIME-X or GIME-Z
DOSON   equ     $3119           non-zero when the chosen entry has a DOS
        ENDC
PFLG    equ     $311A           MKKNOCK's payload flags
        IFDEF   COCO3
KBUFD   equ     $3120           the DOS's staging knock and payload, 12 bytes
WINADR  equ     $4000           where MMUWIN shows its block
        ENDC
PROBE   equ     $3200           RAMPROB's test byte, and its aliases above
STACK   equ     $3F00

* menu.inc's menu: its entry count, its title, then a record per entry
MRECS   equ     3
* menu.inc's record: slots, flags, reset vector, start address, name.  A
* submenu's has its menu in place of the reset vector.
RECLEN  equ     7+NAMELEN
RNAME   equ     7
FLGCTS  equ     $01             puts a ROM on the cartridge select
FLG64K  equ     $02             needs 64K
FLGAGN  equ     $10             a staging load: the plugin waits for another knock
FLGDOS  equ     $20             a CoCo 3 entry with a DOS, its flash slot in place
*                               of the cartridge's: the menu alone reads it
FLGSUB  equ     $80             a submenu: the menu alone reads it

        org     $8000

START   orcc    #$50            no interrupts, ever - see the stub
        lds     #STACK

        IFDEF   COCO3
* The PIAs as CoCo 3 BASIC's reset sets them (RESVEC, LA02A): PIA0 at its own
* address, as the CoCo 3 doesn't repeat it at $FF1C-$FF1F, where Color BASIC
* 1.3's code reaches it on a CoCo 2.  Then the SAM cleared with the display
* at $400.  The GIME ignores the SAM's memory size, so it isn't set.
        ldx     #PIA1
        ldd     #$FF34
        clr     1,x
        clr     3,x
        deca
        sta     ,x
        lda     #$F8
        sta     2,x
        stb     1,x
        stb     3,x
        clr     2,x
        lda     #$02
        sta     ,x
        lda     #$FF
        ldx     #PIA0
        clr     1,x
        clr     3,x
        clr     ,x
        sta     2,x
        stb     1,x
        stb     3,x
        ldu     #SAMREG
        ldb     #16
SAMCLR  sta     ,u++
        decb
        bne     SAMCLR
        sta     SAMREG+9
        tfr     b,dp
        ELSE
* Hardware set up exactly as Color BASIC 1.3's reset does it (bas.asm,
* RESVEC): PIAs, the SAM cleared with the display at $400, and the SAM's
* memory size from the RAM size input on PIA1 PB2.
        ldx     #PIA1
        clr     -3,x
        clr     -1,x
        clr     -4,x
        ldd     #$FF34
        sta     -2,x
        stb     -3,x
        stb     -1,x
        clr     1,x
        clr     3,x
        deca
        sta     ,x
        lda     #$F8
        sta     2,x
        stb     1,x
        stb     3,x
        clr     2,x
        ldb     #$02
        stb     ,x
        ldu     #SAMREG
        ldb     #16
SAMCLR  sta     ,u++
        decb
        bne     SAMCLR
        sta     SAMREG+9
        tfr     b,dp
        ldb     #$04
        clr     -2,x
        bitb    2,x
        beq     RAM64
        sta     -5,u
        sta     -11,u
        bra     RAMSET
RAM64   sta     -3,u
RAMSET
        ENDC

        IFDEF   COCO3
        lbsr    GIMEINI
        lbsr    RAMPRB3
        lbsr    GIMECHK
        ELSE
* RAMPROB switches the ROM out, so it runs from RAM.  The stub later
* replaces it there.
        ldx     #RAMSRC
        ldu     #STUB
CPRAM   lda     ,x+
        sta     ,u+
        cmpx    #RAMEND
        bne     CPRAM
        jsr     STUB
        sta     RAMK
        ENDC
        lbsr    CPUCHK

        lbsr    CLS
        ldx     #TITLE
        ldy     #SCREEN
        lbsr    PRINT
        ldx     #VERSION
        lbsr    PRINT
        lbsr    STATUS

* Give the plugin time to start and disable X1 before looking for a
* cartridge: a few hundred milliseconds.
        ldx     #$8000
WAITPL  leax    -1,x
        bne     WAITPL
        lbsr    CARTCHK

        ldx     #MENU0

* X = a menu.  Shows it and waits for a key: a number that picks one of its
* entries, or BREAK in a submenu.
SHOWMNU stx     MENUP
        lda     ,x
        sta     MENUN
        lbsr    KEYUP           the key that chose this menu isn't a choice in it
        lbsr    CLRMENU
        ldx     MENUP
        ldx     1,x             the title
        ldy     #SCREEN+2*32
        lbsr    PRINT

* The entries, one a row from row 4.
        ldx     MENUP
        leax    MRECS,x
        ldy     #SCREEN+4*32+1
        ldb     #'1
DRAWLP  pshs    b,x,y
        lbsr    REFUSE
        beq     DRAWNUM
        lda     #'-             refused on this machine
        bra     DRAWKEY
DRAWNUM tfr     b,a
DRAWKEY lbsr    PUTC
        leax    RNAME,x
        leay    2,y
        lbsr    PRINTN
        ldx     1,s
        lda     2,x
        bpl     DRAWNXT
        ldy     3,s             a submenu: marked at the end of its row
        leay    29,y
        lda     #'>
        lbsr    PUTC
DRAWNXT puls    b,x,y
        leax    RECLEN,x
        leay    32,y
        incb
        tfr     b,a
        suba    #'1
        cmpa    MENUN
        bne     DRAWLP

        tst     CARTIN
        beq     PROMPT
        ldx     #CARTMSG
        ldy     #SCREEN+13*32
        lbsr    PRINT
PROMPT  ldx     #PRESS
        ldy     MENUP
        cmpy    #MENU0
        beq     PROMPT1
        ldx     #PRESSUB
PROMPT1 ldy     #SCREEN+15*32
        lbsr    PRINT

* Wait for a key that picks an entry.
KEYWAIT ldb     #1
        ldx     MENUP
        leax    MRECS,x
KEYLP   lbsr    KEYDOWN
        beq     KEYNEXT
        lbsr    REFUSE
        beq     PICKED
KEYNEXT leax    RECLEN,x
        incb
        cmpb    MENUN
        bls     KEYLP
        ldx     MENUP
        cmpx    #MENU0
        beq     KEYWAIT
        lbsr    BRKDOWN
        beq     KEYWAIT
        ldx     #MENU0          BREAK: back to the top
        lbra    SHOWMNU
PICKED  lda     2,x
        bpl     CHOSEN
        ldx     3,x             a submenu: show it
        lbra    SHOWMNU

* X = the chosen record.  Build the knock and payload, then the stub.
*
* A CoCo 3 entry with a DOS takes two loads.  The first, a staging load, has
* the plugin put the DOS in the socket, which the stub copies into RAM block
* DOSBLK; the second is the entry's own ROM, a CoCo 3 BASIC build.py patched
* to take its DOS from that block where it would read a cartridge's.
CHOSEN  ldd     3,x
        std     VEC
        ldd     5,x
        std     EXEC
        lda     2,x             flags
        IFDEF   COCO3
        clr     DOSON
        bita    #FLGDOS
        beq     CHPAY
        inc     DOSON
        ldb     #FLGAGN
        stb     PFLG
        lda     1,x             the DOS's flash slot
        ldb     #$FF
        ldu     #KBUFD
        bsr     MKKNOCK
        lda     2,x
        anda    #$FF-FLGDOS
        sta     PFLG
        lda     ,x              socket ROM's flash slot
        ldb     #$FF            and no cartridge
        bra     CHFIN
CHPAY
        ENDC
        sta     PFLG
        ldd     ,x              socket ROM's flash slot, cartridge's or $FF
CHFIN   ldu     #KBUF
        bsr     MKKNOCK

        ldx     #STUBSRC
        ldu     #STUB
CPSTUB  lda     ,x+
        sta     ,u+
        cmpx    #STUBEND
        bne     CPSTUB
        jmp     STUB

* U = a 12-byte buffer, A = chip 0's flash slot, B = chip 1's or $FF, PFLG the
* flags.  Fills the buffer with the knock and its payload.  Keeps X.
MKKNOCK pshs    d
        ldy     #KNOCK
MKKLP   lda     ,y+
        sta     ,u+
        cmpy    #KNOCK+8
        bne     MKKLP
        puls    d
        std     ,u++
        pshs    b
        adda    ,s+
        ldb     PFLG
        stb     ,u+
        adda    PFLG
        eora    #$5A            check byte, as drivewire_grub_payload() wants
        sta     ,u
        rts

* The stub, copied to STUB and run from there: this ROM is being replaced
* under it.  Position independent.
STUBSRC
        IFDEF   COCO3
        tst     DOSON
        beq     SENTRY
        ldx     #KBUFD
        ldu     #DOSMRK
        bsr     SLOAD
* The DOS is at $C000-$DFFF in the staging image: into block DOSBLK with it,
* through the window.
        lda     #DOSBLK
        sta     MMUWIN
        ldx     #CARTROM
        ldu     #WINADR
SCOPY   ldd     ,x++
        std     ,u++
        cmpx    #CARTROM+$2000
        bne     SCOPY
        lda     #$3A            the window's own block back
        sta     MMUWIN
SENTRY
        ENDC
        ldx     #KBUF
        ldu     VEC
        bsr     SLOAD
        clr     RSTFLG          a cold start, as at power-on
        IFDEF   COCO3
* The GIME as reset leaves it: MMU off, which shows the same blocks $38-$3F
* the menu mapped, so this stub carries on; and the ROM's lower half in,
* where a CoCo 3 ROM's reset code is - CoCo 3 BASIC's at $8C1B sets the
* GIME up itself from there.
        clr     INIT1
        clr     INIT0
        ENDC
        jmp     [EXEC]

* X = a knock and payload, U = the reset vector the load ends with.  Signals
* them, and returns once the vector is in place, or gives up.
SLOAD   leay    12,x
        pshs    y
        lda     #SIGPAGE/256
SKNOCK  ldb     ,x+
        tfr     d,y
        tst     ,y              the signal: a read of SIGPAGE+b
        cmpx    ,s
        bne     SKNOCK
        leas    2,s
        IFDEF   DEBUGHALT
* Debug build: stop here, so One ROM's capture ring still holds the knock.
* SYNC, not a branch to itself: a branch's dead cycle at $FFFF selects this
* socket every time round, and fills the ring within microseconds.  SYNC
* holds $FFFF steady, so the chip select never goes active again.
SDEBUG  sync
        bra     SDEBUG
        ENDC

* The plugin copies the cartridge select's ROM first, then the socket ROM in
* ascending order, so the socket ROM's reset vector lands last.  Seeing it
* twice running means the whole entry is in place.
* About two seconds before giving up; the copy takes a fraction of that.
        ldy     #0
SPOLL   cmpu    VECADR
        bne     SNOT
        cmpu    VECADR
        beq     SLDONE
SNOT    leay    -1,y
        bne     SPOLL
        leax    SFAIL,pcr
        ldy     #SCREEN+15*32
SFAILLP lda     ,x+
        beq     SHALT
        sta     ,y+
        bra     SFAILLP
SHALT   bra     SHALT
SLDONE  rts
* Screen codes already: the stub can't call this ROM's PRINT.
SFAIL   fcb     $4C,$4F,$41,$44,$60,$46,$41,$49,$4C,$45,$44,$60,$6D,$60
        fcb     $50,$4F,$57,$45,$52,$60,$43,$59,$43,$4C,$45,$00
STUBEND

        IFDEF   COCO3
* Sets the GIME up as CoCo 3 BASIC's reset does for its text screen (SC000
* in the CoCo 3 ROM): its palettes, the video registers, and CoCo compatible
* mode with the MMU on.  Both MMU tasks map the blocks the GIME shows with its
* MMU off, $38-$3F, so turning it on moves nothing.
GIMEINI ldx     #PALREG
        ldy     #PALIMG
        ldb     #16
        bsr     COPYB
        ldx     #MMUREG
        clrb
MMULP   tfr     b,a
        anda    #$07
        ora     #$38
        sta     b,x
        incb
        cmpb    #16
        bne     MMULP
        ldx     #VIDREG
        ldy     #VIDIMG
        ldb     #8
        bsr     COPYB
        clr     INIT1           task 0, the slow timer
        lda     #INITMNU
        sta     INIT0
        rts

* Copies B bytes from Y to X.
COPYB   lda     ,y+
        sta     ,x+
        decb
        bne     COPYB
        rts

* CoCo 3 BASIC's images of the palettes, for a composite monitor (PALIMAGE),
* and of the video registers (VIDIMAGE): the display at $70000, block $38,
* which the MMU shows at $0000.
PALIMG  fcb     18,36,11,7,63,31,9,38,0,18,0,63,0,18,0,38
VIDIMG  fcb     $00,$00,$00,$00,$0F,$E0,$00,$00

* Sets RAMSZ to the RAM size: 0-4 for 128K, 256K, 512K, 1M or 2M.  An MMU
* block is 8K, and a machine with fewer blocks wraps the block number round:
* a 128K CoCo 3 has blocks $30-$3F, and finds block $00 or $10 at $30 too.  A
* stock GIME keeps six bits of it, so block 64 is block 0 again on any 512K
* machine, and a 2M upgrade keeps bits 6-7 as well, giving blocks 0-255.  So
* each of blocks 16, 32, 64 and 128 in turn is the first a smaller machine
* doesn't have: tried at the window, it must hold a byte and leave block 0's
* alone, or the machine stops short of it.  None of these blocks is one the
* menu runs in, whatever the size: the smallest machine finds them at $20 or
* $30, never at $38-$3F.
RAMPRB3 clr     RAMSZ
        ldu     #PRBBLK
RP3LP   ldb     ,u+
        beq     RP3Q
        clr     MMUWIN          block 0
        lda     #$5A
        sta     PRBADR
        stb     MMUWIN          block k
        lda     #$A5
        sta     PRBADR
        cmpa    PRBADR
        bne     RP3Q            no RAM at block k
        clr     MMUWIN
        lda     PRBADR
        cmpa    #$5A
        bne     RP3Q            block k was block 0 again
        inc     RAMSZ
        bra     RP3LP
RP3Q    lda     #$3A            the window's own block back
        sta     MMUWIN
        rts

PRBBLK  fcb     16,32,64,128,0

* Sets GIMEV to the GIME: 0 a 1986 GIME, 1 a 1987 one, 2 a GIME-X, 3 a GIME-Z.
* All of it is timed against the GIME's timer on its slow clock, a tick per
* scan line whatever the CPU's speed.
*
* A timer set to N runs N+2 ticks on a 1986 GIME and N+1 on a 1987 one, so at
* 0.89 MHz a period of N=1 is about 171 cycles on the first and 114 on the
* second.
*
* GIME-X and GIME-Z boards each turn on a 2.86 MHz turbo when one value is
* written to FAST, $A5 on a GIME-X and $5A on a GIME-Z, and run any other
* write as a stock GIME runs every one, at 1.79 MHz.  So a timer period is
* counted at 1.79 MHz, then after each of the two values; whichever counts
* over a quarter more found its board.  The CPU runs at 2.86 MHz for at most
* one test, about 13 ms, and goes back to 0.89 MHz, where an entry expects to
* start.
GCYEAR  equ     10              TMRPER passes at N=1: fewer on a 1987 GIME
TTURBO  equ     100             the turbo tests' timer setting, about 6.5 ms
GIMECHK clr     GIMEV
        lda     #INITMNU+$20    IEN: the timer's flag shows in IRQENR
        sta     INIT0
        lda     #$20            the timer's interrupt, masked at the CPU
        sta     IRQENR
        sta     SLOW
        ldd     #1
        bsr     TMRPER
        cmpx    #GCYEAR
        bhs     GC86
        inc     GIMEV           a 1987 GIME
GC86    clra
        sta     FAST            1.79 MHz on any GIME
        ldd     #TTURBO
        bsr     TMRPER
        tfr     x,d
        lsra
        rorb
        lsra
        rorb
        pshs    x
        addd    ,s++
        tfr     d,u             U = the 1.79 MHz count and a quarter
        lda     #$A5
        sta     FAST
        ldd     #TTURBO
        bsr     TMRPER
        lda     #2
        pshs    u
        cmpx    ,s++
        bhi     GCSET           a GIME-X
        lda     #$5A
        sta     FAST
        ldd     #TTURBO
        bsr     TMRPER
        lda     #3
        pshs    u
        cmpx    ,s++
        bls     GCDONE          a stock GIME
GCSET   sta     GIMEV
GCDONE  sta     SLOW
        clr     TMRLSB
        clr     TMRMSB          zero stops the timer
        clr     IRQENR
        lda     #INITMNU
        sta     INIT0
        lda     IRQENR          and drops its last flag
        rts

* D = a timer setting.  Returns X = the passes TMRPER's loop makes in one of
* its periods, 15 cycles each.  Restarting the timer lands at any point in a
* scan line, so the first period is timed from its end, to the second's.
TMRPER  stb     TMRLSB
        sta     TMRMSB          restarts the countdown
        lda     IRQENR          drops a flag already up
TPWAIT  lda     IRQENR
        bita    #$20
        beq     TPWAIT
        ldx     #0
TPLOOP  leax    1,x
        lda     IRQENR
        bita    #$20
        beq     TPLOOP
        rts
        ELSE

* Returns A = the RAM size in K: 16, 32 or 64.  Copied to STUB and run from
* there, as it switches the ROM out.  The SAM is already set for the RAM
* chips, as Color BASIC sets it, so on 16K chips PROBE+$4000 is PROBE
* again, and the upper 32K exists only where all-RAM mode finds RAM there
* that isn't the lower 32K again.
RAMSRC  ldx     #PROBE
        clr     ,x
        lda     #$5A
        sta     $4000,x
        tst     ,x
        bne     RAM16
        cmpa    $4000,x
        bne     RAM16
        sta     SAMTY1
        coma
        sta     $8000,x
        cmpa    $8000,x
        bne     RAM32
        tst     ,x
        bne     RAM32
        lda     $4000,x
        cmpa    #$5A
        bne     RAM32
        lda     #64
        bra     RAMQ
RAM32   lda     #32
        bra     RAMQ
RAM16   lda     #16
RAMQ    sta     SAMTY0
        rts
RAMEND
        ENDC

* Sets CPU63 on a 6309.  CLRD clears D on a 6309; a 6809 ignores the $10
* page prefix on an opcode page 2 doesn't have, and runs CLRA, leaving B.
CPUCHK  clr     CPU63
        ldd     #$FFFF
        fcb     $10,$4F         CLRD
        tstb
        bne     CPUQ
        inc     CPU63
CPUQ    rts

* Prints the status line, row 1: the RAM size and the CPU.
STATUS  ldy     #SCREEN+32
        ldx     #RAMMSG
        lbsr    PRINT
        IFDEF   COCO3
        ldx     #RAMSZS
        ldb     RAMSZ
        aslb
        ldx     b,x
        ELSE
        ldx     #K16
        lda     RAMK
        cmpa    #16
        beq     STRAM
        ldx     #K32
        cmpa    #32
        beq     STRAM
        ldx     #K64
STRAM
        ENDC
        lbsr    PRINT
        ldx     #CPUMSG
        lbsr    PRINT
        ldx     #C6809
        tst     CPU63
        beq     STCPU
        ldx     #C6309
        IFDEF   COCO3
STCPU   lbsr    PRINT
        ldx     #GIMEMSG
        lbsr    PRINT
        ldx     #GIMESS
        ldb     GIMEV
        aslb
        ldx     b,x
        lbra    PRINT
        ELSE
STCPU   lbra    PRINT
        ENDC

* X = a record.  Returns NE if the entry can't run on this machine: it
* needs the cartridge select and a cartridge is fitted, or it needs 64K.
* Keeps B, X and Y.
REFUSE  lda     2,x
        bita    #FLGCTS
        beq     REF64
        tst     CARTIN
        bne     REFQ
REF64
        IFNDEF  COCO3           build.py gives no CoCo 3 entry the 64K flag
        bita    #FLG64K
        beq     REFOK
        lda     RAMK
        cmpa    #64
        bne     REFQ
        ENDC
REFOK   clra
REFQ    rts

* Sets CARTIN if a cartridge answers the cartridge select.  An empty bus
* gives back the last byte driven onto it.  Each read below follows a dead
* cycle at $FFFF, which reads this ROM's top byte - $BFFF on a CoCo 2, as the
* SAM maps the vectors - so an empty slot reads that byte at both $C000 and
* $C001 - or $FF at both, where the bus is pulled high or One ROM serves the
* blank X1 chip because the plugin isn't running.  A cartridge with one of
* those at both is unlikely.  An autostart ROM pack also toggles CART*, PIA1
* CB1, which sets PIA1 CRB's flag.
*
* On a CoCo 3 the whole 32K ROM is in while the menu runs, so the GIME maps
* the cartridge at $C000 for the two reads, then the ROM back.  The vectors
* stay the ROM's either way.
CARTCHK clr     CARTIN
        lda     PIA1+2          clears the CART* flag
        IFDEF   COCO3
        ldb     #INITCRT
        stb     INIT0
        ENDC
        lda     CARTROM
        ldb     CARTROM+1
        IFDEF   COCO3
        pshs    a
        lda     #INITMNU
        sta     INIT0
        puls    a
        ENDC
        pshs    b
        cmpa    ,s+
        bne     CARTYES
        cmpa    #$FF
        beq     CARTQ
        cmpa    $FFFF
        beq     CARTQ
CARTYES inc     CARTIN
CARTQ   ldx     #$1000
CARTW   leax    -1,x
        bne     CARTW
        lda     PIA1+3
        bpl     CARTD
        inc     CARTIN
CARTD   rts

* B = a digit 1-9.  Returns NE if its key is down.  Keys 1-7 are row 4 of
* the matrix, columns 1-7; 8 and 9 are row 5, columns 0 and 1.
KEYDOWN pshs    b,x
        cmpb    #8
        blo     KEYROW4
        subb    #8
        lda     #$20
        bra     KEYCOL
KEYROW4 lda     #$10
KEYCOL  ldx     #COLTBL
        ldb     b,x
        stb     PIA0+2
        ldb     PIA0
        comb
        pshs    a
        andb    ,s+
        puls    b,x,pc

COLTBL  fcb     $FE,$FD,$FB,$F7,$EF,$DF,$BF,$7F

* Returns NE if BREAK is down: row 6 of the matrix, column 2.
BRKDOWN lda     #$FB
        sta     PIA0+2
        lda     PIA0
        coma
        anda    #$40
        rts

* Waits until no key is down, and a little longer, so a key is taken once.
* PA7 is the joystick comparator, not a key row, so it's left out.
KEYUP   clr     PIA0+2          every column at once
KEYUPLP lda     PIA0
        ora     #$80
        inca
        bne     KEYUPLP
        ldx     #$1000
KEYUPW  leax    -1,x
        bne     KEYUPW
        clr     PIA0+2
        lda     PIA0
        ora     #$80
        inca
        bne     KEYUPLP
        rts

* Clears the menu's part of the screen: everything under the status line.
CLRMENU ldx     #SCREEN+2*32
        lda     #$60
CLRMLP  sta     ,x+
        cmpx    #SCREEN+512
        bne     CLRMLP
        rts

* Clears the text screen to green spaces.
CLS     ldx     #SCREEN
        lda     #$60
CLSLP   sta     ,x+
        cmpx    #SCREEN+512
        bne     CLSLP
        rts

* Puts ASCII character A at Y, as a VDG screen code, and advances Y.  The VDG
* has no lower case, and shows $00-$3F inverse, so ASCII $20-$3F move up to
* $60-$7F.
PUTC    cmpa    #$60
        blo     PUTC1
        suba    #$20
PUTC1   cmpa    #$40
        bhs     PUTC2
        adda    #$40
PUTC2   sta     ,y+
        rts

* Prints the zero-terminated ASCII string at X at Y.
PRINT   lda     ,x+
        beq     PRDONE
        bsr     PUTC
        bra     PRINT
PRDONE  rts

* Prints an entry name at X at Y: NAMELEN characters, or up to a zero.
PRINTN  ldb     #NAMELEN
PRNLP   lda     ,x+
        beq     PRDONE
        bsr     PUTC
        decb
        bne     PRNLP
        rts

KNOCK   fcc     "!GRUBGO!"
TITLE   fcc     "COCO-GRUB V"
        fcb     0
RAMMSG  fcc     "RAM: "
        fcb     0
        IFDEF   COCO3
RAMSZS  fdb     K128,K256,K512,M1,M2
K128    fcc     "128K"
        fcb     0
K256    fcc     "256K"
        fcb     0
K512    fcc     "512K"
        fcb     0
M1      fcc     "1M"
        fcb     0
M2      fcc     "2M"
        fcb     0
        ELSE
K16     fcc     "16K"
        fcb     0
K32     fcc     "32K"
        fcb     0
K64     fcc     "64K"
        fcb     0
        ENDC
        IFDEF   COCO3
* Two spaces between fields, not three, so the CoCo 3's line, with the GIME on
* it, fits the row: "RAM: 512K  CPU: 6309  GIME: 1987".
CPUMSG  fcc     "  CPU: "
        ELSE
CPUMSG  fcc     "   CPU: "
        ENDC
        fcb     0
C6809   fcc     "6809"
        fcb     0
C6309   fcc     "6309"
        fcb     0
        IFDEF   COCO3
GIMEMSG fcc     "  GIME: "
        fcb     0
GIMESS  fdb     G1986,G1987,GX,GZ
G1986   fcc     "1986"
        fcb     0
G1987   fcc     "1987"
        fcb     0
GX      fcc     "X"
        fcb     0
GZ      fcc     "Z"
        fcb     0
        ENDC
CARTMSG fcc     "CARTRIDGE IN SLOT - '-' ENTRIES"
        fcb     0
PRESS   fcc     "PRESS A NUMBER TO BOOT"
        fcb     0
PRESSUB fcc     "PRESS A NUMBER, BREAK TO GO BACK"
        fcb     0

        include "menu.inc"

* The signalling page.  At $BC00 because the plugin looks for signals at
* chip offset $3C00.  Its contents don't matter; it's only ever read.
SIGPAGE equ     $BC00
        fill    $FF,SIGPAGE-*
        fill    $FF,$100

        IFDEF   COCO3
* The marker the DriveWire plugin reads, from 1.6.0, to know a one-chip boot
* slot holds this menu: the 8 bytes just below the vectors, chip offsets
* $7FEA-$7FF1.  A CoCo 3 boot slot has no X1 chip for the plugin to find, as
* an X pin left unconnected reads as selected.
        fill    $FF,$FFEA-*
        fcc     "!GRUBGO!"
        ELSE
        fill    $FF,$BFF2-*
        ENDC
        fdb     START,START,START,START,START,START,START
