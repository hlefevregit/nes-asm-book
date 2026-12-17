; mapper.asm — banques PRG/CHR et mappers 0, 1, 2, 4
%include "macros.inc"

extern prg_rom, prg_size, chr_rom, chr_size, mapper_id, mirroring
extern irq_line

global mapper_init, mapper_write, mapper_scanline
global prg_bank, chr_bank, prg_ram, chr_ram

section .bss
prg_bank:   resq 4              ; 4 fenêtres de 8 Ko : $8000 $A000 $C000 $E000
chr_bank:   resq 8              ; 8 fenêtres de 1 Ko : $0000 ... $1C00
mapper_write:    resq 1         ; handler d'écriture en $8000-$FFFF
mapper_scanline: resq 1         ; appelé une fois par ligne (MMC3)
prg_ram:    resb 8192
chr_ram:    resb 8192
; état MMC1
mmc1_shift: resb 1
mmc1_ctrl:  resb 1
mmc1_chr0:  resb 1
mmc1_chr1:  resb 1
mmc1_prg:   resb 1
; état MMC3
mmc3_select: resb 1
mmc3_regs:   resb 8
mmc3_latch:  resb 1
mmc3_count:  resb 1
mmc3_reload: resb 1
mmc3_irq_en: resb 1

section .rodata
mapper_table:                   ; init par numéro de mapper (0..4)
    dq init_nrom, init_mmc1, init_uxrom, init_nrom, init_mmc3
mmc1_mirror: db 2, 3, 1, 0      ; MMC1 -> notre codage de miroir

section .text

; set_prg8 : ecx = fenêtre (0..3), edx = numéro de banque de 8 Ko
set_prg8:
    mov eax, edx
    mov r8d, [rel prg_size]
    shr r8d, 13                 ; nombre de banques de 8 Ko
    xor edx, edx
    div r8d                     ; edx = banque modulo le nombre de banques
    shl rdx, 13
    add rdx, [rel prg_rom]
    lea rax, [rel prg_bank]
    mov [rax+rcx*8], rdx
    ret

; set_chr1 : ecx = fenêtre (0..7), edx = numéro de banque de 1 Ko
set_chr1:
    mov eax, edx
    mov r8d, [rel chr_size]
    shr r8d, 10
    xor edx, edx
    div r8d
    shl rdx, 10
    add rdx, [rel chr_rom]
    lea rax, [rel chr_bank]
    mov [rax+rcx*8], rdx
    ret

; nombre de banques de 8 Ko de PRG -> eax
prg_count8:
    mov eax, [rel prg_size]
    shr eax, 13
    ret

; mapper_init : disposition par défaut puis init spécifique
mapper_init:
    push rbx
    ; PRG : 0, 1, avant-dernière, dernière
    xor ecx, ecx
    xor edx, edx
    call set_prg8
    mov ecx, 1
    mov edx, 1
    call set_prg8
    call prg_count8
    lea edx, [eax-2]
    mov ecx, 2
    call set_prg8
    call prg_count8
    lea edx, [eax-1]
    mov ecx, 3
    call set_prg8
    ; CHR : 8 Ko linéaires
    xor ebx, ebx
.chr:
    mov ecx, ebx
    mov edx, ebx
    call set_chr1
    inc ebx
    cmp ebx, 8
    jb .chr
    lea rax, [rel mapper_nop]
    mov [rel mapper_write], rax
    mov [rel mapper_scanline], rax
    movzx eax, byte [rel mapper_id]
    lea rcx, [rel mapper_table]
    call [rcx+rax*8]
    pop rbx
    ret

mapper_nop:
    ret

; ---------------- mapper 0 : NROM ----------------
init_nrom:
    ret

; ---------------- mapper 2 : UxROM ----------------
init_uxrom:
    lea rax, [rel uxrom_write]
    mov [rel mapper_write], rax
    ret

uxrom_write:                    ; esi = numéro de banque de 16 Ko en $8000
    push rbx
    mov ebx, esi
    and ebx, 0x0F
    shl ebx, 1
    xor ecx, ecx
    mov edx, ebx
    call set_prg8
    mov ecx, 1
    lea edx, [ebx+1]
    call set_prg8
    pop rbx
    ret

; ---------------- mapper 1 : MMC1 ----------------
init_mmc1:
    lea rax, [rel mmc1_write]
    mov [rel mapper_write], rax
    mov byte [rel mmc1_shift], 0x10
    mov byte [rel mmc1_ctrl], 0x0C
    jmp mmc1_update

; edi = adresse, esi = valeur
mmc1_write:
    test esi, 0x80
    jz .shift
    mov byte [rel mmc1_shift], 0x10     ; reset du registre à décalage
    or byte [rel mmc1_ctrl], 0x0C
    jmp mmc1_update
.shift:
    movzx eax, byte [rel mmc1_shift]
    mov ecx, eax
    and ecx, 1                          ; 1 = c'était la 5e écriture
    shr eax, 1
    and esi, 1
    shl esi, 4
    or eax, esi
    test ecx, ecx
    jnz .complete
    mov [rel mmc1_shift], al
    ret
.complete:
    mov byte [rel mmc1_shift], 0x10
    shr edi, 13
    and edi, 3                          ; 0 ctrl, 1 chr0, 2 chr1, 3 prg
    lea rcx, [rel mmc1_ctrl]
    mov [rcx+rdi], al
    jmp mmc1_update

mmc1_update:
    push rbx
    push r12
    ; miroir
    movzx eax, byte [rel mmc1_ctrl]
    and eax, 3
    lea rcx, [rel mmc1_mirror]
    mov al, [rcx+rax]
    mov [rel mirroring], al
    ; PRG
    movzx eax, byte [rel mmc1_ctrl]
    shr eax, 2
    and eax, 3
    movzx ebx, byte [rel mmc1_prg]
    and ebx, 0x0F
    cmp eax, 2
    jb .prg32
    je .prg_fix_first
    ; mode 3 : $8000 commutable, $C000 = dernière banque
    lea r12d, [ebx*2]
    call prg_count8
    lea ebx, [eax-2]
    jmp .prg_set
.prg_fix_first:                         ; mode 2 : $8000 = banque 0
    lea ebx, [ebx*2]
    xor r12d, r12d
    jmp .prg_set
.prg32:                                 ; modes 0/1 : 32 Ko d'un bloc
    and ebx, 0x0E
    lea r12d, [ebx*2]
    lea ebx, [r12d+2]
.prg_set:                               ; r12 = banque 8 Ko en $8000, ebx = en $C000
    xor ecx, ecx
    mov edx, r12d
    call set_prg8
    mov ecx, 1
    lea edx, [r12d+1]
    call set_prg8
    mov ecx, 2
    mov edx, ebx
    call set_prg8
    mov ecx, 3
    lea edx, [ebx+1]
    call set_prg8
    ; CHR
    test byte [rel mmc1_ctrl], 0x10
    jnz .chr4
    movzx r12d, byte [rel mmc1_chr0]    ; mode 8 Ko
    and r12d, 0x1E
    shl r12d, 2
    lea ebx, [r12d+4]
    jmp .chr_set
.chr4:                                  ; deux banques de 4 Ko
    movzx r12d, byte [rel mmc1_chr0]
    shl r12d, 2
    movzx ebx, byte [rel mmc1_chr1]
    shl ebx, 2
.chr_set:                               ; r12 = 1 Ko en $0000, ebx = en $1000
    xor ecx, ecx
.chr_lo:
    push rcx
    lea edx, [r12d+ecx]
    call set_chr1
    pop rcx
    inc ecx
    cmp ecx, 4
    jb .chr_lo
.chr_hi:
    push rcx
    lea edx, [ebx+ecx-4]
    call set_chr1
    pop rcx
    inc ecx
    cmp ecx, 8
    jb .chr_hi
    pop r12
    pop rbx
    ret

; ---------------- mapper 4 : MMC3 ----------------
init_mmc3:
    lea rax, [rel mmc3_write]
    mov [rel mapper_write], rax
    lea rax, [rel mmc3_scanline]
    mov [rel mapper_scanline], rax
    mov byte [rel mmc3_regs+6], 0
    mov byte [rel mmc3_regs+7], 1
    jmp mmc3_update

mmc3_write:
    mov eax, edi
    and eax, 0xE001                     ; plage + bit 0 (pair/impair)
    cmp eax, 0x8000
    je .select
    cmp eax, 0x8001
    je .data
    cmp eax, 0xA000
    je .mirror
    cmp eax, 0xC000
    je .latch
    cmp eax, 0xC001
    je .reload
    cmp eax, 0xE000
    je .irq_off
    cmp eax, 0xE001
    je .irq_on
    ret
.select:
    mov [rel mmc3_select], sil
    jmp mmc3_update
.data:
    movzx eax, byte [rel mmc3_select]
    and eax, 7
    lea rcx, [rel mmc3_regs]
    mov [rcx+rax], sil
    jmp mmc3_update
.mirror:
    mov eax, esi
    and eax, 1
    xor eax, 1                          ; 0 -> vertical(1), 1 -> horizontal(0)
    mov [rel mirroring], al
    ret
.latch:
    mov [rel mmc3_latch], sil
    ret
.reload:
    mov byte [rel mmc3_count], 0
    mov byte [rel mmc3_reload], 1
    ret
.irq_off:
    mov byte [rel mmc3_irq_en], 0
    and byte [rel irq_line], ~IRQ_MAPPER & 0xFF
    ret
.irq_on:
    mov byte [rel mmc3_irq_en], 1
    ret

mmc3_update:
    push rbx
    push r12
    lea rbx, [rel mmc3_regs]
    ; PRG
    call prg_count8
    lea r12d, [eax-2]                   ; avant-dernière banque
    test byte [rel mmc3_select], 0x40
    jnz .prg_mode1
    xor ecx, ecx
    movzx edx, byte [rbx+6]
    call set_prg8
    mov ecx, 2
    mov edx, r12d
    call set_prg8
    jmp .prg_common
.prg_mode1:
    xor ecx, ecx
    mov edx, r12d
    call set_prg8
    mov ecx, 2
    movzx edx, byte [rbx+6]
    call set_prg8
.prg_common:
    mov ecx, 1
    movzx edx, byte [rbx+7]
    call set_prg8
    lea edx, [r12d+1]
    mov ecx, 3
    call set_prg8
    ; CHR : r12d = 0 ou 4 selon l'inversion A12
    xor r12d, r12d
    test byte [rel mmc3_select], 0x80
    jz .chr
    mov r12d, 4
.chr:
    ; R0/R1 : banques de 2 Ko dans la moitié r12
    mov ecx, r12d
    movzx edx, byte [rbx+0]
    and edx, 0xFE
    call set_chr1
    lea ecx, [r12d+1]
    movzx edx, byte [rbx+0]
    or edx, 1
    call set_chr1
    lea ecx, [r12d+2]
    movzx edx, byte [rbx+1]
    and edx, 0xFE
    call set_chr1
    lea ecx, [r12d+3]
    movzx edx, byte [rbx+1]
    or edx, 1
    call set_chr1
    ; R2..R5 : banques de 1 Ko dans l'autre moitié
    xor r12d, 4
    mov ecx, r12d
    movzx edx, byte [rbx+2]
    call set_chr1
    lea ecx, [r12d+1]
    movzx edx, byte [rbx+3]
    call set_chr1
    lea ecx, [r12d+2]
    movzx edx, byte [rbx+4]
    call set_chr1
    lea ecx, [r12d+3]
    movzx edx, byte [rbx+5]
    call set_chr1
    pop r12
    pop rbx
    ret

; appelé par le PPU au point 260 de chaque ligne quand le rendu est actif
mmc3_scanline:
    cmp byte [rel mmc3_count], 0
    je .reload
    cmp byte [rel mmc3_reload], 0
    jne .reload
    dec byte [rel mmc3_count]
    jmp .check
.reload:
    mov al, [rel mmc3_latch]
    mov [rel mmc3_count], al
    mov byte [rel mmc3_reload], 0
.check:
    cmp byte [rel mmc3_count], 0
    jne .done
    cmp byte [rel mmc3_irq_en], 0
    je .done
    or byte [rel irq_line], IRQ_MAPPER
.done:
    ret
