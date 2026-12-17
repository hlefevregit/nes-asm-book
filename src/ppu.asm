; ppu.asm — Picture Processing Unit (2C02), rendu par scanline
%include "macros.inc"

extern chr_bank, chr_is_ram, mirroring, mapper_scanline
extern nmi_pending

global ppu_read_reg, ppu_write_reg, ppu_tick, ppu_reset
global ppu_oam, ppu_oam_addr, framebuffer, frame_ready

section .bss
ppu_ctrl:     resb 1            ; $2000
ppu_mask:     resb 1            ; $2001
ppu_status:   resb 1            ; $2002
ppu_oam_addr: resb 1            ; $2003
fine_x:       resb 1            ; x : défilement fin horizontal (3 bits)
write_latch:  resb 1            ; w : premier/second accès à $2005/$2006
read_buffer:  resb 1            ; tampon de lecture de $2007
frame_ready:  resb 1
              alignb 2
vram_v:       resw 1            ; v : adresse VRAM courante (15 bits)
vram_t:       resw 1            ; t : adresse VRAM temporaire
              alignb 4
scanline:     resd 1            ; 0..261
dot:          resd 1            ; 0..340
ppu_oam:      resb 256
vram:         resb 2048         ; 2 Ko de nametables
palette:      resb 32
line_bg:      resb 256          ; index de palette du fond (0 = transparent)
line_spr:     resb 256          ; index de palette des sprites (0 = vide)
line_prio:    resb 256          ; 1 = sprite derrière le fond
              alignb 16
framebuffer:  resd NES_W*NES_H  ; pixels 0x00RRGGBB

section .rodata
; décalage de chaque nametable logique dans les 2 Ko de VRAM, par mode
mirror_lut:
    dw 0x000, 0x000, 0x400, 0x400   ; 0 horizontal
    dw 0x000, 0x400, 0x000, 0x400   ; 1 vertical
    dw 0x000, 0x000, 0x000, 0x000   ; 2 écran unique A
    dw 0x400, 0x400, 0x400, 0x400   ; 3 écran unique B

; palette maîtresse de la NES : 64 couleurs 0xRRGGBB
nes_rgb:
    dd 0x666666,0x002A88,0x1412A7,0x3B00A4,0x5C007E,0x6E0040,0x6C0600,0x561D00
    dd 0x333500,0x0B4800,0x005200,0x004F08,0x00404D,0x000000,0x000000,0x000000
    dd 0xADADAD,0x155FD9,0x4240FF,0x7527FE,0xA01ACC,0xB71E7B,0xB53120,0x994E00
    dd 0x6B6D00,0x388700,0x0C9300,0x008F32,0x007C8D,0x000000,0x000000,0x000000
    dd 0xFFFEFF,0x64B0FF,0x9290FF,0xC676FF,0xF36AFF,0xFE6ECC,0xFE8170,0xEA9E22
    dd 0xBCBE00,0x88D800,0x5CE430,0x45E082,0x48CDDE,0x4F4F4F,0x000000,0x000000
    dd 0xFFFEFF,0xC0DFFF,0xD3D2FF,0xE8C8FF,0xFBC2FF,0xFEC4EA,0xFECCC5,0xF7D8A5
    dd 0xE4E594,0xCFEF96,0xBDF4AB,0xB3F3CC,0xB5EBF2,0xB8B8B8,0x000000,0x000000

section .text

ppu_reset:
    mov dword [rel scanline], 261
    mov dword [rel dot], 0
    ret

; ------------------------------------------------------------------
; mémoire du PPU (bus 14 bits)
; ------------------------------------------------------------------
; nt_offset : edi = adresse $2000-$2FFF -> rax = offset dans vram
nt_offset:
    mov eax, edi
    shr eax, 10
    and eax, 3                  ; quelle nametable logique
    movzx ecx, byte [rel mirroring]
    lea eax, [eax+ecx*4]
    lea rcx, [rel mirror_lut]
    movzx eax, word [rcx+rax*2]
    and edi, 0x3FF
    add eax, edi
    ret

; palette_index : edi -> eax = index 0..31 avec les miroirs $3F10/$14/$18/$1C
palette_index:
    mov eax, edi
    and eax, 0x1F
    cmp eax, 0x10
    jb .ok
    test eax, 3
    jnz .ok
    sub eax, 0x10
.ok:
    ret

; ppu_mem_read : edi = adresse -> eax
ppu_mem_read:
    and edi, 0x3FFF
    cmp edi, 0x2000
    jae .not_chr
    mov ecx, edi
    shr ecx, 10
    lea rax, [rel chr_bank]
    mov rax, [rax+rcx*8]
    and edi, 0x3FF
    movzx eax, byte [rax+rdi]
    ret
.not_chr:
    cmp edi, 0x3F00
    jae .pal
    call nt_offset
    lea rcx, [rel vram]
    movzx eax, byte [rcx+rax]
    ret
.pal:
    call palette_index
    lea rcx, [rel palette]
    movzx eax, byte [rcx+rax]
    ret

; ppu_mem_write : edi = adresse, esi = octet
ppu_mem_write:
    and edi, 0x3FFF
    cmp edi, 0x2000
    jae .not_chr
    cmp byte [rel chr_is_ram], 0
    je .done                    ; on n'écrit pas dans une CHR-ROM
    mov ecx, edi
    shr ecx, 10
    lea rax, [rel chr_bank]
    mov rax, [rax+rcx*8]
    and edi, 0x3FF
    mov [rax+rdi], sil
.done:
    ret
.not_chr:
    cmp edi, 0x3F00
    jae .pal
    call nt_offset
    lea rcx, [rel vram]
    mov [rcx+rax], sil
    ret
.pal:
    call palette_index
    lea rcx, [rel palette]
    and sil, 0x3F
    mov [rcx+rax], sil
    ret

; incrément de v après un accès à $2007 : +1 ou +32
inc_v:
    mov eax, 1
    test byte [rel ppu_ctrl], 0x04
    jz .one
    mov eax, 32
.one:
    add [rel vram_v], ax
    and word [rel vram_v], 0x7FFF
    ret

; ------------------------------------------------------------------
; registres visibles par le CPU
; ------------------------------------------------------------------
; ppu_read_reg : edi = registre 0..7 -> eax
ppu_read_reg:
    cmp edi, 2
    je .status
    cmp edi, 4
    je .oamdata
    cmp edi, 7
    je .data
    xor eax, eax
    ret
.status:
    movzx eax, byte [rel ppu_status]
    and eax, 0xE0
    movzx ecx, byte [rel read_buffer]
    and ecx, 0x1F                       ; bits bas : bus ouvert
    or eax, ecx
    and byte [rel ppu_status], 0x7F     ; la lecture efface le VBlank
    mov byte [rel write_latch], 0
    ret
.oamdata:
    movzx ecx, byte [rel ppu_oam_addr]
    lea rax, [rel ppu_oam]
    movzx eax, byte [rax+rcx]
    ret
.data:
    push rbx
    movzx edi, word [rel vram_v]
    and edi, 0x3FFF
    cmp edi, 0x3F00
    jae .data_pal
    movzx ebx, byte [rel read_buffer]   ; lecture retardée d'un accès
    call ppu_mem_read
    mov [rel read_buffer], al
    mov eax, ebx
    jmp .data_end
.data_pal:                              ; la palette répond tout de suite
    call ppu_mem_read
    mov ebx, eax
    movzx edi, word [rel vram_v]
    sub edi, 0x1000                     ; le tampon voit la nametable dessous
    call ppu_mem_read
    mov [rel read_buffer], al
    mov eax, ebx
.data_end:
    push rax
    call inc_v
    pop rax
    pop rbx
    ret

; ppu_write_reg : edi = registre 0..7, esi = octet
ppu_write_reg:
    lea rax, [rel .table]
    jmp [rax+rdi*8]
.table:
    dq .ctrl, .mask, .nop, .oamaddr, .oamdata, .scroll, .addr, .data
.nop:
    ret
.ctrl:
    mov al, [rel ppu_ctrl]
    mov [rel ppu_ctrl], sil
    ; t : ...GH.. ........ <- d : ......GH
    movzx ecx, sil
    and ecx, 3
    shl ecx, 10
    and word [rel vram_t], 0xF3FF
    or [rel vram_t], cx
    ; activer le NMI pendant le VBlank déclenche un NMI immédiat
    test al, 0x80
    jnz .done
    test sil, 0x80
    jz .done
    test byte [rel ppu_status], 0x80
    jz .done
    mov byte [rel nmi_pending], 1
.done:
    ret
.mask:
    mov [rel ppu_mask], sil
    ret
.oamaddr:
    mov [rel ppu_oam_addr], sil
    ret
.oamdata:
    movzx ecx, byte [rel ppu_oam_addr]
    lea rax, [rel ppu_oam]
    mov [rax+rcx], sil
    inc byte [rel ppu_oam_addr]
    ret
.scroll:
    movzx ecx, sil
    cmp byte [rel write_latch], 0
    jne .scroll2
    ; 1re écriture : t = ....... ...ABCDE (X grossier), x = FGH
    mov eax, ecx
    and eax, 7
    mov [rel fine_x], al
    shr ecx, 3
    and word [rel vram_t], 0xFFE0
    or [rel vram_t], cx
    mov byte [rel write_latch], 1
    ret
.scroll2:
    ; 2e écriture : t = FGH..AB CDE..... (Y fin et Y grossier)
    mov eax, ecx
    and eax, 7
    shl eax, 12
    and ecx, 0xF8
    shl ecx, 2
    or eax, ecx
    and word [rel vram_t], 0x8C1F
    or [rel vram_t], ax
    mov byte [rel write_latch], 0
    ret
.addr:
    movzx ecx, sil
    cmp byte [rel write_latch], 0
    jne .addr2
    and ecx, 0x3F                       ; 1re écriture : octet haut (6 bits)
    shl ecx, 8
    and word [rel vram_t], 0x00FF
    or [rel vram_t], cx
    mov byte [rel write_latch], 1
    ret
.addr2:                                 ; 2e écriture : octet bas, puis v = t
    and word [rel vram_t], 0xFF00
    or [rel vram_t], cx
    mov ax, [rel vram_t]
    mov [rel vram_v], ax
    mov byte [rel write_latch], 0
    ret
.data:
    movzx edi, word [rel vram_v]
    call ppu_mem_write
    jmp inc_v

; ------------------------------------------------------------------
; manipulations de v pendant le rendu (« loopy »)
; ------------------------------------------------------------------
increment_y:
    movzx eax, word [rel vram_v]
    cmp eax, 0x7000
    jae .wrap_fine
    add eax, 0x1000                     ; Y fin + 1
    jmp .store
.wrap_fine:
    and eax, 0x0FFF                     ; Y fin = 0
    mov ecx, eax
    shr ecx, 5
    and ecx, 31                         ; Y grossier
    cmp ecx, 29
    je .flip
    cmp ecx, 31
    je .zero
    add eax, 0x20
    jmp .store
.flip:
    xor eax, 0x0800                     ; nametable verticale suivante
.zero:
    and eax, ~0x03E0
.store:
    mov [rel vram_v], ax
    ret

copy_x:                                 ; v: ....A.. ...BCDEF <- t
    mov ax, [rel vram_t]
    and ax, 0x041F
    and word [rel vram_v], ~0x041F & 0xFFFF
    or [rel vram_v], ax
    ret

copy_y:                                 ; v: GHIA.BC DEF..... <- t
    mov ax, [rel vram_t]
    and ax, 0x7BE0
    and word [rel vram_v], ~0x7BE0 & 0xFFFF
    or [rel vram_v], ax
    ret

; ------------------------------------------------------------------
; ppu_tick : avance d'un point (dot). Le CPU en fait 3 par cycle.
; ------------------------------------------------------------------
ppu_tick:
    mov eax, [rel dot]
    inc eax
    cmp eax, 341
    jb .same_line
    xor eax, eax
    mov ecx, [rel scanline]
    inc ecx
    cmp ecx, 262
    jb .line_ok
    xor ecx, ecx
.line_ok:
    mov [rel scanline], ecx
.same_line:
    mov [rel dot], eax
    mov ecx, [rel scanline]
    test byte [rel ppu_mask], 0x18      ; fond ou sprites affichés ?
    setnz dl

    cmp ecx, 240
    jb .visible
    cmp ecx, 241
    je .vblank_line
    cmp ecx, 261
    je .prerender
    ret

.visible:
    cmp eax, 256
    je .render
    test dl, dl
    jz .ret
    cmp eax, 257
    je copy_x
    cmp eax, 260
    je .mapper
.ret:
    ret
.render:
    push rdx
    mov edi, ecx
    call render_scanline
    pop rdx
    test dl, dl
    jz .ret
    jmp increment_y
.mapper:
    jmp [rel mapper_scanline]

.vblank_line:
    cmp eax, 1
    jne .ret
    or byte [rel ppu_status], 0x80
    mov byte [rel frame_ready], 1
    test byte [rel ppu_ctrl], 0x80
    jz .ret
    mov byte [rel nmi_pending], 1
    ret

.prerender:
    cmp eax, 1
    jne .pre2
    and byte [rel ppu_status], 0x1F     ; efface VBlank, sprite 0, overflow
    ret
.pre2:
    test dl, dl
    jz .ret
    cmp eax, 257
    je copy_x
    cmp eax, 260
    je .mapper
    cmp eax, 280
    jb .ret
    cmp eax, 304
    jbe copy_y
    ret

; ------------------------------------------------------------------
; render_scanline : edi = numéro de ligne (0..239)
; ------------------------------------------------------------------
render_scanline:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    mov r15d, edi                       ; r15 = ligne

    ; on vide les tampons de ligne
    lea rdi, [rel line_bg]
    xor eax, eax
    mov ecx, 256*3/8
    rep stosq                           ; line_bg, line_spr et line_prio sont contigus

    test byte [rel ppu_mask], 0x08
    jz .sprites

    ; ---------- fond ----------
    movzx r12d, word [rel vram_v]       ; copie locale de v
    xor r13d, r13d                      ; numéro de tuile 0..32
.tile:
    ; octet de nametable
    mov edi, r12d
    and edi, 0x0FFF
    or edi, 0x2000
    call ppu_mem_read
    mov ebx, eax                        ; ebx = numéro de tuile
    ; octet d'attribut
    mov edi, r12d
    and edi, 0x0C00
    or edi, 0x23C0
    mov eax, r12d
    shr eax, 4
    and eax, 0x38
    or edi, eax
    mov eax, r12d
    shr eax, 2
    and eax, 7
    or edi, eax
    call ppu_mem_read
    mov ecx, r12d
    shr ecx, 4
    and ecx, 4
    mov edx, r12d
    and edx, 2
    or ecx, edx                         ; décalage 0, 2, 4 ou 6
    shr eax, cl
    and eax, 3
    shl eax, 2
    mov ebp, eax                        ; ebp = bits hauts de palette (x4)
    ; motifs
    movzx edi, byte [rel ppu_ctrl]
    and edi, 0x10
    shl edi, 8                          ; table de motifs $0000 ou $1000
    shl ebx, 4
    or edi, ebx
    mov eax, r12d
    shr eax, 12
    and eax, 7                          ; Y fin
    or edi, eax
    mov ebx, edi
    call ppu_mem_read
    mov r14d, eax                       ; plan bas
    lea edi, [ebx+8]
    call ppu_mem_read
    shl eax, 1                          ; plan haut, aligné sur le bit 1
    ; 8 pixels
    lea rdx, [rel line_bg]
    mov ecx, r13d
    shl ecx, 3
    movzx r8d, byte [rel fine_x]
    sub ecx, r8d                        ; ecx = x écran du 1er pixel
    mov r8d, 7
.pixel:
    mov r9d, r14d
    mov r10d, eax
    push rcx
    mov ecx, r8d
    shr r9d, cl
    shr r10d, cl
    pop rcx
    and r9d, 1
    and r10d, 2
    or r9d, r10d                        ; valeur 0..3
    jz .transparent
    or r9d, ebp
.transparent:
    cmp ecx, 256
    jae .skip                           ; hors écran (inclut les négatifs)
    mov [rdx+rcx], r9b
.skip:
    inc ecx
    dec r8d
    jns .pixel
    ; X grossier + 1 sur la copie locale
    mov eax, r12d
    and eax, 31
    cmp eax, 31
    jne .inc_x
    and r12d, ~31
    xor r12d, 0x0400
    jmp .next_tile
.inc_x:
    inc r12d
.next_tile:
    inc r13d
    cmp r13d, 33
    jb .tile
    test byte [rel ppu_mask], 0x02      ; fond visible dans les 8 px de gauche ?
    jnz .sprites
    mov qword [rel line_bg], 0

    ; ---------- sprites ----------
.sprites:
    test byte [rel ppu_mask], 0x10
    jz .compose
    xor r13d, r13d                      ; index de sprite 0..63
    xor r14d, r14d                      ; sprites trouvés sur la ligne
.sprite:
    lea rbx, [rel ppu_oam]
    lea rbx, [rbx+r13*4]
    movzx eax, byte [rbx]               ; Y (ligne affichée = Y+1)
    mov ecx, r15d
    sub ecx, eax
    dec ecx                             ; ecx = ligne dans le sprite
    mov edx, 8
    test byte [rel ppu_ctrl], 0x20
    jz .h8
    mov edx, 16
.h8:
    cmp ecx, edx
    jae .next_sprite                    ; non signé : couvre aussi < 0
    cmp r14d, 8
    jb .take
    or byte [rel ppu_status], 0x20      ; plus de 8 sprites : overflow
    jmp .compose
.take:
    inc r14d
    movzx eax, byte [rbx+2]             ; attributs
    test eax, 0x80                      ; flip vertical
    jz .no_vflip
    neg ecx
    lea ecx, [ecx+edx-1]
.no_vflip:
    movzx edi, byte [rbx+1]             ; tuile
    cmp edx, 16
    je .tall
    movzx eax, byte [rel ppu_ctrl]
    and eax, 0x08
    shl eax, 9                          ; $0000 ou $1000
    shl edi, 4
    or edi, eax
    jmp .row
.tall:                                  ; sprites 8x16 : table = bit 0 de la tuile
    mov eax, edi
    and eax, 1
    shl eax, 12
    and edi, 0xFE
    cmp ecx, 8
    jb .top_half
    inc edi
    sub ecx, 8
.top_half:
    shl edi, 4
    or edi, eax
.row:
    add edi, ecx
    mov ebp, edi
    call ppu_mem_read
    mov r12d, eax                       ; plan bas
    lea edi, [ebp+8]
    call ppu_mem_read
    shl eax, 8
    or r12d, eax                        ; r12 = plan haut:plan bas
    movzx ebp, byte [rbx+2]             ; attributs
    movzx r8d, byte [rbx+3]             ; X
    xor r9d, r9d                        ; colonne 0..7
.spx:
    mov ecx, 7
    sub ecx, r9d
    test ebp, 0x40                      ; flip horizontal
    jz .no_hflip
    mov ecx, r9d
.no_hflip:
    mov eax, r12d
    shr eax, cl
    mov edx, eax
    and eax, 1
    shr edx, 7
    and edx, 2
    or eax, edx                         ; valeur 0..3
    jz .spx_next
    lea edx, [r8d+r9d]
    cmp edx, 256
    jae .spx_next
    cmp edx, 8
    jae .spx_visible
    test byte [rel ppu_mask], 0x04      ; sprites dans les 8 px de gauche ?
    jz .spx_next
.spx_visible:
    lea rdi, [rel line_spr]
    cmp byte [rdi+rdx], 0
    jne .spx_next                       ; un sprite d'index plus bas est déjà là
    ; sprite 0 hit
    test r13d, r13d
    jnz .no_hit
    lea rsi, [rel line_bg]
    cmp byte [rsi+rdx], 0
    je .no_hit
    cmp edx, 255
    je .no_hit
    or byte [rel ppu_status], 0x40
.no_hit:
    mov ecx, ebp
    and ecx, 3
    shl ecx, 2
    or eax, ecx
    or eax, 0x10                        ; palettes de sprites : $3F10-$3F1F
    mov [rdi+rdx], al
    mov eax, ebp
    shr eax, 5
    and eax, 1
    lea rdi, [rel line_prio]
    mov [rdi+rdx], al
.spx_next:
    inc r9d
    cmp r9d, 8
    jb .spx
.next_sprite:
    inc r13d
    cmp r13d, 64
    jb .sprite

    ; ---------- composition ----------
.compose:
    mov eax, r15d
    shl eax, 8
    lea rdi, [rel framebuffer]
    lea rdi, [rdi+rax*4]
    lea rsi, [rel palette]
    lea r8, [rel nes_rgb]
    lea r9, [rel line_bg]
    lea r10, [rel line_spr]
    lea r11, [rel line_prio]
    xor ecx, ecx
.compose_px:
    movzx eax, byte [r9+rcx]            ; fond
    movzx edx, byte [r10+rcx]           ; sprite
    test edx, edx
    jz .use_bg
    test eax, eax
    jz .use_spr
    cmp byte [r11+rcx], 0
    jne .use_bg
.use_spr:
    mov eax, edx
.use_bg:
    movzx eax, byte [rsi+rax]           ; index 0 -> couleur universelle $3F00
    test byte [rel ppu_mask], 0x01
    jz .color
    and eax, 0x30                       ; niveaux de gris
.color:
    and eax, 0x3F
    mov eax, [r8+rax*4]
    mov [rdi+rcx*4], eax
    inc ecx
    cmp ecx, 256
    jb .compose_px

    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret
