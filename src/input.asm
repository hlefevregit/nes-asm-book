; input.asm — manettes standard ($4016/$4017)
%include "macros.inc"

global ctrl_read, ctrl_write, ctrl_state

section .bss
ctrl_state: resb 2      ; boutons enfoncés en ce moment (bit 0 = A ... bit 7 = Droite)
ctrl_shift: resb 2      ; registres à décalage lus par le jeu
ctrl_strobe: resb 1

section .text

; ctrl_write : esi = octet écrit en $4016
ctrl_write:
    mov eax, esi
    and eax, 1
    mov [rel ctrl_strobe], al
    jz .done
    mov ax, [rel ctrl_state]            ; strobe à 1 : on recharge en continu
    mov [rel ctrl_shift], ax
.done:
    ret

; ctrl_read : edi = manette (0 ou 1) -> eax
ctrl_read:
    lea rcx, [rel ctrl_shift]
    cmp byte [rel ctrl_strobe], 0
    je .shift
    lea rcx, [rel ctrl_state]
    movzx eax, byte [rcx+rdi]
    and eax, 1                          ; strobe actif : toujours le bouton A
    or eax, 0x40
    ret
.shift:
    movzx eax, byte [rcx+rdi]
    mov edx, eax
    shr edx, 1
    or edx, 0x80                        ; après 8 lectures on lit des 1
    mov [rcx+rdi], dl
    and eax, 1
    or eax, 0x40                        ; bits hauts : bus ouvert ($40)
    ret
