; Applesoft Double Hi-Res Extensions (ca65 version of ../dhgr.s)
; Load at $61C0 and CALL 25024 to install the commands.
; Build: cl65 -t apple2 -C apple2-asm.cfg --start-addr '$61C0'
;        -u __EXEHDR__ -o DHGR dhgr.asm apple2.lib

CLRSCR          = $0331
AMPVEC          = $03F5
ROWLO           = $06
ROWHI           = $07
RBYTE           = $08
LBYTE           = $09

; Install the clear routine and ampersand vector in low memory.
INSTALL:        ldx     #VECIMG-CLRIMG-1
COPYCLR:        lda     CLRIMG,X
                sta     CLRSCR,X
                dex
                bpl     COPYCLR
                ldx     #VECEND-VECIMG-1
COPYVEC:        lda     VECIMG,X
                sta     AMPVEC,X
                dex
                bpl     COPYVEC
                rts

; Clear AUX, then fall through to clear MAIN.
; The internal JSR uses the address after the copy to $0331.
CLRIMG:         sta     $C055
                jsr     CLRBANK
                sta     $C054
CLRMAIN:        lda     #$20
                sta     ROWHI
                lda     #0
                sta     ROWLO
                tay
CLRBYTE:        sta     (ROWLO),Y
                iny
                bne     CLRBYTE
                inc     ROWHI
                ldx     ROWHI
                cpx     #$40
                bne     CLRBYTE
                rts

CLRBANK         = CLRSCR+CLRMAIN-CLRIMG
VECIMG:         jmp     AMPHDL
VECEND:         .byte   0, 0, 0, 0, 0, 0 ; pad to $6200

; Applesoft ampersand handler at $6200.
CHRGET          = $00B1
CHRGOT          = $00B7
FRMNUM          = $DD67
COMMA           = $DEBE
SYNROM          = $DEC9
QTYROM          = $E199
GETADR          = $E752
FACEXP          = $9D
FACSGN          = $A2
HGRTOK          = $91
PLOTTK          = $8D

AMPHDL:         cmp     #PLOTTK ; Applesoft tokenizes PLOT
                bne     TRYLINE
                jmp     AMPPLOT
TRYLINE:        cmp     #$4C ; L in LINE
                bne     TRYBOX
                jmp     AMPLINE
TRYBOX:         cmp     #$42 ; B in BOX
                bne     TRYDHG
                jmp     AMPBOX
TRYDHG:         cmp     #$44 ; D in DHGR
                beq     AMPDHG
                cmp     #$43 ; C in CLS or CIRCLE
                bne     AMPSYN
                jsr     CHRGET
                cmp     #$4C ; L in CLS
                beq     AMPCLS
                cmp     #$49 ; I in CIRCLE
                beq     AMPCIR
AMPSYN:         jmp     SYNROM
AMPDHG:         jsr     CHRGET ; HGR tokenized after D
                cmp     #HGRTOK
                bne     AMPSYN
                jsr     CHRGET
                jsr     AMPEND
                jmp     SETDHG
AMPCLS:         jsr     CHRGET
                cmp     #$53 ; S
                bne     AMPSYN
                jsr     CHRGET
                jsr     AMPEND
                jmp     CLRDHG
AMPCIR:         jsr     CHRGET
                cmp     #$52 ; R
                bne     AMPSYN
                jsr     CHRGET
                cmp     #$43 ; C
                bne     AMPSYN
                jsr     CHRGET
                cmp     #$4C ; L
                bne     AMPSYN
                jsr     CHRGET
                cmp     #$45 ; E
                bne     AMPSYN
                jsr     CHRGET
                jsr     GETCTR
                jsr     COMMA
                jsr     UNSGND
                bne     AMPQTY ; R hi must be 0
                sty     RADBYT
                jsr     ARGEND
                jmp     DRWCIR
UNSGND:         jsr     FRMNUM ; eval expression
                lda     FACEXP
                beq     CONVR
                bit     FACSGN
                bmi     AMPQTY
CONVR:          jsr     GETADR ; FAC -> A=hi, Y=lo
                cmp     #0 ; set Z from hi
                rts
AMPQTY:         jmp     QTYROM
ARGEND:         jsr     CHRGOT
AMPEND:         beq     ENDOK
                cmp     #$3A
                beq     ENDOK
                jmp     SYNROM
ENDOK:          rts

; Read integer coordinates using Applesoft expressions.
GETCTR:         jsr     GETX
                sty     CNTXLO
                sta     CNTXHI
                jsr     COMMA
                jsr     GETY
                sty     CNTY
                rts
GETENDS:        jsr     GETCTR
                jsr     COMMA
                jsr     GETX
                sty     ENDXLO
                sta     ENDXHI
                jsr     COMMA
                jsr     GETY
                sty     ENDY
                jmp     ARGEND
GETX:           jsr     UNSGND
                cmp     #$02 ; X < $0230 (560)
                bcc     XOK
                bne     AMPQTY
                cpy     #$30
                bcs     AMPQTY
XOK:            rts
GETY:           jsr     UNSGND
                bne     AMPQTY ; Y hi must be 0
                cpy     #192
                bcs     AMPQTY
                rts
AMPPLOT:        jsr     CHRGET
                jsr     GETCTR
                jsr     ARGEND
                jmp     DRWPLOT
AMPLINE:        jsr     CHRGET
                cmp     #$49 ; I
                bne     NEWSYN
                jsr     CHRGET
                cmp     #$4E ; N
                bne     NEWSYN
                jsr     CHRGET
                cmp     #$45 ; E
                bne     NEWSYN
                jsr     CHRGET
                jsr     GETENDS
                jmp     DRWLINE
AMPBOX:         jsr     CHRGET
                cmp     #$4F ; O
                bne     NEWSYN
                jsr     CHRGET
                cmp     #$58 ; X
                bne     NEWSYN
                jsr     CHRGET
                jsr     GETENDS
                jmp     DRWBOX
NEWSYN:         jmp     SYNROM

; DHGR drawing routines. Uses ZP $06-$09
SETDHG:         sta     $C00D ; 80COL on
                sta     $C001 ; 80STORE on
                lda     $C057 ; HIRES on
                lda     $C052 ; full screen
                lda     $C05E ; DHIRES on
                lda     $C054 ; select MAIN
                lda     $C050 ; graphics
                rts
CLRDHG:         sta     $C001
                lda     $C057
                jmp     CLRSCR
DHGRMEM:        sta     $C001 ; DHGR page 1
                lda     $C057
                rts
DRWPLOT:        php
                cld
                jsr     DHGRMEM
                jsr     PLOTXY
                jmp     FINISH
DRWLINE:        php
                cld
                jsr     DHGRMEM
                jsr     LINEDRW
                jmp     FINISH

; Draw four edges using the line routine. Save the far Y
; and the start corner while the endpoints are changed.
DRWBOX:         php
                cld
                jsr     DHGRMEM
                lda     CNTY
                pha
                lda     CNTXHI
                pha
                lda     CNTXLO
                pha
                lda     ENDY
                pha
                lda     CNTY
                sta     ENDY
                jsr     LINEDRW
                pla
                sta     ENDY
                jsr     LINEDRW
                pla
                sta     ENDXLO
                pla
                sta     ENDXHI
                jsr     LINEDRW
                pla
                sta     ENDY
                jsr     LINEDRW
                jmp     FINISH

; Plot the pixel at CNTXLO/CNTXHI,CNTY.
PLOTXY:         jsr     CALCX
                stx     RBYTE
                tay
                lda     DOTMSK,Y
                pha
                lda     CNTY
                jsr     ROWADDR
                ldy     RBYTE
                pla
                jmp     PLTDOT

; Convert X to pair column in X and dot phase in A.
CALCX:          lda     CNTXLO
                jsr     DIV14
                ldy     CNTXHI
                clc
                adc     HIPHS,Y
                pha
                txa
                clc
                adc     HIPAIR,Y
                tax
                pla
                jmp     REDPHS
DRWCIR:         php
                cld
                jsr     DHGRMEM
                jsr     CALCX
                sta     CNTPHS
                stx     CNTCOL
                lda     RADBYT
                sta     CIRY
                lda     #0
                sta     CIRX
                lda     #1
                sec
                sbc     CIRY ; err = 1 - r
                sta     ERRLO
                lda     #0
                sbc     #0
                sta     ERRHI
CIRLP:          lda     CIRX
                cmp     CIRY
                bcc     PLTSTP
                bne     FINISH
                ldx     CIRY
                jsr     PLTFOUR
FINISH:         sta     $C054
                plp
                rts
PLTSTP:         jsr     PLTEGT
                inc     CIRX
                ldx     #0
                lda     CIRX
                ldy     ERRHI
                bmi     ADDSTP ; step east
                dec     CIRY ; step southeast
                sec
                sbc     CIRY
                bcs     ADDSTP
                dex
ADDSTP:         stx     STEPHI
                asl
                rol     STEPHI
                ora     #1 ; step = 2*val + 1
                clc
                adc     ERRLO
                sta     ERRLO
                lda     ERRHI
                adc     STEPHI
                sta     ERRHI
                jmp     CIRLP
PLTEGT:         lda     CIRX
                ldx     CIRY
                jsr     PLTFOUR
                lda     CIRY
                ldx     CIRX
PLTFOUR:        pha
                txa
                lsr
                adc     #0 ; ceil(dy/2)
                sta     ROWDLT
                pla
                jsr     DIV14
                sta     OFFPHS
                stx     ROWLO
                clc
                adc     CNTPHS
                cmp     #14
                bcc     rightPhase
                sbc     #14
rightPhase:     tay
                lda     CNTCOL
                adc     ROWLO
                sta     RBYTE
                lda     DOTMSK,Y
                sta     RMSK
                lda     CNTPHS
                sec
                sbc     OFFPHS
                bcs     leftPhase
                adc     #14
                clc
leftPhase:      tay
                lda     CNTCOL
                sbc     ROWLO
                sta     LBYTE
                lda     DOTMSK,Y
                sta     LMSK
                lda     CNTY
                sec
                sbc     ROWDLT
                bcc     LOWROW
                jsr     PLTROW
LOWROW:         lda     CNTY
                clc
                adc     ROWDLT
                bcs     OUTSID
                cmp     #192
                bcs     OUTSID
PLTROW:         jsr     ROWADDR
                ldy     RBYTE
                cpy     #40
                bcs     CHKLFT
                lda     RMSK
                jsr     PLTDOT
CHKLFT:         ldy     LBYTE
                cpy     #40
                bcs     OUTSID
                lda     LMSK
PLTDOT:         bpl     MAINDT ; bit 7 = AUX
                sta     $C055
                and     #$7F
                bpl     SETDOT
MAINDT:         sta     $C054
SETDOT:         ora     (ROWLO),Y
                sta     (ROWLO),Y
OUTSID:         rts

; Convert scanline A to a DHGR row address.
ROWADDR:        tax
                and     #7
                asl
                asl
                ora     #$20
                sta     ROWHI
                txa
                lsr
                lsr
                lsr
                tax
                lsr
                and     #3
                ora     ROWHI
                sta     ROWHI
                lda     ROWLOW,X
                sta     ROWLO
                rts
DIV14:          tax
                and     #15
                sta     ROWLO
                txa
                lsr
                lsr
                lsr
                lsr
                tax
                asl
                adc     ROWLO
REDPHS:         cmp     #14
                bcc     PHSRDY
                sbc     #14
                inx
                bne     REDPHS
PHSRDY:         rts

; Plot both endpoints with integer Bresenham stepping.
; The positive major length and the remainder are 16-bit.
LINEDRW:        ldx     #0
                sec
                lda     ENDXLO
                sbc     CNTXLO
                sta     LNMAJLO
                lda     ENDXHI
                sbc     CNTXHI
                sta     LNMAJHI
                bcs     LNXDEL
                dex
                sec
                lda     #0
                sbc     LNMAJLO
                sta     LNMAJLO
                lda     #0
                sbc     LNMAJHI
                sta     LNMAJHI
LNXDEL:         stx     LNXNEG
                ldy     #1
                sec
                lda     ENDY
                sbc     CNTY
                bcs     LNYDEL
                ldy     #$FF
                eor     #$FF
                adc     #1
LNYDEL:         sty     LNYSTEP
                sta     LNMINOR
                ldx     #0
                ldy     LNMAJHI
                bne     LNXMAJ
                cmp     LNMAJLO
                bcc     LNXMAJ
                beq     LNXMAJ
; Y is the major axis. Both deltas fit in one byte here.
                ldx     #$80
                ldy     LNMAJLO
                sty     LNMINOR
                sta     LNMAJLO
LNXMAJ:         stx     LNAXIS
; Start at floor((major-1)/2) so ties advance the minor axis.
                sec
                lda     LNMAJLO
                sbc     #1
                tax
                lda     LNMAJHI
                sbc     #0
                lsr
                sta     LNERRHI
                txa
                ror
                sta     LNERRLO
LINLOOP:        jsr     PLOTXY
                bit     LNAXIS
                bmi     LINCMPY
                lda     CNTXLO
                cmp     ENDXLO
                bne     LINSTEPX
                lda     CNTXHI
                cmp     ENDXHI
                beq     LINEND
LINSTEPX:       jsr     LININCX
                jsr     LINMIN
                bcs     LINLOOP
                jsr     LININCY
                jmp     LINLOOP
LINCMPY:        lda     CNTY
                cmp     ENDY
                beq     LINEND
                jsr     LININCY
                jsr     LINMIN
                bcs     LINLOOP
                jsr     LININCX
                jmp     LINLOOP
LINEND:         rts

; Return carry clear when the minor coordinate needs a step.
LINMIN:         sec
                lda     LNERRLO
                sbc     LNMINOR
                sta     LNERRLO
                lda     LNERRHI
                sbc     #0
                sta     LNERRHI
                bcs     LINMDON
                clc
                lda     LNERRLO
                adc     LNMAJLO
                sta     LNERRLO
                lda     LNERRHI
                adc     LNMAJHI
                sta     LNERRHI
                clc
LINMDON:        rts
LININCX:        lda     LNXNEG
                bmi     LINDECX
                inc     CNTXLO
                bne     LINXDON
                inc     CNTXHI
LINXDON:        rts
LINDECX:        lda     CNTXLO
                bne     LINDEXL
                dec     CNTXHI
LINDEXL:        dec     CNTXLO
                rts
LININCY:        lda     CNTY
                clc
                adc     LNYSTEP
                sta     CNTY
                rts

DOTMSK:         .byte   $81, $82, $84, $88, $90, $A0, $C0
                .byte   $01, $02, $04, $08, $10, $20, $40
HIPHS:          .byte   0, 4, 8
HIPAIR:         .byte   0, 18, 36
ROWLOW:         .byte   $00, $80, $00, $80, $00, $80, $00, $80
                .byte   $28, $A8, $28, $A8, $28, $A8, $28, $A8
                .byte   $50, $D0, $50, $D0, $50, $D0, $50, $D0
CNTXLO:         .byte   0
CNTXHI:         .byte   0
CNTY:           .byte   0
ENDXLO:         .byte   0
ENDXHI:         .byte   0
ENDY:           .byte   0
RADBYT:         .byte   0
CNTCOL:         .byte   0
CNTPHS:         .byte   0
CIRX:           .byte   0
CIRY:           .byte   0
ERRLO:          .byte   0
ERRHI:          .byte   0
STEPHI:         .byte   0
ROWDLT:         .byte   0
OFFPHS:         .byte   0
RMSK:           .byte   0
LMSK:           .byte   0
LNMAJLO:        .byte   0
LNMAJHI:        .byte   0
LNMINOR:        .byte   0
LNXNEG:         .byte   0
LNYSTEP:        .byte   0
LNAXIS:         .byte   0
LNERRLO:        .byte   0
LNERRHI:        .byte   0
