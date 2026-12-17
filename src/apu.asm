; apu.asm — Audio Processing Unit : 2 pulses, triangle, bruit, DMC
%include "macros.inc"

extern irq_line, cpu_read, cpu_stall

global apu_init, apu_tick, apu_write, apu_read_status
global audio_buf, audio_len

%define CPU_HZ      1789773
%define SAMPLE_RATE 44100

struc PULSE
    .enabled:   resb 1
    .duty:      resb 1
    .duty_pos:  resb 1
    .length:    resb 1
    .halt:      resb 1          ; arrêt du compteur de longueur = boucle d'enveloppe
    .const_vol: resb 1
    .vol:       resb 1          ; volume constant ou période d'enveloppe
    .env_start: resb 1
    .env_div:   resb 1
    .env_decay: resb 1
    .sw_en:     resb 1
    .sw_period: resb 1
    .sw_neg:    resb 1
    .sw_shift:  resb 1
    .sw_reload: resb 1
    .sw_div:    resb 1
    .ones:      resb 1          ; 1 pour le pulse 1 (complément à un), 0 sinon
    .pad:       resb 1
    .period:    resw 1
    .timer:     resw 1
endstruc

section .bss
pulse1:     resb PULSE_size
pulse2:     resb PULSE_size
; triangle
tri_enabled: resb 1
tri_length:  resb 1
tri_control: resb 1
tri_lin_val: resb 1
tri_lin:     resb 1
tri_lin_rel: resb 1
tri_pos:     resb 1
             alignb 2
tri_period:  resw 1
tri_timer:   resw 1
; bruit
noi_enabled: resb 1
noi_length:  resb 1
noi_halt:    resb 1
noi_const:   resb 1
noi_vol:     resb 1
noi_start:   resb 1
noi_div:     resb 1
noi_decay:   resb 1
noi_mode:    resb 1
             alignb 2
noi_period:  resw 1
noi_timer:   resw 1
noi_shift:   resw 1
; DMC
dmc_irq_en:  resb 1
dmc_loop:    resb 1
dmc_output:  resb 1
dmc_shift:   resb 1
dmc_bits:    resb 1
dmc_silence: resb 1
dmc_buffer:  resb 1
dmc_empty:   resb 1
             alignb 2
dmc_rate:    resw 1
dmc_timer:   resw 1
dmc_addr:    resw 1
dmc_cur:     resw 1
dmc_len:     resw 1
dmc_left:    resw 1
; frame counter
fc_mode:     resb 1
fc_inhibit:  resb 1
apu_odd:     resb 1
             alignb 4
fc_cycle:    resd 1
sample_acc:  resd 1
hp_x:        resd 1             ; filtre passe-haut : entrée précédente
hp_y:        resd 1             ; sortie précédente
audio_len:   resd 1
pulse_mix:   resw 31            ; tables de mixage non linéaire (int16)
tnd_mix:     resw 203
audio_buf:   resw 4096

section .rodata
length_table:
    db 10,254,20,2,40,4,80,6,160,8,60,10,14,12,26,14
    db 12,16,24,18,48,20,96,22,192,24,72,26,16,28,32,30
duty_table:
    db 0,1,0,0,0,0,0,0
    db 0,1,1,0,0,0,0,0
    db 0,1,1,1,1,0,0,0
    db 1,0,0,1,1,1,1,1
tri_table:
    db 15,14,13,12,11,10,9,8,7,6,5,4,3,2,1,0
    db 0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15
noise_periods:
    dw 4,8,16,32,64,96,128,160,202,254,380,508,762,1016,2034,4068
dmc_rates:
    dw 428,380,340,320,286,254,226,214,190,160,142,128,106,84,72,54
f_95_52:  dd 95.52
f_8128:   dd 8128.0
f_163_67: dd 163.67
f_24329:  dd 24329.0
f_100:    dd 100.0
f_scale:  dd 30000.0

section .text

; ------------------------------------------------------------------
; apu_init : tables de mixage, état initial
; ------------------------------------------------------------------
apu_init:
    mov word [rel noi_shift], 1
    mov byte [rel pulse1+PULSE.ones], 1
    mov byte [rel dmc_empty], 1
    mov byte [rel dmc_bits], 8
    mov word [rel dmc_rate], 428
    ; pulse_mix[n] = 95.52 / (8128/n + 100), n = 1..30
    lea rdi, [rel pulse_mix]
    mov word [rdi], 0
    mov ecx, 1
.pulse:
    cvtsi2ss xmm1, ecx
    movss xmm0, [rel f_8128]
    divss xmm0, xmm1
    addss xmm0, [rel f_100]
    movss xmm1, [rel f_95_52]
    divss xmm1, xmm0
    mulss xmm1, [rel f_scale]
    cvtss2si eax, xmm1
    mov [rdi+rcx*2], ax
    inc ecx
    cmp ecx, 31
    jb .pulse
    ; tnd_mix[n] = 163.67 / (24329/n + 100), n = 1..202
    lea rdi, [rel tnd_mix]
    mov word [rdi], 0
    mov ecx, 1
.tnd:
    cvtsi2ss xmm1, ecx
    movss xmm0, [rel f_24329]
    divss xmm0, xmm1
    addss xmm0, [rel f_100]
    movss xmm1, [rel f_163_67]
    divss xmm1, xmm0
    mulss xmm1, [rel f_scale]
    cvtss2si eax, xmm1
    mov [rdi+rcx*2], ax
    inc ecx
    cmp ecx, 203
    jb .tnd
    ret

; ------------------------------------------------------------------
; écritures $4000-$4017
; ------------------------------------------------------------------
; apu_write : edi = adresse, esi = octet
apu_write:
    cmp edi, 0x4008
    jb .pulse
    cmp edi, 0x400C
    jb .triangle
    cmp edi, 0x4010
    jb .noise
    cmp edi, 0x4014
    jb .dmc
    cmp edi, 0x4015
    je .status
    cmp edi, 0x4017
    je .frame
    ret

.pulse:
    lea rdx, [rel pulse1]
    cmp edi, 0x4004
    jb .p
    lea rdx, [rel pulse2]
.p:
    and edi, 3
    jz .p0
    cmp edi, 2
    jb .p1
    je .p2
    ; registre 3 : bits hauts de période + longueur
    mov eax, esi
    and eax, 7
    shl eax, 8
    mov cx, [rdx+PULSE.period]
    and cx, 0x00FF
    or ax, cx
    mov [rdx+PULSE.period], ax
    cmp byte [rdx+PULSE.enabled], 0
    je .p3b
    mov eax, esi
    shr eax, 3
    lea rcx, [rel length_table]
    mov al, [rcx+rax]
    mov [rdx+PULSE.length], al
.p3b:
    mov byte [rdx+PULSE.env_start], 1
    mov byte [rdx+PULSE.duty_pos], 0
    ret
.p0:
    mov eax, esi
    shr eax, 6
    mov [rdx+PULSE.duty], al
    mov eax, esi
    shr eax, 5
    and eax, 1
    mov [rdx+PULSE.halt], al
    mov eax, esi
    shr eax, 4
    and eax, 1
    mov [rdx+PULSE.const_vol], al
    mov eax, esi
    and eax, 15
    mov [rdx+PULSE.vol], al
    ret
.p1:
    mov eax, esi
    shr eax, 7
    mov [rdx+PULSE.sw_en], al
    mov eax, esi
    shr eax, 4
    and eax, 7
    mov [rdx+PULSE.sw_period], al
    mov eax, esi
    shr eax, 3
    and eax, 1
    mov [rdx+PULSE.sw_neg], al
    mov eax, esi
    and eax, 7
    mov [rdx+PULSE.sw_shift], al
    mov byte [rdx+PULSE.sw_reload], 1
    ret
.p2:
    mov [rdx+PULSE.period], sil
    ret

.triangle:
    cmp edi, 0x4008
    jne .t2
    mov eax, esi
    shr eax, 7
    mov [rel tri_control], al
    mov eax, esi
    and eax, 0x7F
    mov [rel tri_lin_val], al
    ret
.t2:
    cmp edi, 0x400A
    jne .t3
    mov [rel tri_period], sil
    ret
.t3:
    cmp edi, 0x400B
    jne .ret
    mov eax, esi
    and eax, 7
    mov [rel tri_period+1], al
    mov byte [rel tri_lin_rel], 1
    cmp byte [rel tri_enabled], 0
    je .ret
    mov eax, esi
    shr eax, 3
    lea rcx, [rel length_table]
    mov al, [rcx+rax]
    mov [rel tri_length], al
.ret:
    ret

.noise:
    cmp edi, 0x400C
    jne .n2
    mov eax, esi
    shr eax, 5
    and eax, 1
    mov [rel noi_halt], al
    mov eax, esi
    shr eax, 4
    and eax, 1
    mov [rel noi_const], al
    mov eax, esi
    and eax, 15
    mov [rel noi_vol], al
    ret
.n2:
    cmp edi, 0x400E
    jne .n3
    mov eax, esi
    shr eax, 7
    mov [rel noi_mode], al
    mov eax, esi
    and eax, 15
    lea rcx, [rel noise_periods]
    mov ax, [rcx+rax*2]
    mov [rel noi_period], ax
    ret
.n3:
    cmp edi, 0x400F
    jne .ret
    mov byte [rel noi_start], 1
    cmp byte [rel noi_enabled], 0
    je .ret
    mov eax, esi
    shr eax, 3
    lea rcx, [rel length_table]
    mov al, [rcx+rax]
    mov [rel noi_length], al
    ret

.dmc:
    cmp edi, 0x4010
    jne .d1
    mov eax, esi
    shr eax, 7
    mov [rel dmc_irq_en], al
    jnz .d0b
    and byte [rel irq_line], ~IRQ_DMC & 0xFF
.d0b:
    mov eax, esi
    shr eax, 6
    and eax, 1
    mov [rel dmc_loop], al
    mov eax, esi
    and eax, 15
    lea rcx, [rel dmc_rates]
    mov ax, [rcx+rax*2]
    mov [rel dmc_rate], ax
    ret
.d1:
    cmp edi, 0x4011
    jne .d2
    mov eax, esi
    and eax, 0x7F
    mov [rel dmc_output], al
    ret
.d2:
    cmp edi, 0x4012
    jne .d3
    mov eax, esi
    shl eax, 6
    add eax, 0xC000
    mov [rel dmc_addr], ax
    ret
.d3:
    mov eax, esi
    shl eax, 4
    inc eax
    mov [rel dmc_len], ax
    ret

.status:                                ; $4015 : activation des canaux
    mov eax, esi
    and eax, 1
    mov [rel pulse1+PULSE.enabled], al
    jnz .s1
    mov byte [rel pulse1+PULSE.length], 0
.s1:
    mov eax, esi
    shr eax, 1
    and eax, 1
    mov [rel pulse2+PULSE.enabled], al
    jnz .s2
    mov byte [rel pulse2+PULSE.length], 0
.s2:
    mov eax, esi
    shr eax, 2
    and eax, 1
    mov [rel tri_enabled], al
    jnz .s3
    mov byte [rel tri_length], 0
.s3:
    mov eax, esi
    shr eax, 3
    and eax, 1
    mov [rel noi_enabled], al
    jnz .s4
    mov byte [rel noi_length], 0
.s4:
    and byte [rel irq_line], ~IRQ_DMC & 0xFF
    test esi, 0x10
    jnz .dmc_on
    mov word [rel dmc_left], 0
    ret
.dmc_on:
    cmp word [rel dmc_left], 0
    jne .ret
    mov ax, [rel dmc_addr]
    mov [rel dmc_cur], ax
    mov ax, [rel dmc_len]
    mov [rel dmc_left], ax
    ret

.frame:                                 ; $4017 : frame counter
    mov eax, esi
    shr eax, 7
    mov [rel fc_mode], al
    mov eax, esi
    shr eax, 6
    and eax, 1
    mov [rel fc_inhibit], al
    jz .f1
    and byte [rel irq_line], ~IRQ_APU_FRAME & 0xFF
.f1:
    mov dword [rel fc_cycle], 0
    cmp byte [rel fc_mode], 0
    je .ret
    call quarter_frame                  ; mode 5 pas : horloge immédiate
    jmp half_frame

; $4015 en lecture
apu_read_status:
    xor eax, eax
    cmp byte [rel pulse1+PULSE.length], 0
    je .r1
    or eax, 1
.r1:
    cmp byte [rel pulse2+PULSE.length], 0
    je .r2
    or eax, 2
.r2:
    cmp byte [rel tri_length], 0
    je .r3
    or eax, 4
.r3:
    cmp byte [rel noi_length], 0
    je .r4
    or eax, 8
.r4:
    cmp word [rel dmc_left], 0
    je .r5
    or eax, 0x10
.r5:
    test byte [rel irq_line], IRQ_APU_FRAME
    jz .r6
    or eax, 0x40
.r6:
    test byte [rel irq_line], IRQ_DMC
    jz .r7
    or eax, 0x80
.r7:
    and byte [rel irq_line], ~IRQ_APU_FRAME & 0xFF
    ret

; ------------------------------------------------------------------
; horloges du frame counter
; ------------------------------------------------------------------
; enveloppe générique : rdi -> start, div, decay ; esi = période ; edx = boucle
%macro ENVELOPE 5 ; start, div, decay, vol, loop
    cmp byte [rel %1], 0
    je %%run
    mov byte [rel %1], 0
    mov byte [rel %3], 15
    mov al, [rel %4]
    mov [rel %2], al
    jmp %%done
%%run:
    cmp byte [rel %2], 0
    je %%tick
    dec byte [rel %2]
    jmp %%done
%%tick:
    mov al, [rel %4]
    mov [rel %2], al
    cmp byte [rel %3], 0
    je %%zero
    dec byte [rel %3]
    jmp %%done
%%zero:
    cmp byte [rel %5], 0
    je %%done
    mov byte [rel %3], 15
%%done:
%endmacro

%macro LENGTH 2 ; compteur, halt
    cmp byte [rel %2], 0
    jne %%done
    cmp byte [rel %1], 0
    je %%done
    dec byte [rel %1]
%%done:
%endmacro

quarter_frame:
    ENVELOPE pulse1+PULSE.env_start, pulse1+PULSE.env_div, pulse1+PULSE.env_decay, pulse1+PULSE.vol, pulse1+PULSE.halt
    ENVELOPE pulse2+PULSE.env_start, pulse2+PULSE.env_div, pulse2+PULSE.env_decay, pulse2+PULSE.vol, pulse2+PULSE.halt
    ENVELOPE noi_start, noi_div, noi_decay, noi_vol, noi_halt
    ; compteur linéaire du triangle
    cmp byte [rel tri_lin_rel], 0
    je .lin_dec
    mov al, [rel tri_lin_val]
    mov [rel tri_lin], al
    jmp .lin_flag
.lin_dec:
    cmp byte [rel tri_lin], 0
    je .lin_flag
    dec byte [rel tri_lin]
.lin_flag:
    cmp byte [rel tri_control], 0
    jne .done
    mov byte [rel tri_lin_rel], 0
.done:
    ret

half_frame:
    LENGTH pulse1+PULSE.length, pulse1+PULSE.halt
    LENGTH pulse2+PULSE.length, pulse2+PULSE.halt
    LENGTH tri_length, tri_control
    LENGTH noi_length, noi_halt
    lea rdx, [rel pulse1]
    call sweep
    lea rdx, [rel pulse2]
    jmp sweep

; sweep_target : rdx = pulse -> eax = période cible
sweep_target:
    movzx eax, word [rdx+PULSE.period]
    mov r8d, eax
    movzx ecx, byte [rdx+PULSE.sw_shift]
    shr r8d, cl
    cmp byte [rdx+PULSE.sw_neg], 0
    je .add
    sub eax, r8d
    movzx ecx, byte [rdx+PULSE.ones]
    sub eax, ecx
    ret
.add:
    add eax, r8d
    ret

sweep:
    call sweep_target
    cmp byte [rdx+PULSE.sw_div], 0
    jne .reload_check
    cmp byte [rdx+PULSE.sw_en], 0
    je .reload_check
    cmp byte [rdx+PULSE.sw_shift], 0
    je .reload_check
    cmp word [rdx+PULSE.period], 8
    jb .reload_check
    cmp eax, 0x7FF
    ja .reload_check
    test eax, eax
    js .reload_check
    mov [rdx+PULSE.period], ax
.reload_check:
    cmp byte [rdx+PULSE.sw_div], 0
    je .reload
    cmp byte [rdx+PULSE.sw_reload], 0
    jne .reload
    dec byte [rdx+PULSE.sw_div]
    ret
.reload:
    mov al, [rdx+PULSE.sw_period]
    mov [rdx+PULSE.sw_div], al
    mov byte [rdx+PULSE.sw_reload], 0
    ret

; ------------------------------------------------------------------
; sorties des canaux (0..15, DMC 0..127)
; ------------------------------------------------------------------
; pulse_output : rdx = pulse -> eax
pulse_output:
    xor eax, eax
    cmp byte [rdx+PULSE.length], 0
    je .zero
    cmp word [rdx+PULSE.period], 8
    jb .zero
    call sweep_target
    cmp eax, 0x7FF
    ja .zero
    movzx eax, byte [rdx+PULSE.duty]
    shl eax, 3
    movzx ecx, byte [rdx+PULSE.duty_pos]
    add eax, ecx
    lea rcx, [rel duty_table]
    cmp byte [rcx+rax], 0
    je .zero
    movzx eax, byte [rdx+PULSE.vol]
    cmp byte [rdx+PULSE.const_vol], 0
    jne .ret
    movzx eax, byte [rdx+PULSE.env_decay]
.ret:
    ret
.zero:
    xor eax, eax
    ret

; pulse_timer : rdx = pulse, appelé tous les 2 cycles CPU
pulse_timer:
    cmp word [rdx+PULSE.timer], 0
    je .reload
    dec word [rdx+PULSE.timer]
    ret
.reload:
    mov ax, [rdx+PULSE.period]
    mov [rdx+PULSE.timer], ax
    mov al, [rdx+PULSE.duty_pos]
    inc al
    and al, 7
    mov [rdx+PULSE.duty_pos], al
    ret

; ------------------------------------------------------------------
; apu_tick : un cycle CPU
; ------------------------------------------------------------------
apu_tick:
    push rbx
    ; ---- frame counter ----
    mov eax, [rel fc_cycle]
    inc eax
    mov [rel fc_cycle], eax
    cmp eax, 3729
    je .q
    cmp eax, 7457
    je .qh
    cmp eax, 11186
    je .q
    cmp byte [rel fc_mode], 0
    jne .five
    cmp eax, 14915
    jne .timers
    mov dword [rel fc_cycle], 0
    cmp byte [rel fc_inhibit], 0
    jne .qh
    or byte [rel irq_line], IRQ_APU_FRAME
    jmp .qh
.five:
    cmp eax, 18641
    jne .timers
    mov dword [rel fc_cycle], 0
.qh:
    call half_frame
.q:
    call quarter_frame

.timers:
    ; ---- triangle : chaque cycle CPU ----
    cmp word [rel tri_timer], 0
    je .tri_reload
    dec word [rel tri_timer]
    jmp .tri_done
.tri_reload:
    mov ax, [rel tri_period]
    mov [rel tri_timer], ax
    cmp byte [rel tri_length], 0
    je .tri_done
    cmp byte [rel tri_lin], 0
    je .tri_done
    mov al, [rel tri_pos]
    inc al
    and al, 31
    mov [rel tri_pos], al
.tri_done:
    ; ---- bruit : période déjà exprimée en cycles CPU ----
    cmp word [rel noi_timer], 0
    je .noi_reload
    dec word [rel noi_timer]
    jmp .noi_done
.noi_reload:
    mov ax, [rel noi_period]
    mov [rel noi_timer], ax
    movzx eax, word [rel noi_shift]
    mov ecx, 1                          ; bit de rétroaction : 1 ou 6
    cmp byte [rel noi_mode], 0
    je .noi_bit
    mov ecx, 6
.noi_bit:
    mov edx, eax
    shr edx, cl
    xor edx, eax
    and edx, 1
    shr eax, 1
    shl edx, 14
    or eax, edx
    mov [rel noi_shift], ax
.noi_done:
    ; ---- DMC ----
    call dmc_tick
    ; ---- pulses : un cycle sur deux ----
    xor byte [rel apu_odd], 1
    jz .no_pulse
    lea rdx, [rel pulse1]
    call pulse_timer
    lea rdx, [rel pulse2]
    call pulse_timer
.no_pulse:
    ; ---- échantillonnage à 44,1 kHz ----
    mov eax, [rel sample_acc]
    add eax, SAMPLE_RATE
    cmp eax, CPU_HZ
    jb .no_sample
    sub eax, CPU_HZ
    mov [rel sample_acc], eax
    call mix_sample
    pop rbx
    ret
.no_sample:
    mov [rel sample_acc], eax
    pop rbx
    ret

dmc_tick:
    cmp word [rel dmc_timer], 0
    je .clock
    dec word [rel dmc_timer]
    ret
.clock:
    mov ax, [rel dmc_rate]
    dec ax
    mov [rel dmc_timer], ax
    ; unité de sortie
    cmp byte [rel dmc_silence], 0
    jne .shifted
    mov al, [rel dmc_output]
    test byte [rel dmc_shift], 1
    jz .down
    cmp al, 125
    ja .shifted
    add al, 2
    jmp .store
.down:
    cmp al, 2
    jb .shifted
    sub al, 2
.store:
    mov [rel dmc_output], al
.shifted:
    shr byte [rel dmc_shift], 1
    dec byte [rel dmc_bits]
    jnz .reader
    mov byte [rel dmc_bits], 8
    mov byte [rel dmc_silence], 1
    cmp byte [rel dmc_empty], 0
    jne .reader
    mov byte [rel dmc_silence], 0
    mov al, [rel dmc_buffer]
    mov [rel dmc_shift], al
    mov byte [rel dmc_empty], 1
.reader:                                ; lecteur mémoire
    cmp byte [rel dmc_empty], 0
    je .done
    cmp word [rel dmc_left], 0
    je .done
    movzx edi, word [rel dmc_cur]
    call cpu_read
    mov [rel dmc_buffer], al
    mov byte [rel dmc_empty], 0
    add dword [rel cpu_stall], 4        ; le CPU est volé pendant la lecture
    inc word [rel dmc_cur]
    jnz .no_wrap
    mov word [rel dmc_cur], 0x8000
.no_wrap:
    dec word [rel dmc_left]
    jnz .done
    cmp byte [rel dmc_loop], 0
    je .end
    mov ax, [rel dmc_addr]
    mov [rel dmc_cur], ax
    mov ax, [rel dmc_len]
    mov [rel dmc_left], ax
    ret
.end:
    cmp byte [rel dmc_irq_en], 0
    je .done
    or byte [rel irq_line], IRQ_DMC
.done:
    ret

; mix_sample : mixe les 5 canaux et ajoute un échantillon à audio_buf
mix_sample:
    lea rdx, [rel pulse1]
    call pulse_output
    mov ebx, eax
    lea rdx, [rel pulse2]
    call pulse_output
    add ebx, eax
    lea rcx, [rel pulse_mix]
    movsx ebx, word [rcx+rbx*2]         ; ebx = sortie des pulses
    ; tnd = 3*triangle + 2*bruit + DMC
    movzx eax, byte [rel tri_pos]
    lea rcx, [rel tri_table]
    movzx eax, byte [rcx+rax]
    lea eax, [eax+eax*2]
    xor ecx, ecx
    cmp byte [rel noi_length], 0
    je .noise_done
    test word [rel noi_shift], 1
    jnz .noise_done
    movzx ecx, byte [rel noi_vol]
    cmp byte [rel noi_const], 0
    jne .noise_done
    movzx ecx, byte [rel noi_decay]
.noise_done:
    lea eax, [eax+ecx*2]
    movzx ecx, byte [rel dmc_output]
    add eax, ecx
    lea rcx, [rel tnd_mix]
    movsx eax, word [rcx+rax*2]
    add eax, ebx                        ; 0..~30000
    ; passe-haut : y = x - x_prec + y_prec * 0.996
    mov ecx, eax
    sub eax, [rel hp_x]
    mov [rel hp_x], ecx
    mov ecx, [rel hp_y]
    imul ecx, 255
    sar ecx, 8
    add eax, ecx
    mov [rel hp_y], eax
    ; saturation sur 16 bits
    cmp eax, 32767
    jle .not_hi
    mov eax, 32767
.not_hi:
    cmp eax, -32768
    jge .not_lo
    mov eax, -32768
.not_lo:
    mov ecx, [rel audio_len]
    cmp ecx, 4096
    jae .full
    lea rdx, [rel audio_buf]
    mov [rdx+rcx*2], ax
    inc dword [rel audio_len]
.full:
    ret
