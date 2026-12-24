| A ROM for +define+IRQ_SWEEP. The ROM loop where the cold-boot fault hits
| ($40814878: BTST, BEQ, BSR, BRA) at its real address, with level 1 interrupts
| from tb_top at every phase. The handler checks its stack frame through the
| data cache and again from SDRAM, and draws on the 8*24 up to the RTE.
| Mailbox: $1000 counts interrupts, $1004 is nonzero on failure, $1008 is
| nonzero while the loop runs, $100C the configuration. A check of operand
| sizes and alignments comes first.
	.text
	.org 0
	.long 0x00180000, 0x40800100
	.org 0x100
start:	move.w #0x2700, %sr
	lea 0x40800000, %a0
	tst.l (%a0)                      | overlay off
	sub.l %a0, %a0
	lea unexpected(%pc), %a1
	move.w #255, %d0
1:	move.l %a1, (%a0)+
	dbra %d0, 1b
	lea handler(%pc), %a1
	move.l %a1, 0x64.w
	clr.l 0x1000.w
	clr.l 0x1004.w
	clr.l 0x1008.w
	clr.l 0x100c.w
	lea 0x40800000, %a0
	| 8 bpp at 640x480, palette left alone, VBL off
	lea 0xfe200000, %a3
	move.w #1, 10(%a3)
	move.w #162, 14(%a3)
	move.b #0x18, 0x20b(%a3)
	move.b #0, 0x13f(%a3)
	move.l #0x0808, %d0
	movec %d0, %cacr
	| identity map: 16 pages of 256 MB under $00-$FF
	lea 0x2000.w, %a0
	moveq #0, %d1
	moveq #15, %d0
1:	move.l %d1, %d2
	or.w #1, %d2
	cmp.l #0x50000000, %d1           | cache only RAM and ROM
	bcs.s 2f
	or.w #0x40, %d2
2:	move.l %d2, (%a0)+
	add.l #0x10000000, %d1
	dbra %d0, 1b
	lea 0x3000.w, %a0
	move.l #0x7fff0002, (%a0)
	move.l #0x00002000, 4(%a0)
	move.l #0x80c04880, 8(%a0)       | on, 4K pages, 4+8+8 bits
	moveq #0, %d7                    | configuration
	moveq #0, %d5
	moveq #0, %d6

	bsr sizes                        | caches off
	move.l #0x0909, %d0
	movec %d0, %cacr
	bsr sizes                        | caches on

config:	move.l %d7, 0x100c.w
	| bits 0-2: stack offset in words; bit 3: data cache; bit 4: MMU
	pflusha
	btst #4, %d7
	beq.s 1f
	pmove (%a0), %crp
	pmove 8(%a0), %tc
1:	move.l #0x0909, %d0              | clear both, enable both
	btst #3, %d7
	beq.s 2f
	move.l #0x0809, %d0              | instruction cache alone
2:	movec %d0, %cacr
	lea 0x180000, %sp
	move.l %d7, %d0
	and.w #7, %d0
	add.w %d0, %d0
	sub.w %d0, %sp
	lea 0x1008.w, %a2
	lea 0x40814800, %a1
	lea 0xfe07fff0, %a4              | off the visible screen
	move.l #0x01000100, (%a2)
	move.w #0x2000, %sr
	jsr 0x40814878
	move.w #0x2700, %sr
	addq.l #1, %d7
	and.l #31, %d7
	bra config

| Every operand size at every offset in RAM, against the same store made byte
| by byte, read back as longs, words and bytes at every offset.
sizes:	moveq #0, %d4                    | offset 0-7, plus 8 a size
1:	lea 0x4000.w, %a0
	lea 0x4100.w, %a1
	moveq #7, %d0
2:	move.l #0x5aa53cc3, (%a0)+
	move.l #0x5aa53cc3, (%a1)+
	dbra %d0, 2b
	lea 0x4004.w, %a0
	lea 0x4104.w, %a1
	move.w %d4, %d0
	and.w #7, %d0
	add.w %d0, %a0
	add.w %d0, %a1
	move.l #0x12345678, %d1
	move.w %d4, %d2
	lsr.w #3, %d2
	beq.s 3f
	subq.w #1, %d2
	beq.s 4f
	move.l %d1, (%a0)
	rol.l #8, %d1
	move.b %d1, (%a1)+
	rol.l #8, %d1
	move.b %d1, (%a1)+
	rol.l #8, %d1
	move.b %d1, (%a1)+
	rol.l #8, %d1
	move.b %d1, (%a1)+
	bra.s 5f
4:	move.w %d1, (%a0)
	rol.w #8, %d1
	move.b %d1, (%a1)+
	rol.w #8, %d1
	move.b %d1, (%a1)+
	bra.s 5f
3:	move.b %d1, (%a0)
	move.b %d1, (%a1)
5:	lea 0x4000.w, %a0
	lea 0x4100.w, %a1
	moveq #27, %d2
6:	move.l (%a0), %d0
	cmp.l (%a1), %d0
	bne.s 7f
	move.w (%a0), %d0
	cmp.w (%a1), %d0
	bne.s 7f
	move.b (%a0)+, %d0
	cmp.b (%a1)+, %d0
	bne.s 7f
	dbra %d2, 6b
	addq.w #1, %d4
	cmp.w #24, %d4
	bne 1b
	rts
7:	move.l %d4, %d0
	moveq #3, %d3
	bra bad

handler: movem.l %d0-%d3/%a0-%a3, -(%sp)
	move.l 34(%sp), %d0              | PC through the data cache
	moveq #1, %d3
	bsr check
	movec %cacr, %d2
	move.l %d2, %d1
	or.w #0x0800, %d1                | clear the data cache
	movec %d1, %cacr
	moveq #2, %d3
	move.l 34(%sp), %d0
	bsr check
	move.w 38(%sp), %d0
	cmp.w #0x0064, %d0
	bne bad
	move.w 32(%sp), %d0
	and.w #0xf700, %d0
	cmp.w #0x2000, %d0
	bne bad
	movec %d2, %cacr
	addq.l #1, 0x1000.w
	move.l 0x1000.w, %d0
	and.w #0x7ff, %d0
	bne.s 1f
	clr.l 0x1008.w                   | end this configuration
1:	move.l %d0, (%a4)
	move.l (%a4), %d1
	cmp.l %d0, %d1
	bne bad
	movem.l (%sp)+, %d0-%d3/%a0-%a3
	move.l %d6, (%a4)                | still posting when RTE pops the frame
	rte

check:	move.l %d0, %d1
	sub.l #0x40814878, %d1
	cmp.l #0x60, %d1
	bhi bad
	btst #0, %d1
	bne bad
	rts
bad:	move.l %d0, 0x1010.w
	move.l %d3, 0x1004.w
	bra.s .
unexpected:
	move.l 2(%sp), 0x1010.w
	move.l #0xee, 0x1004.w
	bra.s .

	.org 0x14878
loop:	btst #0, (%a2)
	beq.s 9f
	bsr.s sub
	bra.s loop
9:	moveq #0, %d0
	rts
	.org 0x148c4
sub:	move.w %sr, %d0
	andi.w #0x700, %d0
	beq.s 1f
	btst #2, 0x1a00(%a1)
	beq.s 1f
	bsr.s 2f
1:	rts
2:	rts
	.org 0x100000
