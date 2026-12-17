; x11.asm — client X11 minimal, sans Xlib : on parle le protocole à la main
%include "macros.inc"

extern framebuffer, ctrl_state, getenv, die

global x11_init, x11_present, x11_poll, quit_requested

%define STRIP_ROWS 80                   ; lignes de fenêtre par requête PutImage
%define STRIP_BYTES (WIN_W*STRIP_ROWS*4)

section .bss
x11_fd:        resq 1
sockaddr:      resb 110                 ; struct sockaddr_un
display_num:   resb 8                   ; "0", "1", ... (texte)
display_len:   resd 1
auth_data:     resb 16
auth_len:      resd 1
resource_base: resd 1
root_window:   resd 1
window_id:     resd 1
gc_id:         resd 1
quit_requested: resb 1
               alignb 8
req:           resb 64                  ; petites requêtes
xauth_path:    resb 4096
evbuf:         resb 4096
evlen:         resd 1
               alignb 16
bigbuf:        resb 65536               ; réponse de setup / fichier .Xauthority
image:         resb 24 + STRIP_BYTES    ; en-tête PutImage + pixels

section .rodata
env_display: db "DISPLAY", 0
env_xauth:   db "XAUTHORITY", 0
env_home:    db "HOME", 0
xauth_name:  db "/.Xauthority", 0
sock_prefix: db "/tmp/.X11-unix/X", 0
cookie_name: db "MIT-MAGIC-COOKIE-1"
msg_socket:  db "connexion au serveur X impossible", 10, 0
msg_setup:   db "le serveur X a refuse la connexion", 10, 0
title:       db "NES x86-64"
title_len    equ $ - title

; touche X11 (keycode evdev+8) -> bit de manette
keymap:
    db 53, 0x01     ; X      -> A
    db 52, 0x02     ; Z      -> B
    db 62, 0x04     ; Maj D. -> Select
    db 36, 0x08     ; Entrée -> Start
    db 111, 0x10    ; Haut
    db 116, 0x20    ; Bas
    db 113, 0x40    ; Gauche
    db 114, 0x80    ; Droite
    db 0, 0

section .text

; x11_send : rsi = tampon, rdx = longueur (gère les écritures partielles)
x11_send:
    push rbx
    push r12
    mov rbx, rsi
    mov r12, rdx
.loop:
    test r12, r12
    jz .done
    SYSCALL SYS_WRITE, [rel x11_fd], rbx, r12
    test rax, rax
    js .done
    add rbx, rax
    sub r12, rax
    jmp .loop
.done:
    pop r12
    pop rbx
    ret

; x11_recv_exact : rsi = tampon, rdx = longueur
x11_recv_exact:
    push rbx
    push r12
    mov rbx, rsi
    mov r12, rdx
.loop:
    test r12, r12
    jz .done
    SYSCALL SYS_READ, [rel x11_fd], rbx, r12
    test rax, rax
    jle .fail
    add rbx, rax
    sub r12, rax
    jmp .loop
.fail:
    lea rdi, [rel msg_setup]
    jmp die
.done:
    pop r12
    pop rbx
    ret

; ------------------------------------------------------------------
; parse_display : DISPLAY=":1.0" -> display_num = "1"
; ------------------------------------------------------------------
parse_display:
    lea rdi, [rel env_display]
    call getenv
    lea rdx, [rel display_num]
    test rax, rax
    jz .default
.find_colon:
    mov cl, [rax]
    test cl, cl
    jz .default
    inc rax
    cmp cl, ':'
    jne .find_colon
    xor ecx, ecx
.digits:
    mov r8b, [rax+rcx]
    cmp r8b, '0'
    jb .end
    cmp r8b, '9'
    ja .end
    mov [rdx+rcx], r8b
    inc ecx
    cmp ecx, 7
    jb .digits
.end:
    test ecx, ecx
    jz .default
    mov [rel display_len], ecx
    ret
.default:
    mov byte [rdx], '0'
    mov dword [rel display_len], 1
    ret

; ------------------------------------------------------------------
; load_cookie : cherche MIT-MAGIC-COOKIE-1 pour notre écran dans .Xauthority
; ------------------------------------------------------------------
; lit un entier 16 bits big-endian en [rsi] -> eax, rsi += 2
%macro BE16 0
    movzx eax, word [rsi]
    xchg al, ah
    add rsi, 2
%endmacro

load_cookie:
    push rbx
    push r12
    push r13
    mov dword [rel auth_len], 0
    lea rdi, [rel env_xauth]
    call getenv
    test rax, rax
    jnz .open
    lea rdi, [rel env_home]             ; sinon $HOME/.Xauthority
    call getenv
    test rax, rax
    jz .out
    lea rdi, [rel xauth_path]
    mov rsi, rax
.cp_home:
    mov cl, [rsi]
    test cl, cl
    jz .cp_name
    mov [rdi], cl
    inc rsi
    inc rdi
    jmp .cp_home
.cp_name:
    lea rsi, [rel xauth_name]
.cp2:
    mov cl, [rsi]
    mov [rdi], cl
    inc rsi
    inc rdi
    test cl, cl
    jnz .cp2
    lea rax, [rel xauth_path]
.open:
    SYSCALL SYS_OPEN, rax, O_RDONLY, 0
    test rax, rax
    js .out
    mov rbx, rax
    lea rsi, [rel bigbuf]
    SYSCALL SYS_READ, rbx, rsi, 65536
    mov r12, rax                        ; taille lue
    SYSCALL SYS_CLOSE, rbx
    test r12, r12
    jle .out
    lea rsi, [rel bigbuf]
    lea r13, [rsi+r12]                  ; fin du fichier
.entry:
    lea rax, [rsi+2]
    cmp rax, r13
    ja .out
    add rsi, 2                          ; famille (ignorée)
    BE16                                ; adresse
    add rsi, rax
    BE16                                ; numéro d'écran
    mov rbx, rsi                        ; rbx = numéro, eax = sa longueur
    mov r12d, eax
    add rsi, rax
    BE16                                ; nom de l'auth
    mov r8, rsi
    mov r9d, eax
    add rsi, rax
    BE16                                ; données
    mov r10, rsi
    mov r11d, eax
    add rsi, rax
    cmp rsi, r13
    ja .out
    ; le nom doit être MIT-MAGIC-COOKIE-1 et la donnée faire 16 octets
    cmp r9d, 18
    jne .entry
    cmp r11d, 16
    jne .entry
    push rsi
    mov rsi, r8
    lea rdi, [rel cookie_name]
    mov ecx, 18
    repe cmpsb
    pop rsi
    jne .entry
    ; le numéro d'écran doit correspondre (ou être vide)
    test r12d, r12d
    jz .take
    cmp r12d, [rel display_len]
    jne .entry
    push rsi
    mov rsi, rbx
    lea rdi, [rel display_num]
    mov ecx, r12d
    repe cmpsb
    pop rsi
    jne .entry
.take:
    mov rax, [r10]
    mov [rel auth_data], rax
    mov rax, [r10+8]
    mov [rel auth_data+8], rax
    mov dword [rel auth_len], 16
.out:
    pop r13
    pop r12
    pop rbx
    ret

; ------------------------------------------------------------------
; x11_init : connexion, handshake, création de la fenêtre
; ------------------------------------------------------------------
x11_init:
    push rbx
    push r12
    call parse_display
    call load_cookie

    ; sockaddr_un { AF_UNIX, "/tmp/.X11-unix/X<n>" }
    lea rdi, [rel sockaddr]
    mov word [rdi], 1
    add rdi, 2
    lea rsi, [rel sock_prefix]
.cp:
    mov al, [rsi]
    test al, al
    jz .cp_num
    mov [rdi], al
    inc rsi
    inc rdi
    jmp .cp
.cp_num:
    lea rsi, [rel display_num]
    mov ecx, [rel display_len]
    rep movsb

    SYSCALL SYS_SOCKET, 1, 1, 0         ; AF_UNIX, SOCK_STREAM
    test rax, rax
    js .no_server
    mov [rel x11_fd], rax
    lea rsi, [rel sockaddr]
    SYSCALL SYS_CONNECT, [rel x11_fd], rsi, 110
    test rax, rax
    js .no_server

    ; ---- requête d'ouverture de connexion ----
    lea rdi, [rel req]
    mov byte [rdi], 'l'                 ; little-endian
    mov byte [rdi+1], 0
    mov word [rdi+2], 11                ; protocole 11.0
    mov word [rdi+4], 0
    mov word [rdi+10], 0
    mov ebx, 12                         ; taille de la requête
    cmp dword [rel auth_len], 16
    jne .no_auth
    mov word [rdi+6], 18                ; longueur du nom
    mov word [rdi+8], 16                ; longueur des données
    lea rsi, [rel cookie_name]
    lea rdi, [rdi+12]
    mov ecx, 18
    rep movsb
    mov word [rdi], 0                   ; padding jusqu'à 20
    add rdi, 2
    lea rsi, [rel auth_data]
    mov ecx, 16
    rep movsb
    mov ebx, 12 + 20 + 16
    jmp .send_setup
.no_auth:
    mov dword [rdi+6], 0
.send_setup:
    lea rsi, [rel req]
    mov edx, ebx
    call x11_send

    ; ---- réponse : 8 octets puis length*4 octets ----
    lea rsi, [rel bigbuf]
    mov edx, 8
    call x11_recv_exact
    cmp byte [rel bigbuf], 1
    jne .refused
    movzx edx, word [rel bigbuf+6]
    shl edx, 2
    lea rsi, [rel bigbuf+8]
    call x11_recv_exact

    lea rbx, [rel bigbuf]
    mov eax, [rbx+12]
    mov [rel resource_base], eax
    ; écran 0 = après le vendor (paddé à 4) et les formats (8 octets chacun)
    movzx eax, word [rbx+24]            ; longueur du vendor
    add eax, 3
    and eax, ~3
    movzx ecx, byte [rbx+29]            ; nombre de formats
    lea eax, [eax+ecx*8+40]
    mov ecx, [rbx+rax]                  ; fenêtre racine
    mov [rel root_window], ecx

    mov eax, [rel resource_base]
    lea ecx, [eax+1]
    mov [rel window_id], ecx
    lea ecx, [eax+2]
    mov [rel gc_id], ecx

    ; ---- CreateWindow (opcode 1) ----
    lea rdi, [rel req]
    mov byte [rdi], 1
    mov byte [rdi+1], 0                 ; profondeur = celle du parent
    mov word [rdi+2], 10                ; longueur en mots de 4 octets
    mov eax, [rel window_id]
    mov [rdi+4], eax
    mov eax, [rel root_window]
    mov [rdi+8], eax
    mov dword [rdi+12], 0               ; x, y
    mov word [rdi+16], WIN_W
    mov word [rdi+18], WIN_H
    mov word [rdi+20], 0                ; bordure
    mov word [rdi+22], 1                ; InputOutput
    mov dword [rdi+24], 0               ; visual = celui du parent
    mov dword [rdi+28], 0x802           ; masque : BackPixel | EventMask
    mov dword [rdi+32], 0               ; fond noir
    mov dword [rdi+36], 0x3             ; KeyPress | KeyRelease
    lea rsi, [rel req]
    mov edx, 40
    call x11_send

    ; ---- ChangeProperty WM_NAME (opcode 18) ----
    lea rdi, [rel req]
    mov byte [rdi], 18
    mov byte [rdi+1], 0                 ; Replace
    mov word [rdi+2], 6 + (title_len+3)/4
    mov eax, [rel window_id]
    mov [rdi+4], eax
    mov dword [rdi+8], 39               ; atome WM_NAME
    mov dword [rdi+12], 31              ; atome STRING
    mov dword [rdi+16], 8               ; format 8 bits + padding
    mov dword [rdi+20], title_len
    lea rsi, [rel title]
    lea rdi, [rdi+24]
    mov ecx, title_len
    rep movsb
    lea rsi, [rel req]
    mov edx, 24 + ((title_len+3) & ~3)
    call x11_send

    ; ---- CreateGC (opcode 55) ----
    lea rdi, [rel req]
    mov byte [rdi], 55
    mov byte [rdi+1], 0
    mov word [rdi+2], 4
    mov eax, [rel gc_id]
    mov [rdi+4], eax
    mov eax, [rel window_id]
    mov [rdi+8], eax
    mov dword [rdi+12], 0               ; aucune valeur
    lea rsi, [rel req]
    mov edx, 16
    call x11_send

    ; ---- MapWindow (opcode 8) ----
    lea rdi, [rel req]
    mov byte [rdi], 8
    mov byte [rdi+1], 0
    mov word [rdi+2], 2
    mov eax, [rel window_id]
    mov [rdi+4], eax
    lea rsi, [rel req]
    mov edx, 8
    call x11_send

    pop r12
    pop rbx
    ret
.no_server:
    lea rdi, [rel msg_socket]
    jmp die
.refused:
    lea rdi, [rel msg_setup]
    jmp die

; ------------------------------------------------------------------
; x11_present : agrandit le framebuffer x SCALE et l'envoie par bandes
; ------------------------------------------------------------------
x11_present:
    push rbx
    push r12
    push r13
    xor r12d, r12d                      ; ligne de fenêtre de début de bande
.strip:
    lea rdi, [rel image]
    mov byte [rdi], 72                  ; PutImage
    mov byte [rdi+1], 2                 ; ZPixmap
    mov word [rdi+2], 6 + STRIP_BYTES/4
    mov eax, [rel window_id]
    mov [rdi+4], eax
    mov eax, [rel gc_id]
    mov [rdi+8], eax
    mov word [rdi+12], WIN_W
    mov word [rdi+14], STRIP_ROWS
    mov word [rdi+16], 0                ; x destination
    mov [rdi+18], r12w                  ; y destination
    mov byte [rdi+20], 0                ; left-pad
    mov byte [rdi+21], 24               ; profondeur
    mov word [rdi+22], 0
    add rdi, 24
    xor r13d, r13d                      ; ligne dans la bande
.row:
    lea eax, [r12d+r13d]
    xor edx, edx
    mov ecx, SCALE
    div ecx                             ; eax = ligne NES source
    shl eax, 10                         ; x 256 pixels x 4 octets
    lea rsi, [rel framebuffer]
    add rsi, rax
    mov ebx, NES_W
.px:
    lodsd
    mov ecx, SCALE
    rep stosd                           ; chaque pixel répété SCALE fois
    dec ebx
    jnz .px
    inc r13d
    cmp r13d, STRIP_ROWS
    jb .row
    lea rsi, [rel image]
    mov edx, 24 + STRIP_BYTES
    call x11_send
    add r12d, STRIP_ROWS
    cmp r12d, WIN_H
    jb .strip
    pop r13
    pop r12
    pop rbx
    ret

; ------------------------------------------------------------------
; x11_poll : lit les événements en attente sans bloquer
; ------------------------------------------------------------------
x11_poll:
    push rbx
.read:
    mov ecx, [rel evlen]
    lea rsi, [rel evbuf]
    add rsi, rcx
    mov edx, 4096
    sub edx, ecx
    xor r8d, r8d
    xor r9d, r9d
    SYSCALL SYS_RECVFROM, [rel x11_fd], rsi, rdx, MSG_DONTWAIT
    test rax, rax
    jz .closed                          ; 0 = le serveur a fermé
    js .process                         ; EAGAIN : plus rien à lire
    add [rel evlen], eax
    jmp .read
.closed:
    mov byte [rel quit_requested], 1
.process:
    xor ebx, ebx                        ; position dans evbuf
.event:
    mov eax, [rel evlen]
    sub eax, ebx
    cmp eax, 32
    jb .compact
    lea rsi, [rel evbuf]
    add rsi, rbx
    movzx eax, byte [rsi]
    and eax, 0x7F
    movzx ecx, byte [rsi+1]             ; keycode
    cmp eax, 2
    je .press
    cmp eax, 3
    je .release
    jmp .next
.press:
    cmp ecx, 9                          ; Échap
    jne .press_map
    mov byte [rel quit_requested], 1
    jmp .next
.press_map:
    call key_to_bit
    or [rel ctrl_state], al
    jmp .next
.release:
    call key_to_bit
    not al
    and [rel ctrl_state], al
.next:
    add ebx, 32
    jmp .event
.compact:                               ; garde un événement incomplet
    lea rdi, [rel evbuf]
    lea rsi, [rdi+rbx]
    mov ecx, [rel evlen]
    sub ecx, ebx
    mov [rel evlen], ecx
    rep movsb
    pop rbx
    ret

; key_to_bit : ecx = keycode -> al = bit de manette (0 si inconnu)
key_to_bit:
    lea rdx, [rel keymap]
.loop:
    mov al, [rdx]
    test al, al
    jz .none
    cmp al, cl
    je .found
    add rdx, 2
    jmp .loop
.found:
    mov al, [rdx+1]
    ret
.none:
    xor eax, eax
    ret
