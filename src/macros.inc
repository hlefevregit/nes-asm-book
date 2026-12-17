; macros.inc — constantes et macros partagées par tout le projet
%ifndef MACROS_INC
%define MACROS_INC

; ---- numéros de syscalls Linux x86-64 ----
%define SYS_READ            0
%define SYS_WRITE           1
%define SYS_OPEN            2
%define SYS_CLOSE           3
%define SYS_FSTAT           5
%define SYS_MMAP            9
%define SYS_SOCKET          41
%define SYS_CONNECT         42
%define SYS_RECVFROM        45
%define SYS_EXIT            60
%define SYS_FCNTL           72
%define SYS_CLOCK_GETTIME   228
%define SYS_CLOCK_NANOSLEEP 230
%define SYS_EXIT_GROUP      231

%define O_RDONLY  0
%define O_WRONLY  1
%define O_CREAT   0o100
%define O_TRUNC   0o1000
%define PROT_READ 1
%define MAP_PRIVATE 2
%define CLOCK_MONOTONIC 1
%define TIMER_ABSTIME   1
%define MSG_DONTWAIT 0x40
%define F_SETPIPE_SZ 1031
%define S_IFMT  0o170000
%define S_IFIFO 0o010000

; ---- appel système : SYSCALL nr, a1, a2, a3, a4 ----
; résultat dans rax ; détruit rcx et r11 (comme tout syscall)
%macro SYSCALL 1-5
    %if %0 >= 5
        mov r10, %5
    %endif
    %if %0 >= 4
        mov rdx, %4
    %endif
    %if %0 >= 3
        mov rsi, %3
    %endif
    %if %0 >= 2
        mov rdi, %2
    %endif
    mov eax, %1
    syscall
%endmacro

; ---- flags du registre P du 6502 ----
%define FLAG_C 0x01
%define FLAG_Z 0x02
%define FLAG_I 0x04
%define FLAG_D 0x08
%define FLAG_B 0x10
%define FLAG_U 0x20
%define FLAG_V 0x40
%define FLAG_N 0x80

; ---- sources d'IRQ (bits de irq_line) ----
%define IRQ_APU_FRAME 1
%define IRQ_DMC       2
%define IRQ_MAPPER    4

; ---- écran ----
%define NES_W 256
%define NES_H 240
%define SCALE 3
%define WIN_W (NES_W*SCALE)
%define WIN_H (NES_H*SCALE)

%endif
