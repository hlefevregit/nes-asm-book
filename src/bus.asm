; bus.asm — décodage d'adresses du CPU
%include "macros.inc"

extern ppu_read_reg, ppu_write_reg, ppu_oam, ppu_oam_addr
extern ctrl_read, ctrl_write
extern apu_read_status, apu_write
extern prg_bank, prg_ram, mapper_write
extern cpu_stall, cpu_cycles

global cpu_read, cpu_write, ram

section .bss
ram: resb 0x800                 ; 2 Ko de RAM interne

section .text

; cpu_read : edi = adresse 16 bits -> eax = octet
cpu_read:
    cmp edi, 0x2000
    jae .not_ram
    and edi, 0x7FF              ; miroirs de la RAM
    lea rax, [rel ram]
    movzx eax, byte [rax+rdi]
    ret
.not_ram:
    cmp edi, 0x4000
    jae .not_ppu
    and edi, 7                  ; $2000-$2007 répétés jusqu'à $3FFF
    jmp ppu_read_reg
.not_ppu:
    cmp edi, 0x4015
    je apu_read_status
    cmp edi, 0x4016
    je .pad1
    cmp edi, 0x4017
    je .pad2
    cmp edi, 0x6000
    jae .not_io
    mov eax, edi                ; bus ouvert : on renvoie l'octet haut
    shr eax, 8
    ret
.pad1:
    xor edi, edi
    jmp ctrl_read
.pad2:
    mov edi, 1
    jmp ctrl_read
.not_io:
    cmp edi, 0x8000
    jae .rom
    lea rax, [rel prg_ram]
    movzx eax, byte [rax+rdi-0x6000]
    ret
.rom:
    mov ecx, edi
    shr ecx, 13
    and ecx, 3                  ; quelle fenêtre de 8 Ko
    lea rax, [rel prg_bank]
    mov rax, [rax+rcx*8]
    and edi, 0x1FFF
    movzx eax, byte [rax+rdi]
    ret

; cpu_write : edi = adresse, esi = octet
cpu_write:
    cmp edi, 0x2000
    jae .not_ram
    and edi, 0x7FF
    lea rax, [rel ram]
    mov [rax+rdi], sil
    ret
.not_ram:
    cmp edi, 0x4000
    jae .not_ppu
    and edi, 7
    jmp ppu_write_reg
.not_ppu:
    cmp edi, 0x4014
    je oam_dma
    cmp edi, 0x4016
    je ctrl_write
    cmp edi, 0x4018
    jb apu_write
    cmp edi, 0x6000
    jb .ignore
    cmp edi, 0x8000
    jae .mapper
    lea rax, [rel prg_ram]
    mov [rax+rdi-0x6000], sil
.ignore:
    ret
.mapper:
    jmp [rel mapper_write]

; oam_dma : copie la page esi*$100 dans l'OAM, bloque le CPU 513/514 cycles
oam_dma:
    push rbx
    push r12
    mov ebx, esi
    shl ebx, 8
    xor r12d, r12d
.loop:
    lea edi, [ebx+r12d]
    call cpu_read
    movzx ecx, byte [rel ppu_oam_addr]
    lea rdx, [rel ppu_oam]
    mov [rdx+rcx], al
    inc byte [rel ppu_oam_addr]
    inc r12d
    cmp r12d, 256
    jb .loop
    mov eax, 513
    mov rcx, [rel cpu_cycles]
    and ecx, 1
    add eax, ecx                ; +1 sur un cycle impair
    add [rel cpu_stall], eax
    pop r12
    pop rbx
    ret
