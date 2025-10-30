;;
;; aPLib compression library  -  the smaller the better :)
;;
;; fasm assembler crc32
;;
;; Copyright (c) 1998-2014 Joergen Ibsen
;; All Rights Reserved
;;
;; http://www.ibsensoftware.com/
;;

; CRC32 calculation taken from the zlib source, which is
; Copyright (C) 1995-1998 Jean-loup Gailly and Mark Adler

format MS COFF

public aP_crc32 as '_aP_crc32'

; =============================================================

macro docrcM
{
;    mov    ebx, 0x000000ff
;    and    ebx, eax
    movzx  ebx, al
    shr    eax, 8
    xor    eax, [edi+ebx*4]
}

macro docrcbyteM
{
    xor    al, [esi]
    inc    esi
    docrcM
}

macro docrcdwordM
{
    xor    eax, [esi]
    add    esi, 4
    docrcM
    docrcM
    docrcM
    docrcM
}

; =============================================================

section '.text' code readable executable

aP_crc32:
    ; aP_crc32(const void *source, unsigned int length)

    .ret$  equ 7*4
    .src$  equ 8*4 + 4
    .len$  equ 8*4 + 8

    pushad

    call   make_crc32_table

    mov    esi, [esp + .src$] ; esi -> buffer
    mov    ecx, [esp + .len$] ; ecx =  length

    mov    edi, eax

    xor    eax, eax

    test   esi, esi
    jz     .c_exit

    sub    eax, 1

    test   ecx, ecx
    jz     .c_done

  .c_align_loop:
    test   esi, 3
    jz     .c_aligned_now
    docrcbyteM
    dec    ecx
    jnz    .c_align_loop

  .c_aligned_now:
    mov    edx, ecx
    and    edx, 7
    shr    ecx, 3
    jz     .c_LT_eight

  .c_next_eight:
    docrcdwordM
    docrcdwordM
    dec    ecx
    jnz    .c_next_eight

  .c_LT_eight:
    mov    ecx, edx
    test   ecx, ecx
    jz     .c_done

  .c_last_loop:
    docrcbyteM
    dec    ecx
    jnz    .c_last_loop

  .c_done:
    not    eax

  .c_exit:
    mov    [esp + .ret$], eax ; return crc32 in eax

    popad

    retn

; =============================================================

; make_crc32_table (EDI -> buffer[1024])
; Fills 256 DWORDs (CRC32 table) using polynomial 0xEDB88320.
make_crc32_table:

    mov     edi, CRC32_table
    push    edi
    cmp     dword [edi], 0
    jz      short .return

    xor     ecx, ecx            ; index = 0
    mov     ebx, 0EDB88320h     ; polynomial (reflected)

.next_byte:
    mov     eax, ecx            ; crc = index (zero-extended)
    mov     edx, 8              ; 8 bits to process

.bit_loop:
    shr     eax, 1              ; CRC is processed LSB-first (reflected)
    jnc     .no_xor
    xor     eax, ebx
.no_xor:
    dec     edx
    jnz     .bit_loop

    mov     [edi], eax          ; store dword
    add     edi, 4
    inc     ecx
    cmp     ecx, 256
    jnz     .next_byte

.return:
    pop     eax                 ; return CRC32_table
    retn
; =============================================================

section '.data' data readable writeable
CRC32_table dd 0FFFFFFFFh
            dd 255 dup (?)

; =============================================================
