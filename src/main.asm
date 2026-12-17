; main.asm — point d'entrée, boucle principale, timing, mode nestest
%include "macros.inc"

extern cpu_init, cpu_reset, cpu_step
extern cpu_a, cpu_x, cpu_y, cpu_sp, cpu_p, cpu_pc, cpu_cycles
extern rom_load, save_load, save_store, mapper_init
extern ppu_tick, ppu_reset, frame_ready
extern apu_init, apu_tick, audio_buf, audio_len
extern x11_init, x11_present, x11_poll, quit_requested

global _start, getenv, die, print_str

%define FRAME_NS 16639267               ; 1 / 60,0988 Hz

section .bss
envp:        resq 1
audio_on:    resb 1
             alignb 8
next_frame:  resq 2                     ; struct timespec
statbuf:     resb 144
line:        resb 64

section .rodata
usage:     db "usage : nes [--nestest] fichier.nes", 10, 0
opt_test:  db "--nestest", 0
hexdigits: db "0123456789ABCDEF"

; PUT "texte" : copie une chaîne littérale à [rdi] et avance rdi
%macro PUT 1
    %strlen %%n %1
    %assign %%i 1
    %rep %%n
        %substr %%c %1 %%i
        mov byte [rdi], %%c
        inc rdi
        %assign %%i %%i+1
    %endrep
%endmacro

section .text

_start:
    mov rax, [rsp]                      ; argc
    lea rbx, [rsp+8]                    ; argv
    lea rcx, [rbx+rax*8+8]              ; envp = après argv et son NULL
    mov [rel envp], rcx
    cmp rax, 2
    jb .usage
    mov rdi, [rbx+8]                    ; argv[1]
    lea rsi, [rel opt_test]
    call streq
    test eax, eax
    jz .normal
    cmp qword [rsp], 3
    jb .usage
    mov rdi, [rbx+16]
    call rom_load
    call mapper_init
    call cpu_init
    jmp run_nestest
.normal:
    mov rdi, [rbx+8]
    call rom_load
    call mapper_init
    call save_load
    call cpu_init
    call apu_init
    call ppu_reset
    call cpu_reset
    call x11_init
    call audio_setup
    call clock_start
    jmp main_loop
.usage:
    lea rdi, [rel usage]
    jmp die

; ------------------------------------------------------------------
; boucle principale : une itération = une image
; ------------------------------------------------------------------
main_loop:
    mov byte [rel frame_ready], 0
.run:
    call cpu_step                       ; eax = cycles CPU
    mov ebx, eax
    lea r12d, [eax+eax*2]               ; 3 points PPU par cycle CPU
.ppu:
    call ppu_tick
    dec r12d
    jnz .ppu
.apu:
    call apu_tick
    dec ebx
    jnz .apu
    cmp byte [rel frame_ready], 0
    je .run

    call x11_present
    call x11_poll
    call audio_flush
    call frame_wait
    cmp byte [rel quit_requested], 0
    je main_loop
    call save_store
    SYSCALL SYS_EXIT_GROUP, 0

; ------------------------------------------------------------------
; son : actif seulement si stdout est un pipe (nes jeu.nes | aplay ...)
; ------------------------------------------------------------------
audio_setup:
    lea rsi, [rel statbuf]
    SYSCALL SYS_FSTAT, 1, rsi
    mov eax, [rel statbuf+24]           ; st_mode
    and eax, S_IFMT
    cmp eax, S_IFIFO
    jne .off
    mov byte [rel audio_on], 1
    SYSCALL SYS_FCNTL, 1, F_SETPIPE_SZ, 8192   ; petite latence
.off:
    ret

audio_flush:
    mov edx, [rel audio_len]
    mov dword [rel audio_len], 0
    cmp byte [rel audio_on], 0
    je .done
    shl edx, 1                          ; échantillons 16 bits
    lea rsi, [rel audio_buf]
    SYSCALL SYS_WRITE, 1, rsi, rdx      ; bloquant : c'est notre horloge
.done:
    ret

; ------------------------------------------------------------------
; timing sans son : une image toutes les FRAME_NS nanosecondes
; ------------------------------------------------------------------
clock_start:
    lea rsi, [rel next_frame]
    SYSCALL SYS_CLOCK_GETTIME, CLOCK_MONOTONIC, rsi
    ret

frame_wait:
    cmp byte [rel audio_on], 0
    jne .done                           ; le pipe audio cadence déjà
    mov rax, [rel next_frame+8]
    add rax, FRAME_NS
    cmp rax, 1000000000
    jb .no_carry
    sub rax, 1000000000
    inc qword [rel next_frame]
.no_carry:
    mov [rel next_frame+8], rax
    lea rdx, [rel next_frame]
    SYSCALL SYS_CLOCK_NANOSLEEP, CLOCK_MONOTONIC, TIMER_ABSTIME, rdx, 0
.done:
    ret

; ------------------------------------------------------------------
; mode nestest : PC=$C000, trace au format "PC A X Y P SP CYC"
; ------------------------------------------------------------------
run_nestest:
    mov word [rel cpu_pc], 0xC000
    mov byte [rel cpu_sp], 0xFD
    mov byte [rel cpu_p], 0x24
    mov qword [rel cpu_cycles], 7
    mov r12d, 8991                      ; nombre de lignes du log de référence
.loop:
    lea rdi, [rel line]
    movzx eax, word [rel cpu_pc]
    mov ecx, 4
    call put_hex
    PUT " A:"
    movzx eax, byte [rel cpu_a]
    call put_hex2
    PUT " X:"
    movzx eax, byte [rel cpu_x]
    call put_hex2
    PUT " Y:"
    movzx eax, byte [rel cpu_y]
    call put_hex2
    PUT " P:"
    movzx eax, byte [rel cpu_p]
    call put_hex2
    PUT " SP:"
    movzx eax, byte [rel cpu_sp]
    call put_hex2
    PUT " CYC:"
    mov rax, [rel cpu_cycles]
    call put_dec
    mov al, 10
    stosb
    lea rsi, [rel line]
    mov rdx, rdi
    sub rdx, rsi
    SYSCALL SYS_WRITE, 1, rsi, rdx
    call cpu_step
    dec r12d
    jnz .loop
    SYSCALL SYS_EXIT_GROUP, 0

put_hex2:
    mov ecx, 2
; put_hex : eax = valeur, ecx = nombre de chiffres, rdi = destination
; (avance rdi après les chiffres)
put_hex:
    lea rsi, [rel hexdigits]
    add rdi, rcx
    mov rdx, rdi
.digit:
    dec rdx
    mov r8d, eax
    and r8d, 15
    mov r8b, [rsi+r8]
    mov [rdx], r8b
    shr eax, 4
    dec ecx
    jnz .digit
    ret

; put_dec : rax = valeur, rdi = destination (avance rdi)
put_dec:
    sub rsp, 24
    mov rsi, rsp
    add rsi, 24
    mov ecx, 10
.div:
    xor edx, edx
    div rcx
    add dl, '0'
    dec rsi
    mov [rsi], dl
    test rax, rax
    jnz .div
.copy:
    lea rax, [rsp+24]
    cmp rsi, rax
    jae .done
    movsb
    jmp .copy
.done:
    add rsp, 24
    ret

; ------------------------------------------------------------------
; utilitaires
; ------------------------------------------------------------------
; streq : rdi, rsi = chaînes -> eax = 1 si égales
streq:
    mov al, [rdi]
    cmp al, [rsi]
    jne .no
    test al, al
    jz .yes
    inc rdi
    inc rsi
    jmp streq
.yes:
    mov eax, 1
    ret
.no:
    xor eax, eax
    ret

; getenv : rdi = nom -> rax = pointeur vers la valeur ou 0
getenv:
    mov r8, [rel envp]
.var:
    mov rsi, [r8]
    test rsi, rsi
    jz .none
    mov rdx, rdi
.cmp:
    mov al, [rdx]
    test al, al
    jz .end_name
    cmp al, [rsi]
    jne .next
    inc rdx
    inc rsi
    jmp .cmp
.end_name:
    cmp byte [rsi], '='
    jne .next
    lea rax, [rsi+1]
    ret
.next:
    add r8, 8
    jmp .var
.none:
    xor eax, eax
    ret

; print_str : rdi = chaîne terminée par 0, sur stderr
print_str:
    mov rsi, rdi
    xor edx, edx
.len:
    cmp byte [rsi+rdx], 0
    je .write
    inc edx
    jmp .len
.write:
    SYSCALL SYS_WRITE, 2, rsi, rdx
    ret

; die : affiche le message et quitte avec le code 1
die:
    call print_str
    SYSCALL SYS_EXIT_GROUP, 1
