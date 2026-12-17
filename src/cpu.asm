; cpu.asm — émulation du MOS 6502 (Ricoh 2A03) de la NES
%include "macros.inc"

extern cpu_read, cpu_write

global cpu_init, cpu_reset, cpu_step
global cpu_a, cpu_x, cpu_y, cpu_sp, cpu_p, cpu_pc, cpu_cycles
global cpu_stall, nmi_pending, irq_line

section .bss
cpu_a:        resb 1
cpu_x:        resb 1
cpu_y:        resb 1
cpu_sp:       resb 1
cpu_p:        resb 1
page_crossed: resb 1
nmi_pending:  resb 1
irq_line:     resb 1
cpu_pc:       resw 1
              alignb 4
op_cycles:    resd 1
cpu_stall:    resd 1
              alignb 8
cpu_cycles:   resq 1
dispatch:     resq 256          ; un pointeur de handler par opcode

section .data
; cycles de base de chaque opcode (sans pénalités de page ni branches)
cycle_table:
    db 7,6,2,8,3,3,5,5,3,2,2,2,4,4,6,6
    db 2,5,2,8,4,4,6,6,2,4,2,7,4,4,7,7
    db 6,6,2,8,3,3,5,5,4,2,2,2,4,4,6,6
    db 2,5,2,8,4,4,6,6,2,4,2,7,4,4,7,7
    db 6,6,2,8,3,3,5,5,3,2,2,2,3,4,6,6
    db 2,5,2,8,4,4,6,6,2,4,2,7,4,4,7,7
    db 6,6,2,8,3,3,5,5,4,2,2,2,5,4,6,6
    db 2,5,2,8,4,4,6,6,2,4,2,7,4,4,7,7
    db 2,6,2,6,3,3,3,3,2,2,2,2,4,4,4,4
    db 2,6,2,6,4,4,4,4,2,5,2,5,5,5,5,5
    db 2,6,2,6,3,3,3,3,2,2,2,2,4,4,4,4
    db 2,5,2,5,4,4,4,4,2,4,2,4,4,4,4,4
    db 2,6,2,8,3,3,5,5,2,2,2,2,4,4,6,6
    db 2,5,2,8,4,4,6,6,2,4,2,7,4,4,7,7
    db 2,6,2,8,3,3,5,5,2,2,2,2,4,4,6,6
    db 2,5,2,8,4,4,6,6,2,4,2,7,4,4,7,7

; liste (opcode, handler) lue par cpu_init pour remplir 'dispatch'
%macro OPC 2
    dq %1, %2
%endmacro
opcode_list:
    ; chargements / stockages
    OPC 0xA9, op_lda_imm
    OPC 0xA5, op_lda_zp
    OPC 0xB5, op_lda_zpx
    OPC 0xAD, op_lda_abs
    OPC 0xBD, op_lda_abx
    OPC 0xB9, op_lda_aby
    OPC 0xA1, op_lda_izx
    OPC 0xB1, op_lda_izy
    OPC 0xA2, op_ldx_imm
    OPC 0xA6, op_ldx_zp
    OPC 0xB6, op_ldx_zpy
    OPC 0xAE, op_ldx_abs
    OPC 0xBE, op_ldx_aby
    OPC 0xA0, op_ldy_imm
    OPC 0xA4, op_ldy_zp
    OPC 0xB4, op_ldy_zpx
    OPC 0xAC, op_ldy_abs
    OPC 0xBC, op_ldy_abx
    OPC 0x85, op_sta_zp
    OPC 0x95, op_sta_zpx
    OPC 0x8D, op_sta_abs
    OPC 0x9D, op_sta_abx
    OPC 0x99, op_sta_aby
    OPC 0x81, op_sta_izx
    OPC 0x91, op_sta_izy
    OPC 0x86, op_stx_zp
    OPC 0x96, op_stx_zpy
    OPC 0x8E, op_stx_abs
    OPC 0x84, op_sty_zp
    OPC 0x94, op_sty_zpx
    OPC 0x8C, op_sty_abs
    ; transferts
    OPC 0xAA, op_tax
    OPC 0xA8, op_tay
    OPC 0x8A, op_txa
    OPC 0x98, op_tya
    OPC 0xBA, op_tsx
    OPC 0x9A, op_txs
    ; arithmétique et logique (8 modes chacun)
    %macro OPC8 2 ; nom, opcode de base (mode izx)
        OPC %2+0x08, op_%1_imm
        OPC %2+0x04, op_%1_zp
        OPC %2+0x14, op_%1_zpx
        OPC %2+0x0C, op_%1_abs
        OPC %2+0x1C, op_%1_abx
        OPC %2+0x18, op_%1_aby
        OPC %2+0x00, op_%1_izx
        OPC %2+0x10, op_%1_izy
    %endmacro
    OPC8 ora, 0x01
    OPC8 and, 0x21
    OPC8 eor, 0x41
    OPC8 adc, 0x61
    OPC8 cmp, 0xC1
    OPC8 sbc, 0xE1
    OPC 0xE0, op_cpx_imm
    OPC 0xE4, op_cpx_zp
    OPC 0xEC, op_cpx_abs
    OPC 0xC0, op_cpy_imm
    OPC 0xC4, op_cpy_zp
    OPC 0xCC, op_cpy_abs
    OPC 0x24, op_bit_zp
    OPC 0x2C, op_bit_abs
    ; lecture-modification-écriture
    %macro OPCRMW 2 ; nom, opcode du mode zp
        OPC %2+0x00, op_%1_zp
        OPC %2+0x10, op_%1_zpx
        OPC %2+0x08, op_%1_abs
        OPC %2+0x18, op_%1_abx
    %endmacro
    OPCRMW asl, 0x06
    OPCRMW lsr, 0x46
    OPCRMW rol, 0x26
    OPCRMW ror, 0x66
    OPCRMW inc, 0xE6
    OPCRMW dec, 0xC6
    OPC 0x0A, op_asl_acc
    OPC 0x4A, op_lsr_acc
    OPC 0x2A, op_rol_acc
    OPC 0x6A, op_ror_acc
    OPC 0xE8, op_inx
    OPC 0xC8, op_iny
    OPC 0xCA, op_dex
    OPC 0x88, op_dey
    ; branches
    OPC 0x10, op_bpl
    OPC 0x30, op_bmi
    OPC 0x50, op_bvc
    OPC 0x70, op_bvs
    OPC 0x90, op_bcc
    OPC 0xB0, op_bcs
    OPC 0xD0, op_bne
    OPC 0xF0, op_beq
    ; sauts, pile, interruptions
    OPC 0x4C, op_jmp_abs
    OPC 0x6C, op_jmp_ind
    OPC 0x20, op_jsr
    OPC 0x60, op_rts
    OPC 0x40, op_rti
    OPC 0x00, op_brk
    OPC 0x48, op_pha
    OPC 0x68, op_pla
    OPC 0x08, op_php
    OPC 0x28, op_plp
    ; flags
    OPC 0x18, op_clc
    OPC 0x38, op_sec
    OPC 0x58, op_cli
    OPC 0x78, op_sei
    OPC 0xD8, op_cld
    OPC 0xF8, op_sed
    OPC 0xB8, op_clv
    OPC 0xEA, op_nop
    ; ---- opcodes non officiels (utilisés par nestest et quelques jeux) ----
    OPC 0x1A, op_nop
    OPC 0x3A, op_nop
    OPC 0x5A, op_nop
    OPC 0x7A, op_nop
    OPC 0xDA, op_nop
    OPC 0xFA, op_nop
    OPC 0x80, op_nop_imm
    OPC 0x82, op_nop_imm
    OPC 0x89, op_nop_imm
    OPC 0xC2, op_nop_imm
    OPC 0xE2, op_nop_imm
    OPC 0x04, op_nop_zp
    OPC 0x44, op_nop_zp
    OPC 0x64, op_nop_zp
    OPC 0x14, op_nop_zpx
    OPC 0x34, op_nop_zpx
    OPC 0x54, op_nop_zpx
    OPC 0x74, op_nop_zpx
    OPC 0xD4, op_nop_zpx
    OPC 0xF4, op_nop_zpx
    OPC 0x0C, op_nop_abs
    OPC 0x1C, op_nop_abx
    OPC 0x3C, op_nop_abx
    OPC 0x5C, op_nop_abx
    OPC 0x7C, op_nop_abx
    OPC 0xDC, op_nop_abx
    OPC 0xFC, op_nop_abx
    OPC 0xA7, op_lax_zp
    OPC 0xB7, op_lax_zpy
    OPC 0xAF, op_lax_abs
    OPC 0xBF, op_lax_aby
    OPC 0xA3, op_lax_izx
    OPC 0xB3, op_lax_izy
    OPC 0x87, op_sax_zp
    OPC 0x97, op_sax_zpy
    OPC 0x8F, op_sax_abs
    OPC 0x83, op_sax_izx
    OPC 0xEB, op_sbc_imm
    ; combinaisons RMW + ALU, 7 modes chacune
    %macro OPCCOMBO 2 ; nom, opcode du mode izx
        OPC %2+0x04, op_%1_zp
        OPC %2+0x14, op_%1_zpx
        OPC %2+0x0C, op_%1_abs
        OPC %2+0x1C, op_%1_abx
        OPC %2+0x18, op_%1_aby
        OPC %2+0x00, op_%1_izx
        OPC %2+0x10, op_%1_izy
    %endmacro
    OPCCOMBO slo, 0x03
    OPCCOMBO rla, 0x23
    OPCCOMBO sre, 0x43
    OPCCOMBO rra, 0x63
    OPCCOMBO dcp, 0xC3
    OPCCOMBO isb, 0xE3
    dq -1

section .text

; ------------------------------------------------------------------
; cpu_init : remplit la table de dispatch
; ------------------------------------------------------------------
cpu_init:
    lea rdi, [rel dispatch]
    lea rax, [rel op_ill]
    mov ecx, 256
.fill:
    mov [rdi], rax
    add rdi, 8
    loop .fill
    lea rsi, [rel opcode_list]
    lea rdi, [rel dispatch]
.next:
    mov rax, [rsi]
    cmp rax, -1
    je .done
    mov rdx, [rsi+8]
    mov [rdi+rax*8], rdx
    add rsi, 16
    jmp .next
.done:
    ret

; ------------------------------------------------------------------
; petits outils mémoire
; ------------------------------------------------------------------
; fetch8 : lit l'octet à PC, incrémente PC -> eax
fetch8:
    movzx edi, word [rel cpu_pc]
    inc word [rel cpu_pc]
    jmp cpu_read

; fetch16 : lit un mot little-endian à PC -> eax
fetch16:
    push rbx
    call fetch8
    mov ebx, eax
    call fetch8
    shl eax, 8
    or eax, ebx
    pop rbx
    ret

; read16 : edi = adresse -> eax = mot
read16:
    push rbx
    push r12
    mov r12d, edi
    call cpu_read
    mov ebx, eax
    lea edi, [r12d+1]
    and edi, 0xFFFF
    call cpu_read
    shl eax, 8
    or eax, ebx
    pop r12
    pop rbx
    ret

; push8 : sil = octet à empiler
push8:
    movzx edi, byte [rel cpu_sp]
    or edi, 0x100
    dec byte [rel cpu_sp]
    jmp cpu_write

; pop8 -> eax
pop8:
    inc byte [rel cpu_sp]
    movzx edi, byte [rel cpu_sp]
    or edi, 0x100
    jmp cpu_read

; push16 : esi = mot (octet haut d'abord)
push16:
    push rbx
    mov ebx, esi
    shr esi, 8
    call push8
    movzx esi, bl
    call push8
    pop rbx
    ret

pop16:
    push rbx
    call pop8
    mov ebx, eax
    call pop8
    shl eax, 8
    or eax, ebx
    pop rbx
    ret

; set_zn : met à jour Z et N d'après al (al est préservé)
set_zn:
    and byte [rel cpu_p], ~(FLAG_Z|FLAG_N) & 0xFF
    test al, al
    jnz .nz
    or byte [rel cpu_p], FLAG_Z
.nz:
    mov cl, al
    and cl, FLAG_N
    or [rel cpu_p], cl
    ret

; ------------------------------------------------------------------
; reset, interruptions, step
; ------------------------------------------------------------------
cpu_reset:
    mov edi, 0xFFFC
    call read16
    mov [rel cpu_pc], ax
    mov byte [rel cpu_sp], 0xFD
    mov byte [rel cpu_p], FLAG_I|FLAG_U
    mov qword [rel cpu_cycles], 7
    ret

; interrupt : edi = vecteur (0xFFFA NMI, 0xFFFE IRQ)
interrupt:
    push rbx
    mov ebx, edi
    movzx esi, word [rel cpu_pc]
    call push16
    movzx esi, byte [rel cpu_p]
    and esi, ~FLAG_B & 0xFF
    or esi, FLAG_U
    call push8
    or byte [rel cpu_p], FLAG_I
    mov edi, ebx
    call read16
    mov [rel cpu_pc], ax
    pop rbx
    ret

; cpu_step : exécute une instruction (ou une interruption)
; retourne dans eax le nombre de cycles CPU consommés
cpu_step:
    mov eax, [rel cpu_stall]
    test eax, eax
    jz .no_stall
    mov dword [rel cpu_stall], 0
    add [rel cpu_cycles], rax
    ret
.no_stall:
    cmp byte [rel nmi_pending], 0
    je .no_nmi
    mov byte [rel nmi_pending], 0
    mov edi, 0xFFFA
    call interrupt
    mov eax, 7
    add [rel cpu_cycles], rax
    ret
.no_nmi:
    cmp byte [rel irq_line], 0
    je .exec
    test byte [rel cpu_p], FLAG_I
    jnz .exec
    mov edi, 0xFFFE
    call interrupt
    mov eax, 7
    add [rel cpu_cycles], rax
    ret
.exec:
    call fetch8                         ; eax = opcode
    lea rcx, [rel cycle_table]
    movzx edx, byte [rcx+rax]
    mov [rel op_cycles], edx
    mov byte [rel page_crossed], 0
    lea rcx, [rel dispatch]
    call [rcx+rax*8]
    mov eax, [rel op_cycles]
    add [rel cpu_cycles], rax
    ret

; ------------------------------------------------------------------
; modes d'adressage : retournent l'adresse effective dans eax
; ------------------------------------------------------------------
am_imm:
    movzx eax, word [rel cpu_pc]
    inc word [rel cpu_pc]
    ret

am_zp:
    jmp fetch8

am_zpx:
    call fetch8
    add al, [rel cpu_x]
    movzx eax, al
    ret

am_zpy:
    call fetch8
    add al, [rel cpu_y]
    movzx eax, al
    ret

am_abs:
    jmp fetch16

; ajoute un index 8 bits à une base 16 bits, détecte le changement de page
%macro INDEXED 1
    call fetch16
    mov ecx, eax
    movzx edx, byte [rel %1]
    add eax, edx
    and eax, 0xFFFF
    xor ecx, eax
    test ecx, 0xFF00
    setnz byte [rel page_crossed]
    ret
%endmacro
am_abx: INDEXED cpu_x
am_aby: INDEXED cpu_y

am_izx:                     ; ($zp,X)
    push rbx
    call fetch8
    add al, [rel cpu_x]
    movzx ebx, al
    mov edi, ebx
    call cpu_read
    xchg eax, ebx           ; ebx = octet bas, eax = pointeur
    inc al                  ; le pointeur reste en page zéro
    movzx edi, al
    call cpu_read
    shl eax, 8
    or eax, ebx
    pop rbx
    ret

am_izy:                     ; ($zp),Y
    push rbx
    call fetch8
    movzx ebx, al
    mov edi, ebx
    call cpu_read
    xchg eax, ebx
    inc al
    movzx edi, al
    call cpu_read
    shl eax, 8
    or eax, ebx             ; eax = base
    mov ecx, eax
    movzx edx, byte [rel cpu_y]
    add eax, edx
    and eax, 0xFFFF
    xor ecx, eax
    test ecx, 0xFF00
    setnz byte [rel page_crossed]
    pop rbx
    ret

; ------------------------------------------------------------------
; générateurs de handlers
; ------------------------------------------------------------------
; READ_OP nom, mode, corps : lit l'opérande puis saute au corps (al = valeur)
%macro READ_OP 3
op_%1_%2:
    call am_%2
    mov edi, eax
    movzx ecx, byte [rel page_crossed]
    add [rel op_cycles], ecx
    call cpu_read
    jmp %3
%endmacro

%macro READ_ALL8 2
    READ_OP %1, imm, %2
    READ_OP %1, zp,  %2
    READ_OP %1, zpx, %2
    READ_OP %1, abs, %2
    READ_OP %1, abx, %2
    READ_OP %1, aby, %2
    READ_OP %1, izx, %2
    READ_OP %1, izy, %2
%endmacro

; STORE_OP nom, mode, registre
%macro STORE_OP 3
op_%1_%2:
    call am_%2
    mov edi, eax
    movzx esi, byte [rel %3]
    jmp cpu_write
%endmacro

; RMW_OP nom, mode, corps : lit, transforme (al -> al), réécrit
%macro RMW_OP 3
op_%1_%2:
    push rbx
    call am_%2
    mov ebx, eax
    mov edi, eax
    call cpu_read
    call %3
    mov edi, ebx
    movzx esi, al
    pop rbx
    jmp cpu_write
%endmacro

%macro RMW_ALL 2
    RMW_OP %1, zp,  %2
    RMW_OP %1, zpx, %2
    RMW_OP %1, abs, %2
    RMW_OP %1, abx, %2
%endmacro

%macro ACC_OP 2
op_%1_acc:
    mov al, [rel cpu_a]
    call %2
    mov [rel cpu_a], al
    ret
%endmacro

; ------------------------------------------------------------------
; chargements, stockages, transferts
; ------------------------------------------------------------------
do_lda:
    mov [rel cpu_a], al
    jmp set_zn
do_ldx:
    mov [rel cpu_x], al
    jmp set_zn
do_ldy:
    mov [rel cpu_y], al
    jmp set_zn

READ_ALL8 lda, do_lda
READ_OP ldx, imm, do_ldx
READ_OP ldx, zp,  do_ldx
READ_OP ldx, zpy, do_ldx
READ_OP ldx, abs, do_ldx
READ_OP ldx, aby, do_ldx
READ_OP ldy, imm, do_ldy
READ_OP ldy, zp,  do_ldy
READ_OP ldy, zpx, do_ldy
READ_OP ldy, abs, do_ldy
READ_OP ldy, abx, do_ldy

STORE_OP sta, zp,  cpu_a
STORE_OP sta, zpx, cpu_a
STORE_OP sta, abs, cpu_a
STORE_OP sta, abx, cpu_a
STORE_OP sta, aby, cpu_a
STORE_OP sta, izx, cpu_a
STORE_OP sta, izy, cpu_a
STORE_OP stx, zp,  cpu_x
STORE_OP stx, zpy, cpu_x
STORE_OP stx, abs, cpu_x
STORE_OP sty, zp,  cpu_y
STORE_OP sty, zpx, cpu_y
STORE_OP sty, abs, cpu_y

; TRANSFER nom, source, destination, maj_flags
%macro TRANSFER 4
op_%1:
    mov al, [rel %2]
    mov [rel %3], al
    %if %4
        jmp set_zn
    %else
        ret
    %endif
%endmacro
TRANSFER tax, cpu_a, cpu_x, 1
TRANSFER tay, cpu_a, cpu_y, 1
TRANSFER txa, cpu_x, cpu_a, 1
TRANSFER tya, cpu_y, cpu_a, 1
TRANSFER tsx, cpu_sp, cpu_x, 1
TRANSFER txs, cpu_x, cpu_sp, 0

; ------------------------------------------------------------------
; arithmétique : on laisse le x86 calculer C et V pour nous
; ------------------------------------------------------------------
do_adc:
    mov cl, [rel cpu_p]
    shr cl, 1               ; CF x86 = C du 6502
    mov cl, [rel cpu_a]
    adc cl, al              ; addition avec retenue, 8 bits
    setc dl
    seto dh
    jmp adc_sbc_end
do_sbc:
    mov cl, [rel cpu_p]
    shr cl, 1
    cmc                     ; emprunt x86 = !C du 6502
    mov cl, [rel cpu_a]
    sbb cl, al
    setnc dl                ; C 6502 = pas d'emprunt
    seto dh
adc_sbc_end:
    and byte [rel cpu_p], ~(FLAG_C|FLAG_V) & 0xFF
    or [rel cpu_p], dl
    shl dh, 6
    or [rel cpu_p], dh
    mov al, cl
    mov [rel cpu_a], al
    jmp set_zn

; COMPARE registre : C = (reg >= M), Z/N d'après reg - M
%macro COMPARE 1
    mov cl, [rel %1]
    and byte [rel cpu_p], ~FLAG_C & 0xFF
    cmp cl, al
    setnc dl
    or [rel cpu_p], dl
    sub cl, al
    mov al, cl
    jmp set_zn
%endmacro
do_cmp: COMPARE cpu_a
do_cpx: COMPARE cpu_x
do_cpy: COMPARE cpu_y

do_ora:
    or al, [rel cpu_a]
    jmp do_lda
do_and:
    and al, [rel cpu_a]
    jmp do_lda
do_eor:
    xor al, [rel cpu_a]
    jmp do_lda

do_bit:
    and byte [rel cpu_p], ~(FLAG_Z|FLAG_V|FLAG_N) & 0xFF
    mov cl, al
    and cl, FLAG_V|FLAG_N
    or [rel cpu_p], cl
    test al, [rel cpu_a]
    jnz .nz
    or byte [rel cpu_p], FLAG_Z
.nz:
    ret

READ_ALL8 ora, do_ora
READ_ALL8 and, do_and
READ_ALL8 eor, do_eor
READ_ALL8 adc, do_adc
READ_ALL8 sbc, do_sbc
READ_ALL8 cmp, do_cmp
READ_OP cpx, imm, do_cpx
READ_OP cpx, zp,  do_cpx
READ_OP cpx, abs, do_cpx
READ_OP cpy, imm, do_cpy
READ_OP cpy, zp,  do_cpy
READ_OP cpy, abs, do_cpy
READ_OP bit, zp,  do_bit
READ_OP bit, abs, do_bit

; ------------------------------------------------------------------
; décalages, rotations, inc/dec : al -> al
; ------------------------------------------------------------------
do_asl:
    and byte [rel cpu_p], ~FLAG_C & 0xFF
    shl al, 1
    setc dl
    or [rel cpu_p], dl
    jmp set_zn
do_lsr:
    and byte [rel cpu_p], ~FLAG_C & 0xFF
    shr al, 1
    setc dl
    or [rel cpu_p], dl
    jmp set_zn
do_rol:
    mov cl, [rel cpu_p]
    shr cl, 1               ; CF = ancienne retenue
    rcl al, 1
    setc dl
    and byte [rel cpu_p], ~FLAG_C & 0xFF
    or [rel cpu_p], dl
    jmp set_zn
do_ror:
    mov cl, [rel cpu_p]
    shr cl, 1
    rcr al, 1
    setc dl
    and byte [rel cpu_p], ~FLAG_C & 0xFF
    or [rel cpu_p], dl
    jmp set_zn
do_inc:
    inc al
    jmp set_zn
do_dec:
    dec al
    jmp set_zn

RMW_ALL asl, do_asl
RMW_ALL lsr, do_lsr
RMW_ALL rol, do_rol
RMW_ALL ror, do_ror
RMW_ALL inc, do_inc
RMW_ALL dec, do_dec
ACC_OP asl, do_asl
ACC_OP lsr, do_lsr
ACC_OP rol, do_rol
ACC_OP ror, do_ror

%macro INCDEC_REG 3 ; nom, registre, inc|dec
op_%1:
    mov al, [rel %2]
    %3 al
    mov [rel %2], al
    jmp set_zn
%endmacro
INCDEC_REG inx, cpu_x, inc
INCDEC_REG iny, cpu_y, inc
INCDEC_REG dex, cpu_x, dec
INCDEC_REG dey, cpu_y, dec

; ------------------------------------------------------------------
; branches : BRANCH nom, flag, saut_si_flag (1) ou si_pas_flag (0)
; ------------------------------------------------------------------
%macro BRANCH 3
op_%1:
    call fetch8                 ; al = déplacement signé
    test byte [rel cpu_p], %2
    %if %3
        jz .not_taken
    %else
        jnz .not_taken
    %endif
    inc dword [rel op_cycles]   ; +1 si la branche est prise
    movsx eax, al
    movzx ecx, word [rel cpu_pc]
    lea edx, [ecx+eax]
    and edx, 0xFFFF
    xor ecx, edx
    test ecx, 0xFF00
    jz .same_page
    inc dword [rel op_cycles]   ; +1 encore si on change de page
.same_page:
    mov [rel cpu_pc], dx
.not_taken:
    ret
%endmacro
BRANCH bpl, FLAG_N, 0
BRANCH bmi, FLAG_N, 1
BRANCH bvc, FLAG_V, 0
BRANCH bvs, FLAG_V, 1
BRANCH bcc, FLAG_C, 0
BRANCH bcs, FLAG_C, 1
BRANCH bne, FLAG_Z, 0
BRANCH beq, FLAG_Z, 1

; ------------------------------------------------------------------
; sauts et pile
; ------------------------------------------------------------------
op_jmp_abs:
    call fetch16
    mov [rel cpu_pc], ax
    ret

op_jmp_ind:                     ; reproduit le bug du 6502 en fin de page
    push rbx
    call fetch16
    mov ebx, eax
    mov edi, eax
    call cpu_read
    xchg eax, ebx               ; ebx = octet bas, eax = pointeur
    inc al                      ; l'octet haut ne retient pas !
    movzx edi, ax
    call cpu_read
    shl eax, 8
    or eax, ebx
    mov [rel cpu_pc], ax
    pop rbx
    ret

op_jsr:
    push rbx
    call fetch16
    mov ebx, eax
    movzx esi, word [rel cpu_pc]
    dec esi                     ; adresse du dernier octet de l'opérande
    and esi, 0xFFFF
    call push16
    mov [rel cpu_pc], bx
    pop rbx
    ret

op_rts:
    call pop16
    inc eax
    mov [rel cpu_pc], ax
    ret

op_rti:
    call pop8
    and al, ~FLAG_B & 0xFF
    or al, FLAG_U
    mov [rel cpu_p], al
    call pop16
    mov [rel cpu_pc], ax
    ret

op_brk:
    inc word [rel cpu_pc]       ; BRK saute un octet de padding
    movzx esi, word [rel cpu_pc]
    call push16
    movzx esi, byte [rel cpu_p]
    or esi, FLAG_B|FLAG_U
    call push8
    or byte [rel cpu_p], FLAG_I
    mov edi, 0xFFFE
    call read16
    mov [rel cpu_pc], ax
    ret

op_pha:
    movzx esi, byte [rel cpu_a]
    jmp push8
op_php:
    movzx esi, byte [rel cpu_p]
    or esi, FLAG_B|FLAG_U
    jmp push8
op_pla:
    call pop8
    jmp do_lda
op_plp:
    call pop8
    and al, ~FLAG_B & 0xFF
    or al, FLAG_U
    mov [rel cpu_p], al
    ret

; ------------------------------------------------------------------
; flags
; ------------------------------------------------------------------
%macro FLAGOP 3 ; nom, flag, set(1)/clear(0)
op_%1:
    %if %3
        or byte [rel cpu_p], %2
    %else
        and byte [rel cpu_p], ~%2 & 0xFF
    %endif
    ret
%endmacro
FLAGOP clc, FLAG_C, 0
FLAGOP sec, FLAG_C, 1
FLAGOP cli, FLAG_I, 0
FLAGOP sei, FLAG_I, 1
FLAGOP cld, FLAG_D, 0
FLAGOP sed, FLAG_D, 1
FLAGOP clv, FLAG_V, 0

op_nop:
op_ill:                         ; opcode inconnu : traité comme un NOP d'un octet
do_nothing:
    ret

; ------------------------------------------------------------------
; opcodes non officiels
; ------------------------------------------------------------------
READ_OP nop, imm, do_nothing    ; NOP qui lisent un opérande
READ_OP nop, zp,  do_nothing
READ_OP nop, zpx, do_nothing
READ_OP nop, abs, do_nothing
READ_OP nop, abx, do_nothing

do_lax:                         ; LAX = LDA + LDX
    mov [rel cpu_x], al
    jmp do_lda
READ_OP lax, zp,  do_lax
READ_OP lax, zpy, do_lax
READ_OP lax, abs, do_lax
READ_OP lax, aby, do_lax
READ_OP lax, izx, do_lax
READ_OP lax, izy, do_lax

%macro SAX_OP 1                 ; SAX : stocke A AND X, sans toucher aux flags
op_sax_%1:
    call am_%1
    mov edi, eax
    movzx esi, byte [rel cpu_a]
    and sil, [rel cpu_x]
    jmp cpu_write
%endmacro
SAX_OP zp
SAX_OP zpy
SAX_OP abs
SAX_OP izx

; COMBO nom, op_rmw, op_alu : la valeur réécrite est celle du RMW
%macro COMBO 3
do_%1:
    call %2
    push rax
    call %3
    pop rax
    ret
RMW_OP %1, zp,  do_%1
RMW_OP %1, zpx, do_%1
RMW_OP %1, abs, do_%1
RMW_OP %1, abx, do_%1
RMW_OP %1, aby, do_%1
RMW_OP %1, izx, do_%1
RMW_OP %1, izy, do_%1
%endmacro
COMBO slo, do_asl, do_ora
COMBO rla, do_rol, do_and
COMBO sre, do_lsr, do_eor
COMBO rra, do_ror, do_adc
COMBO dcp, do_dec, do_cmp
COMBO isb, do_inc, do_sbc
