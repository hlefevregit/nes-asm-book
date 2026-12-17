; rom.asm — chargement d'une ROM iNES et des sauvegardes
%include "macros.inc"

extern prg_ram, chr_ram
extern print_str, die

global rom_load, save_load, save_store
global prg_rom, prg_size, chr_rom, chr_size, chr_is_ram
global mapper_id, mirroring, has_battery

section .bss
prg_rom:     resq 1             ; pointeur vers la PRG-ROM (dans le mmap)
chr_rom:     resq 1             ; pointeur vers la CHR (ROM ou chr_ram)
prg_size:    resd 1
chr_size:    resd 1
mapper_id:   resb 1
mirroring:   resb 1             ; 0 horizontal, 1 vertical, 2 écran A, 3 écran B
has_battery: resb 1
chr_is_ram:  resb 1
statbuf:     resb 144           ; struct stat
save_path:   resb 4096

section .rodata
msg_open:   db "impossible d'ouvrir la ROM", 10, 0
msg_magic:  db "ce n'est pas un fichier iNES", 10, 0
msg_mapper: db "mapper non supporte", 10, 0
sav_ext:    db ".sav", 0

section .text

; rom_load : rdi = chemin (C string)
rom_load:
    push rbx
    push r12
    mov r12, rdi
    call make_save_path
    SYSCALL SYS_OPEN, r12, O_RDONLY, 0
    test rax, rax
    js .err_open
    mov rbx, rax                        ; fd
    lea rsi, [rel statbuf]
    SYSCALL SYS_FSTAT, rbx, rsi
    mov rsi, [rel statbuf+48]           ; st_size
    ; mmap(NULL, taille, PROT_READ, MAP_PRIVATE, fd, 0)
    xor edi, edi
    mov edx, PROT_READ
    mov r10d, MAP_PRIVATE
    mov r8, rbx
    xor r9d, r9d
    mov eax, SYS_MMAP
    syscall
    mov r12, rax                        ; r12 = base du fichier en mémoire
    SYSCALL SYS_CLOSE, rbx

    cmp dword [r12], 0x1A53454E         ; "NES" puis $1A, lu en little-endian
    jne .err_magic

    movzx eax, byte [r12+4]             ; PRG en unités de 16 Ko
    shl eax, 14
    mov [rel prg_size], eax
    movzx eax, byte [r12+5]             ; CHR en unités de 8 Ko
    shl eax, 13
    mov [rel chr_size], eax

    movzx eax, byte [r12+6]
    mov ecx, eax
    and ecx, 1                          ; bit 0 : 1 = miroir vertical
    mov [rel mirroring], cl
    mov ecx, eax
    shr ecx, 1
    and ecx, 1
    mov [rel has_battery], cl
    movzx ecx, byte [r12+7]
    and ecx, 0xF0
    shr eax, 4
    or eax, ecx
    mov [rel mapper_id], al

    lea rcx, [r12+16]                   ; la PRG commence après l'en-tête
    test byte [r12+6], 4                ; trainer de 512 octets ?
    jz .no_trainer
    add rcx, 512
.no_trainer:
    mov [rel prg_rom], rcx
    mov eax, [rel prg_size]
    add rcx, rax
    mov eax, [rel chr_size]
    test eax, eax
    jnz .has_chr
    lea rcx, [rel chr_ram]              ; pas de CHR-ROM : 8 Ko de CHR-RAM
    mov dword [rel chr_size], 8192
    mov byte [rel chr_is_ram], 1
.has_chr:
    mov [rel chr_rom], rcx

    movzx eax, byte [rel mapper_id]
    cmp al, 0
    je .ok
    cmp al, 1
    je .ok
    cmp al, 2
    je .ok
    cmp al, 4
    je .ok
    lea rdi, [rel msg_mapper]
    jmp die
.ok:
    pop r12
    pop rbx
    ret
.err_open:
    lea rdi, [rel msg_open]
    jmp die
.err_magic:
    lea rdi, [rel msg_magic]
    jmp die

; make_save_path : rdi = chemin ROM -> save_path = chemin + ".sav"
make_save_path:
    lea rdx, [rel save_path]
.copy:
    mov al, [rdi]
    test al, al
    jz .ext
    mov [rdx], al
    inc rdi
    inc rdx
    jmp .copy
.ext:
    lea rsi, [rel sav_ext]
.copy2:
    mov al, [rsi]
    mov [rdx], al
    inc rsi
    inc rdx
    test al, al
    jnz .copy2
    ret

; save_load : recharge la PRG-RAM depuis le .sav s'il existe
save_load:
    cmp byte [rel has_battery], 0
    je .done
    lea rdi, [rel save_path]
    SYSCALL SYS_OPEN, rdi, O_RDONLY, 0
    test rax, rax
    js .done
    push rax
    lea rsi, [rel prg_ram]
    SYSCALL SYS_READ, rax, rsi, 8192
    pop rdi
    SYSCALL SYS_CLOSE, rdi
.done:
    ret

; save_store : écrit la PRG-RAM dans le .sav
save_store:
    cmp byte [rel has_battery], 0
    je .done
    lea rdi, [rel save_path]
    SYSCALL SYS_OPEN, rdi, O_WRONLY|O_CREAT|O_TRUNC, 0o644
    test rax, rax
    js .done
    push rax
    lea rsi, [rel prg_ram]
    SYSCALL SYS_WRITE, rax, rsi, 8192
    pop rdi
    SYSCALL SYS_CLOSE, rdi
.done:
    ret
