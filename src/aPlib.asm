
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
;;                                                                          ;;
;;                    aPLib Compression Library v1.1.1                      ;;
;;                                                                          ;;
;;          Copyright (c) 2002-2021 by Joergen Ibsen                        ;;
;;                                                                          ;;
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
;;                                                                          ;;
;; LZ77-based compression library.                                          ;;
;;                                                                          ;;
;; This source code is free to use, modify, distribute, etc.                ;;
;; No warranties of any kind.                                               ;;
;;                                                                          ;;
;; The code has been optimized for speed, AP-reverse mode and comments      ;;
;; by PhuQoan in 2021.                                                      ;;
;;                                                                          ;;
;; LZ77 (by Abraham Lempel and Jacob Ziv, 1977) is one of the earliest and  ;;
;; most influential lossless data compression algorithms.                   ;;
;; It works by replacing repeated occurrences of data with references to    ;;
;; earlier occurrences in a sliding window.                                 ;;
;;                                                                          ;;
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;


include 'SETTING.INC'   ; SET AP_MODE here for AP-reverse mode

format MS COFF

section '.text' code readable executable

; Constants for match distance comparisons
len_4    = 4

d_128    = 128
d_1280   = 1280
d_32000  = 32000
h_16800  = 16800h

; aP_structure: Global context for the packer
; EBP is consistently used throughout the `The_Packer` routine to point to this
; structure, allowing efficient access to global state variables.
; Function arguments and local variables are accessed via [ESP + (offset * 4) + var].
aP_input                = (0*4)         ; Pointer to the current position in the input data stream.
aP_output               = (1*4)         ; Pointer to the current position in the output compressed stream.
aP_gamma                = (2*4)         ; Pointer to the current byte in the output stream where gamma bits are being written.
aP_tagcount             = (3*4)         ; Bit counter for the current gamma byte (1-8). When 0, a new gamma byte is allocated.
aP_hashtable            = (4*4)         ; Base address of the hash table in working memory.
aP_nexthashentry        = (5*4)         ; Index for the next free entry in the hash table.
aP_hashptr              = (6*4)         ; Pointer to the current position in the input stream for hash table updates.
aP_hash_base            = (7*4)         ; Base index for the hash table, used for circular buffer management.
org_input_1             = (8*4)         ; Original input stream base address minus 1, used for distance calculations.
aP_R0                   = (9*4)         ; Stores the distance of the previously encoded match, used for "same distance" optimization.
aP_f_R0                 = (10*4)        ; Flag indicating if aP_R0 is valid (1) or invalidated by a literal (0).
aP_lookup               = (11*4)        ; Base address of the 2-byte lookup table in working memory.
sz_aPstruc              = (12*4)        ; Size of the aP_structure in bytes.

; candidate structure: Represents a potential match found by `aP_findmatch`.
cdd_len                 = 0             ; Offset to store the length of the match.
cdd_dist                = cdd_len + 4   ; Offset to store the distance of the match.

macro push_Gamma_0
{
local .gamma_action
        ; Decrement the bit counter for the current gamma byte.
        dec     dword [ebp+aP_tagcount]
        jnz     short .gamma_action

        ; If tagcount is zero, allocate a new gamma byte in the output stream.
        mov     byte [ebp+aP_tagcount], 8 ; Reset tagcount to 8 bits.
        mov     eax, [ebp+aP_output]    ; Get current output pointer.
        mov     [ebp+aP_gamma], eax     ; Store new gamma byte address.
        inc     eax                     ; Advance output stream pointer.
        mov     [ebp+aP_output], eax    ; Save updated output pointer.
 .gamma_action:
        mov     eax, [ebp+aP_gamma]     ; Get current gamma byte address.
if AP_MODE
        shl     byte [eax], 1           ; Shift 0 to the left (MSB first).
else
        shr     byte [eax], 1           ; Shift 0 to the right (LSB first).
end if
}

macro push_Gamma_CF
{
local .gamma_action
        ; Decrement the bit counter for the current gamma byte.
        dec     dword [ebp+aP_tagcount] ; `dec` does not affect the Carry Flag.
        jnz     short .gamma_action

        ; If tagcount is zero, allocate a new gamma byte in the output stream.
        mov     byte [ebp+aP_tagcount], 8 ; Reset tagcount to 8 bits.
        mov     eax, [ebp+aP_output]    ; Get current output pointer.
        mov     [ebp+aP_gamma], eax     ; Store new gamma byte address.
        inc     eax                     ; `inc` does not affect the Carry Flag.
        mov     [ebp+aP_output], eax    ; Save updated output pointer.
 .gamma_action:
        mov     eax, [ebp+aP_gamma]     ; Get current gamma byte address.
if AP_MODE
        rcl     byte [eax], 1           ; Rotate Carry Flag (CF) into the byte from the left (MSB first).
else
        rcr     byte [eax], 1           ; Rotate Carry Flag (CF) into the byte from the right (LSB first).
end if
}

macro push_Gamma_1
{
        stc     ; Set Carry Flag (CF) to 1.
        push_Gamma_CF ; Push the CF (which is 1) into the gamma stream.
}

; == S T A T I C - S U B R O U T I N E ======================================
; push_Gamma_eax: Encodes a 32-bit value in EAX as a variable-length Gamma code.
; The Gamma code is written to the output stream, high-bit first.
;
; Input: EAX = Value to encode.
; Output: Gamma code written to the output stream.
push_Gamma_eax:
        mov     edx, eax        ; Copy EAX to EDX to preserve EAX for other uses.
        bsr     ecx, edx        ; Find the index of the most significant bit (MSB) in EDX.
                                ; ECX will hold the bit position (0-31).
        push    ecx             ; Save the bit count (ECX) on the stack.
        neg     ecx             ; Negate ECX.
        add     ecx, 32         ; Calculate (32 - bitcount) to get the number of leading zeros.
        shl     edx, cl         ; Shift EDX left by (32 - bitcount) to move the MSB to bit 31,
                                ; effectively discarding leading zeros.
        pop     ecx             ; Restore the original bit count (ECX).

@@:                             ; Loop to encode bits.
        shl     edx, 1          ; Shift EDX left by 1. The MSB goes into the Carry Flag (CF).
        push_Gamma_CF           ; Push the CF (the current bit) into the gamma stream.

        dec     ecx             ; Decrement the bit count.
        jz      @F              ; If ECX is zero, all bits of the value have been encoded. Jump to end.

        push_Gamma_1            ; If not all bits are encoded, append a '1' to the gamma stream.
        jmp     @B              ; Loop back to encode the next bit.

@@:
        push_Gamma_0            ; Append a '0' to signify the end of the Gamma code block.
        retn                    ; Return from subroutine.

; == S T A T I C - S U B R O U T I N E ======================================
; aP_getLITERALscore: Calculates a heuristic score for encoding a sequence of literals.
; This score helps determine if encoding as literals is more efficient than a match.
;
; Input:
;   EAX = Current index in the input stream (start of literal sequence).
;   EDX = Maximum distance to check for character repetitions (clamped to 15).
;   ECX = Length of the literal sequence to score.
;
; Output:
;   EAX = Accumulated literal score.
aP_getLITERALscore:
        push    ebx ebp esi edi ; Save general-purpose registers.

        mov     esi, eax        ; ESI = Current index pointer in the input stream.

        xor     eax, eax        ; Initialize accumulator (EAX) to zero for the score.
        jecxz   .return         ; If ECX (length) is zero, no literals to score, return.

        cmp     edx, 15         ; Clamp the maximum distance to 15.
        jbe     short @F
        mov     edx, 15
@@:

 .outer_loop:                   ; Loop through each byte in the literal sequence.
        mov     bl, [esi]       ; Load the current byte from the input stream into BL.
        test    bl, bl          ; Check if the byte is zero.
        jz      .no_scan        ; If it's zero, skip the scan for repetitions (special handling).

        mov     ebp, edx        ; EBP = Distance counter (initialized with EDX).

        mov     edi, esi        ; EDI = Current index.
        sub     edi, edx        ; EDI = Candidate position (current index - distance).

@@:                             ; Inner loop to scan for repetitions within the distance.
        cmp     [edi], bl       ; Compare the current byte with the byte at the candidate position.
        jz      short .no_scan  ; If found, no additional cost for this byte, skip to .no_scan.
        inc     edi             ; Move to the next byte in the candidate window.
        dec     ebp             ; Decrement the distance counter.
        jnz     @B              ; Continue scanning if distance counter is not zero.

        add     eax, 2          ; If no repetition found within the distance, add 2 to the score.

 .no_scan:
        add     eax, 7          ; Always add 7 to the score for each literal (base cost).
        inc     esi             ; Move to the next byte in the input stream.

        ; Use DEC ECX / JNZ for loop control, as it's often faster than LOOP on modern CPUs.
        dec     ecx             ; Decrement the length counter.
        jnz     .outer_loop     ; Continue if there are more literals to score.

 .return:
        pop     edi esi ebp ebx ; Restore general-purpose registers.
        ret                     ; Return from subroutine.

; == S T A T I C - S U B R O U T I N E ======================================
; aP_outputLITERAL: Outputs a literal byte or a special 4-bit encoded literal.
;
; Input:
;   EAX = Current index in the input stream (points to the literal byte).
;   EDX = Distance (used for a special encoding case, clamped to 15).
;
; Output:
;   Literal byte or encoded literal written to the output stream.
aP_outputLITERAL:
        ; Invalidate aP_R0 flag when a literal is output, as it breaks the "same distance" optimization.
        mov     dword [ebp+aP_f_R0], 0

        mov     cl, [eax]               ; Load the literal character from EAX into CL.
        test    cl, cl                  ; Check if the character is zero.
        jz      short .enc_4bit_CL      ; If it's zero, use a special 4-bit encoding.

        cmp     edx, 15                 ; Clamp the distance to 15.
        jbe     short @F
        mov     edx, 15
@@:

        mov     ecx, edx                ; ECX = Distance.
        mov     dl, [eax]               ; DL = Literal character.
        sub     eax, ecx                ; EAX = Candidate position (current index - distance).

@@:                                     ; Loop to check for character repetition within the distance.
        cmp     [eax], dl               ; Compare literal with byte at candidate position.
        jz      short .enc_4bit_CL      ; If found, use special 4-bit encoding (short distance match).
        inc     eax                     ; Move to the next byte in the candidate window.
        dec     ecx                     ; Decrement distance counter.
        jnz     @B                      ; Continue scanning if distance counter is not zero.

; If no repetition found within the distance, store the literal DL directly.
        push_Gamma_0                    ; Output a '0' prefix to signify a literal.
        mov     eax, [ebp+aP_output]    ; Get current output pointer.
        mov     [eax], dl               ; Write the literal byte to the output stream.
        inc     eax                     ; Advance output pointer.
        mov     [ebp+aP_output], eax    ; Save updated output pointer.

        retn                            ; Return from subroutine.

 .enc_4bit_CL:
        ; Special encoding for zero character or short distance matches.
        ; Prefix "111" indicates not a literal, not a codepair, not a shortmatch.
        or      cl, 1110000b            ; Set bits 4, 5, 6 of CL to 1 (binary 0111xxxx).
        shl     cl, 1                   ; Shift CL left by 1, effectively removing the MSB (bit 7).
                                        ; This makes the prefix "111" followed by 4 bits of data.

        mov     edx, 7                  ; EDX = Number of bits to send (7 bits).
@@:                                     ; Loop to send 7 bits.
        shl     cl, 1                   ; Shift CL left by 1. The MSB goes into the Carry Flag (CF).
        push_Gamma_CF                   ; Push the CF (current bit) into the gamma stream.
        dec     edx                     ; Decrement bit counter.
        jnz     @B                      ; Continue if more bits to send.

        retn                            ; Return from subroutine.

; == S T A T I C - S U B R O U T I N E ======================================
; aP_getCODEPAIRscore: Calculates a heuristic score for encoding a match (codepair).
; This score helps determine if encoding as a match is more efficient than literals.
;
; Input:
;   EAX = Distance of the match.
;   EDX = Length of the match.
;
; Output:
;   EAX = CodePair score.
aP_getCODEPAIRscore:
        cmp     eax, [ebp+aP_R0]        ; Compare current distance with the previous distance (aP_R0).
        jnz     short @F                ; If different, proceed to calculate score normally.

        ; If same distance as last, special handling: score is 0, then encode length.
        xor     eax, eax                ; Zero accumulator (EAX) for score.
        jmp     short .enc_len          ; Jump to length encoding.

@@:
        cmp     eax, d_128              ; Is distance less than 128?
        jb      .dist_lt_128            ; If yes, handle short distances.

        cmp     eax, d_1280             ; Is distance less than 1280?
        jb      .enc_dist               ; If yes, proceed to encode distance.

        dec     edx                     ; Adjust length: decrement by 1 for distances >= 1280.

        cmp     eax, d_32000            ; Is distance less than 32000?
        jb      .enc_dist               ; If yes, proceed to encode distance.

        dec     edx                     ; Adjust length: decrement by 1 for distances >= 32000.

 .enc_dist:
        shr     eax, 8                  ; Discard the low 8 bits of the distance.
        add     eax, 3                  ; Add a constant prefix (0011b) for Gamma encoding.

        bsr     eax, eax                ; Find the index of the MSB in EAX (0-31).
        lea     eax,[eax*2+6]           ; Calculate a score based on the bit length of the distance.

 .enc_len:
        bsr     edx, edx                ; Find the index of the MSB in EDX (0-31) for the length.

        test    edx, edx                ; Check if length is zero.
        jz      short @F                ; If zero, handle special case.

        lea     eax, [eax+edx*2+4]      ; Add score based on bit length of the length.
        retn                            ; Return from subroutine.

@@:
        add     eax, 104                ; Special score for zero length.
        retn                            ; Return from subroutine.

 .dist_lt_128:
        cmp     edx, len_4              ; Is length less than 4?
        jb      short @F                ; If yes, handle very short matches.

        sub     edx, 2                  ; Adjust length: decrement by 2 for lengths >= 4.
        jmp     short .enc_dist         ; Jump to distance encoding.
@@:
        ; Calculate EAX = (EAX != 0) ? 11 : 5;
        neg     eax                     ; If EAX is 0, CF=0. If EAX is non-zero, CF=1.
        sbb     eax, eax                ; If CF=0, EAX=0. If CF=1, EAX=-1 (0xFFFFFFFF).
        and     eax, 6                  ; If EAX=0, EAX=0. If EAX=-1, EAX=6.
        add     eax, 5                  ; If EAX=0, EAX=5. If EAX=6, EAX=11.
        retn                            ; Return from subroutine.

; == S T A T I C - S U B R O U T I N E ======================================
; aP_outputCODEPAIR: Outputs an encoded match (codepair) to the output stream.
; This routine handles various match encoding schemes based on distance and length.
;
; Input:
;   EAX = Distance of the match.
;   EDX = Length of the match.
aP_outputCODEPAIR:
        push    ebx                     ; Save EBX.
        mov     ebx, eax                ; Preserve distance in EBX (EAX is free for other uses).

        push_Gamma_1                    ; Output a '1' prefix, indicating not a literal.

        mov     eax, [ebp+aP_f_R0]      ; Load the aP_f_R0 flag.
        test    eax, eax                ; Check if aP_f_R0 is zero (literal was last).
        jz      short .no_f_R0          ; If zero, it's the first match after a literal, special handling.

; (aP_f_R0 == 1) Normal encoding path: previous was also a match.
        cmp     ebx, d_128              ; Is distance less than 128?
        jnb     short @F                ; If not (distance >= 128), jump to general case.

        cmp     edx, len_4              ; Is length less than 4?
        jb      short .shortmatch       ; If yes, it's a short distance + short length match.
@@:
; Case: aP_f_R0 == 1 AND (length >= 4 OR distance >= 128)
        push_Gamma_0                    ; Output a '0' prefix, indicating a codepair.

        mov     eax, ebx                ; EAX = distance.
        shr     eax, 8                  ; Discard the low 8 bits of the distance.

        add     eax, 2                  ; Add a constant offset for Gamma encoding.

        jmp     .encode_dist            ; Jump to encode the distance.

 .no_f_R0:
        ; Enable the aP_f_R0 flag and test conditions for match type.
        mov     dword [ebp+aP_f_R0], 1  ; Set aP_f_R0 to 1, indicating a match is now active.

        cmp     ebx, [ebp+aP_R0]        ; Is current distance the same as the previous distance (aP_R0)?
        jz      short .longmatch        ; If yes, it's a "same distance" match, handle as longmatch.

        cmp     ebx, d_128              ; Is distance >= 128?
        jnb     short .longmatch        ; If yes, handle as longmatch.

        cmp     edx, len_4              ; Is length >= 4?
        jnb     short .longmatch        ; If yes, handle as longmatch.

 .shortmatch:
        mov     [ebp+aP_R0], ebx        ; Save the current distance in aP_R0 for future "same distance" checks.

        ; Encode compact form for dist < 128 and len < 4 and dist != previous.
        push_Gamma_1                    ; Output '1' prefix, indicating not a codepair.
        push_Gamma_0                    ; Output '0' prefix, indicating a shortmatch.

        ; Blend the lowest bit of length into the distance.
        shr     dl, 1                   ; Shift length (DL) right by 1. The LSB of length goes into CF.
        rcl     bl, 1                   ; Rotate CF into the LSB of distance (BL).

        mov     eax, [ebp+aP_output]    ; Get current output pointer.
        mov     [eax], bl               ; Output the blended byte (distance + length bit).
        inc     eax                     ; Advance output pointer.
        mov     [ebp+aP_output], eax    ; Save updated output pointer.

        jmp     .return                 ; Return from subroutine.

 .longmatch:
        ; Case: distance >= 128 OR length >= 4 OR same distance as last.
        push_Gamma_0                    ; Output '0' prefix, indicating a codepair.

        cmp     ebx, [ebp+aP_R0]        ; Is current distance the same as the previous distance (aP_R0)?
        jnz     short @F                ; If different, encode a new distance.

        ; Same distance as previous: output additional gamma prefix "00".
        push_Gamma_0
        push_Gamma_0

        jmp     short .encode_len       ; Jump to encode the length.

@@:
        ; Different distance: encode the new distance value.
        mov     eax, ebx                ; EAX = distance.
        shr     eax, 8                  ; Discard the low 8 bits of the distance.

        add     eax, 3                  ; Add a constant offset for Gamma encoding.

 .encode_dist:
        ; Encode the 'distance' field as a Gamma number (high-bit first).
        mov     [ebp+aP_R0], ebx        ; Save the current distance in aP_R0 for reuse.

        push    edx                     ; Save 'length' (EDX) on the stack.
        call    push_Gamma_eax          ; Call subroutine to Gamma-encode EAX (distance).
        pop     edx                     ; Restore 'length' (EDX) from the stack.

        ; Store the low 8 bits of the distance.
        mov     eax, [ebp+aP_output]    ; Get current output pointer.
        mov     [eax], bl               ; Write the low 8 bits of distance (from BL) to output.
        inc     eax                     ; Advance output pointer.
        mov     [ebp+aP_output], eax    ; Save updated output pointer.

        ; Adjust length field depending on distance range.
        cmp     ebx, d_128              ; Is distance less than 128?
        jb      short @F                ; If yes, adjust length by -2.

        cmp     ebx, d_1280             ; Is distance less than 1280?
        jb      short .encode_len       ; If yes, proceed to encode length (no further adjustment).

        dec     edx                     ; Length -= 1 for distances >= 1280.

        cmp     ebx, d_32000            ; Is distance less than 32000?
        jb      short .encode_len       ; If yes, proceed to encode length (no further adjustment).

        dec     edx                     ; Length -= 1 for distances >= 32000.
        jmp     short .encode_len       ; Jump to encode length.

@@:
        sub     edx, 2                  ; Length -= 2 for distances < 128.

 .encode_len:
        ; Encode the 'length' field as a Gamma number (high-bit first).
        mov     eax, edx                ; EAX = length.
        call    push_Gamma_eax          ; Call subroutine to Gamma-encode EAX (length).

 .return:
        pop     ebx                     ; Restore EBX.
        retn                            ; Return from subroutine.

; == S T A T I C - S U B R O U T I N E ======================================
; aP_findmatch: Searches for the best match (length and distance) for the current
; input position within the sliding window using a hash table.
;
; Input:
;   [ESP+(6*4)+a_Candidate] = Pointer to a `candidate structure` to store the best match.
;   [ESP+(6*4)+a_index]     = Current index in the input stream.
;   [ESP+(6*4)+a_done]      = Number of bytes already processed (used to limit search distance).
;   [ESP+(6*4)+a_remain]    = Number of remaining bytes in the input stream (used to limit match length).
;
; Output:
;   The `candidate structure` pointed to by `a_Candidate` is updated with `v_bestLen` and `v_bestDist`.
aP_findmatch:
; Local variables on stack:
v_bestLen       = -0Ch          ; Stores the best match length found.
v_bestDist      = v_bestLen+4   ; Stores the best match distance found.
v_loopCount     = -4            ; Loop counter for candidate chain traversal.

; Arguments passed on stack:
a_Candidate     = 4             ; Pointer to the candidate structure.
a_index         = 8             ; Current index in the input stream.
a_done          = 0Ch           ; Number of bytes already processed.
a_remain        = 10h           ; Number of remaining bytes.

        sub     esp, 3*4                ; Allocate space for 3 local DWORDS (v_bestLen, v_bestDist, v_loopCount).

        push    ebx esi edi             ; Save general-purpose registers.
; Current ESP is now ESP+(6*4) relative to function entry.

        xor     eax, eax                ; Zero EAX.
        mov     [esp+(6*4)+v_bestLen], eax  ; Initialize best length to 0.
        mov     [esp+(6*4)+v_bestDist], eax ; Initialize best distance to 0.

        ; Cache global aP_structure values into registers for faster access.
        mov     eax, [ebp+aP_nexthashentry] ; EAX = next free entry in hash table.
        mov     edx, [ebp+aP_hash_base]     ; EDX = hash base for circular buffer.
        mov     esi, [ebp+aP_hashptr]       ; ESI = hash pointer for input.

 .hash_update:
        ; Update hash table: Insert hash entries for bytes from `aP_hashptr` up to `a_index`.
        cmp     esi, [esp+(6*4)+a_index]    ; Compare hashptr with current index.
        jnb     .hash_update_done           ; If hashptr >= index, hash table is up-to-date.

        mov     bh, [esi]                   ; Load current byte into BH.
        inc     esi                         ; Advance hashptr.
        mov     bl, [esi]                   ; Load next byte into BL.
        movzx   edi, bx                     ; EDI = 16-bit value (char1, char2).
        shl     edi, 2                      ; Multiply by 4 (for DWORD indexing).
        add     edi, [ebp+aP_lookup]        ; EDI = Address in lookup table for (char1, char2).

        mov     ebx, [edi]                  ; EBX = Previous value stored in lookup table (start of chain).
        mov     [edi], eax                  ; Store current `nexthashentry` in lookup table.

        mov     ecx, eax                    ; ECX = nexthashentry.
        sub     ecx, edx                    ; ECX = (nexthashentry - hashbase).
        jg      short @F                    ; If ECX > 0, no wrap-around.
        ; If (nexthashentry < hashbase), it means a wrap-around occurred in the circular buffer.
        add     ecx, h_16800                ; Add buffer size to adjust ECX.
@@:
        mov     edi, [ebp+aP_hashtable]     ; EDI = Base address of hash table.
        mov     [edi+ecx*4], ebx            ; Store previous value (EBX) in hash table at `nexthashentry`.
        inc     eax                         ; Increment nexthashentry.

        mov     ecx, eax                    ; ECX = nexthashentry.
        sub     ecx, edx                    ; ECX = (nexthashentry - hashbase).
        cmp     ecx, h_16800                ; Check if nexthashentry has exceeded the buffer size.
        jbe     .hash_update                ; If not, continue updating.

        ; If nexthashentry > hashbase + h_16800, adjust hash_base.
        mov     edx, eax                    ; EDX = nexthashentry.
        dec     edx                         ; EDX = nexthashentry - 1.
        jmp     .hash_update                ; Continue updating.

 .hash_update_done:
        ; Save updated global values back to aP_structure.
        mov     [ebp+aP_hashptr], esi
        mov     [ebp+aP_hash_base], edx
        mov     [ebp+aP_nexthashentry], eax

        ; Quick reject: if remaining bytes are less than 2, no match of length 2 or more is possible.
        mov     eax, [esp+(6*4)+a_remain]
        cmp     eax, 2
        jb      .ret_Candidate              ; If a_remain < 2, return no match.

        ; Clamp a_done and a_remain to (h_16800 - 0x100) to prevent excessive search.
        mov     ecx, (h_16800-100h)
        cmp     eax, ecx
        jbe     short @F
        mov     [esp+(6*4)+a_remain], ecx   ; Limit a_remain.
@@:
        cmp     [esp+(6*4)+a_done], ecx
        jbe     short @F
        mov     [esp+(6*4)+a_done], ecx     ; Limit a_done.
@@:

        mov     esi, [esp+(6*4)+a_index]    ; ESI = Current index (pointer into input).

        ; Load the first two bytes at `a_index` to get the hash table chain.
        mov     ah, [esi]
        mov     al, [esi+1]
        movzx   edi, ax                     ; EDI = 16-bit value of two bytes.
        shl     edi, 2                      ; Multiply by 4 for DWORD indexing.
        add     edi, [ebp+aP_lookup]        ; EDI = Address in lookup table.

        mov     edi, [edi]                  ; EDI = First candidate index from lookup table.

        mov     ecx, [ebp+org_input_1]      ; ECX = Base pointer of input - 1.
        mov     edx, [ebp+aP_hashtable]     ; EDX = Base address of hash table.

        mov     dword [esp+(6*4)+v_loopCount], 2048 ; Limit candidate checks to 2048.

; Candidate chain traversal loop.
 .traversal:
        test    edi, edi                    ; Check if the candidate chain is empty.
        jz      .ret_Candidate              ; If empty, no match found, return literal.

        lea     eax, [edi+ecx]              ; EAX = Absolute pointer of the candidate match.
                                            ; (candidate index + (org_input - 1)).
        cmp     eax, esi                    ; Compare candidate pointer with current index.
        jb      short .loop_Candidate       ; If candidate < index, it's a valid candidate.

        ; Candidate >= index: might be from wrapped ring buffer. Adjust EDI.
        lea     eax, [edi+h_16800]          ; EAX = edi + buffer_size.
        cmp     eax, [ebp+aP_nexthashentry] ; Compare with nexthashentry.
        jbe     short .setzero_edi          ; If eax <= nexthashentry, it's within the valid range.

        ; If (edi + h_16800) > nexthashentry, perform modular adjustments.
        sub     edi, [ebp+aP_hash_base]     ; Adjust EDI by subtracting hash_base.
        jg      short @F                    ; If EDI > 0, no further wrap-around.

        ; If EDI < 0 after subtraction, it means a wrap-around.
        add     edi, h_16800                ; Add buffer size to adjust EDI.
        jmp     short @F
 .setzero_edi:
        xor     edi, edi                    ; Reset EDI to 0 if beyond nexthashentry (invalid candidate).
@@:
        mov     edi, [edx+edi*4]            ; EDI = Next candidate index from the hash table chain.

        jmp     short .traversal            ; Continue traversing the chain.

 .loop_Candidate:                           ; Loop for up to 2048 candidates.
        test    edi, edi                    ; Check if the candidate chain ended.
        jz      .ret_Candidate              ; If empty, break loop and return literal.

        mov     ecx, esi                    ; ECX = Current index.
        sub     ecx, eax                    ; ECX = Distance = (index - candidate).
        cmp     ecx, [esp+(6*4)+a_done]     ; If distance > a_done, candidate is too far back.
        jg      .ret_Candidate              ; Break loop and return literal.

        mov     ebx, [esp+(6*4)+v_bestLen]  ; EBX = Current best length.
        ; The following two lines seem to be a remnant or a bug, as [ebx+eax] and [ebx+esi]
        ; would access memory at an offset from the current best length, which is usually 0.
        ; This might be intended for a specific optimization or a different context.
        mov     dl, [ebx+eax]
        cmp     dl, [ebx+esi]
        mov     ebx, 2                      ; Set candidate compare length to 2 (minimum match length).
        jz      short @F                    ; If bytes match, jump to check aP_R0.

        cmp     ecx, [ebp+aP_R0]            ; Compare current distance with previous distance (aP_R0).
        jnz     .nextCandidate              ; If different, move to next candidate.

; Same as last distance:
@@:
        mov     edx, [esp+(6*4)+a_remain]   ; EDX = Remaining bytes.
        cmp     ebx, edx                    ; Compare candidate length with remaining bytes.
        jnb     short .chk_remain           ; If candidate length >= a_remain, skip heavy scan.

        push    edi esi                     ; Save EDI and ESI.
; Current ESP is now ESP+(8*4).

        lea     edi, [esi+2]                ; EDI = index + 2 (start of comparison).
        neg     esi                         ; Negate ESI.
        add     esi, eax                    ; ESI = eax - esi (computes offset for inner compare).

@@:                                         ; Loop to extend the match.
        mov     al, [edi+esi]               ; Read byte from candidate stream.
        cmp     al, [edi]                   ; Compare with byte at current index.
        jnz     short @F                    ; If bytes don't match, break scan.
        inc     ebx                         ; Increment match length.
        inc     edi                         ; Advance index pointer.
        cmp     ebx, edx                    ; Compare current length with remaining bytes.
        jb      @B                          ; Continue if length < a_remain.

@@:
        pop     esi edi                     ; Restore ESI and EDI.
; Current ESP is now ESP+(6*4).

        cmp     ebx, edx
 .chk_remain:
        ; Skip or end of scan.
        jz      .ret_ebx_ecx                ; If length is 0, return.

        cmp     ebx, [esp+(6*4)+v_bestLen]  ; Compare current length with best length found so far.
        jbe     short .chk_dist             ; If current length <= best length, check distance.

        ; New candidate length is bigger than old best -> perform scoring.
        mov     edx, ebx                    ; EDX = length.
        mov     eax, ecx                    ; EAX = distance.
        call    aP_getCODEPAIRscore         ; Calculate score for current candidate. Returns score in EAX.

        push    esi                         ; Save ESI.
; Current ESP is now ESP+(7*4).

        mov     esi, eax                    ; ESI = Score of current candidate.

        mov     edx, [esp+(7*4)+v_bestLen]  ; EDX = Previous best length.
        mov     eax, [esp+(7*4)+v_bestDist] ; EAX = Previous best distance.
        call    aP_getCODEPAIRscore         ; Calculate score for previous best candidate. Returns score in EAX.

        ; Calculate (current_score - previous_score) * 2 / 13.
        sub     esi, eax                    ; ESI = current_score - previous_score.
        add     esi, esi                    ; ESI = ESI * 2.
        mov     eax, 4EC4EC4Fh              ; Magic number for division by 13.
        imul    esi                         ; Signed multiply ESI by EAX. Result in EDX:EAX.
        sar     edx, 2                      ; Arithmetic shift right EDX by 2.
        mov     eax, edx                    ; EAX = EDX.
        shr     eax, 31                     ; Shift EAX right by 31 (sign extension).
        add     eax, edx                    ; EAX = EDX + sign_extension (effectively EDX if positive, EDX-1 if negative).

        pop     esi                         ; Restore ESI.
; Current ESP is now ESP+(6*4).

        add     eax, [esp+(6*4)+v_bestLen]  ; Add previous best length to the heuristic.
        cmp     ebx, eax                    ; Compare current length with the heuristic score.
        jbe     short .nextCandidate        ; If current length <= heuristic, move to next candidate.

        jmp     short .saveandnext          ; If current length > heuristic, save this as the new best.

 .chk_dist:
        ; Current length <= old best, but check special case when distance == aP_R0.
        ; Score via aP_getCODEPAIRscore difference.
        cmp     ecx, [ebp+aP_R0]            ; Is current distance the same as previous distance (aP_R0)?
        jnz     short .nextCandidate        ; If different, move to next candidate.

        ; Same as last distance:
        mov     edx, ebx                    ; EDX = current length.
        mov     eax, ecx                    ; EAX = current distance.
        call    aP_getCODEPAIRscore         ; Calculate score for current candidate.

        push    esi                         ; Save ESI.
; Current ESP is now ESP+(7*4).
        mov     esi, eax                    ; ESI = Score of current candidate.

        mov     edx, [esp+(7*4)+v_bestLen]  ; EDX = Previous best length.
        mov     eax, [esp+(7*4)+v_bestDist] ; EAX = Previous best distance.
        call    aP_getCODEPAIRscore         ; Calculate score for previous best candidate.

        sub     eax, esi                    ; EAX = previous_score - current_score.

        ; Calculate EAX / 6.
        mov     esi, 715827883              ; Magic number for division by 6.
        mul     esi                         ; Multiply EAX by ESI. Result in EDX:EAX.
        mov     eax, edx                    ; EAX = EDX (result of division).

        pop     esi                         ; Restore ESI.
; Current ESP is now ESP+(6*4).

        add     eax, ebx                    ; Add current length to the heuristic.

        cmp     eax, [esp+(6*4)+v_bestLen]  ; Compare heuristic with previous best length.
        jb      short .nextCandidate        ; If heuristic < previous best length, move to next candidate.

 .saveandnext:
        mov     [esp+(6*4)+v_bestLen], ebx  ; Save current length as new best length.
        mov     [esp+(6*4)+v_bestDist], ecx ; Save current distance as new best distance.

 .nextCandidate:
        ; Load next candidate from hash table chain (with wrap-around handling).
        lea     eax, [edi+h_16800]          ; EAX = edi + buffer_size.
        cmp     eax, [ebp+aP_nexthashentry] ; Compare with nexthashentry.
        jbe     short .zeroedi              ; If eax <= nexthashentry, it's within valid range.

        ; If (edi + h_16800) > nexthashentry, perform modular adjustments.
        sub     edi, [ebp+aP_hash_base]     ; Adjust EDI by subtracting hash_base.
        jg      short @F                    ; If EDI > 0, no further wrap-around.

        ; If EDI < 0 after subtraction, it means a wrap-around.
        add     edi, h_16800                ; Add buffer size to adjust EDI.
        jmp     short @F
 .zeroedi:
        xor     edi, edi                    ; Reset EDI to 0 if beyond nexthashentry (invalid candidate).
@@:
        mov     eax, [ebp+aP_hashtable]     ; EAX = Base address of hash table.
        mov     edi, [eax+edi*4]            ; EDI = Next hash candidate index.

        mov     eax, [ebp+org_input_1]      ; EAX = Base pointer of input - 1.
        add     eax, edi                    ; EAX = Candidate absolute pointer.

        ; Check loop counter, decrement and loop.
        dec     dword [esp+(6*4)+v_loopCount] ; Decrement loop counter.
        jnz     .loop_Candidate             ; If not zero, continue loop.

 .ret_Candidate:
        ; Prepare return values.
        mov     ebx, [esp+(6*4)+v_bestLen]  ; EBX = Best length.
        mov     ecx, [esp+(6*4)+v_bestDist] ; ECX = Best distance.

 .ret_ebx_ecx:
        mov     eax, [esp+(6*4)+a_Candidate] ; EAX = Pointer to candidate structure.
        mov     [eax+cdd_len], ebx          ; Store best length in candidate structure.
        mov     [eax+cdd_dist], ecx         ; Store best distance in candidate structure.

        pop     edi esi ebx                 ; Restore general-purpose registers.
        add     esp, 3*4                    ; Deallocate local variables.

        retn    4*4                         ; Return, callee cleans 4 arguments.

; == S T A T I C - S U B R O U T I N E ======================================
; Check_CodePair: Compares the scores of two candidate matches (codepairs)
; and a literal, returning a decision based on a heuristic.
;
; Input:
;   [ESP+(4*4)+a_1st]  = Pointer to the first candidate structure.
;   [ESP+(4*4)+a_2nd]  = Pointer to the second candidate structure.
;   [ESP+(4*4)+a_leng] = Length (unused in current implementation, possibly for future use).
;   [ESP+(4*4)+a_mode] = Mode for comparison (0 or 1), affects divisor and distance comparison.
;
; Output:
;   EAX = 0 if the first codepair is preferred, 1 if a literal is preferred.
Check_CodePair:
; Arguments passed on stack:
a_1st   = 4             ; Pointer to the first candidate structure.
a_2nd   = 8             ; Pointer to the second candidate structure.
a_leng  = 0Ch           ; Length (unused).
a_mode  = 10h           ; Comparison mode.

        push    ebx esi ebp edi ; Save general-purpose registers.
; Current ESP is now ESP+(4*4).

        ; Load data for the first candidate (CDD1).
        mov     eax, [esp+(4*4)+a_1st]  ; EAX = Pointer to first candidate.
        mov     esi, [eax+cdd_len]      ; ESI = Length of first candidate.
        mov     edi, [eax+cdd_dist]     ; EDI = Distance of first candidate.

        ; Calculate aP_getCODEPAIRscore for the first candidate.
        mov     edx, esi                ; EDX = length (for aP_getCODEPAIRscore).
        mov     eax, edi                ; EAX = distance (for aP_getCODEPAIRscore).
        call    aP_getCODEPAIRscore     ; Returns score in EAX.

        ; Prepare for the second candidate (CDD2).
        mov     ecx, [esp+(4*4)+a_2nd]  ; ECX = Pointer to second candidate.
        mov     edx, [ecx+cdd_len]      ; EDX = Length of second candidate.
        push    edx                     ; Push length of CDD2 onto stack (will be popped into EBX later).
; Current ESP is now ESP+(5*4).
        push    eax                     ; Save score of CDD1 (cp1) onto stack.
; Current ESP is now ESP+(6*4).
        mov     eax, [ecx+cdd_dist]     ; EAX = Distance of second candidate.
        mov     ebx, eax                ; EBX = Distance of second candidate (for later use).
        call    aP_getCODEPAIRscore     ; Calculate score for second candidate. Returns score in EAX.

        ; Restore cp1 into EBP. This is a critical trick: aP_getCODEPAIRscore expects EBP
        ; to be a reference for something, and here it's used to hold cp1.
        pop     ebp                     ; EBP = cp1 (score of first candidate).
; Current ESP is now ESP+(5*4).
        push    eax                     ; Push score of CDD2 (cp2) onto stack.
; Current ESP is now ESP+(6*4).

        ; Compute (cp1 - cp2) in EAX.
        neg     eax                     ; EAX = -cp2.
        add     eax, ebp                ; EAX = cp1 - cp2.

        ; Choose divisor based on mode.
        mov     ecx, 9                  ; Default divisor is 9 (represents 4.5 after doubling).

        cmp     dword [esp+(6*4)+a_mode], 0 ; Check if mode is 0.
        jz      short @F                ; If mode is 0, use default divisor.
        mov     cl, 11                  ; If mode is 1, use divisor 11 (represents 5.5 after doubling).
        xchg    edi, ebx                ; If mode is 1, swap dist1 (EDI) and dist2 (EBX) for reverse comparison.
@@:
        cmp     edi, ebx                ; Compare dist1 vs dist2.
        pop     edi                     ; Pop cp2 into EDI.
; Current ESP is now ESP+(5*4).
        pop     ebx                     ; Pop length of CDD2 into EBX.
; Current ESP is now ESP+(4*4).
        jl      short @F                ; If dist1 < dist2, use default divisor.
        mov     cl, 8                   ; Else (dist1 >= dist2), use divisor 8 (represents 4.0 after doubling).
@@:
        add     eax, eax                ; Multiply EAX by 2.
        cdq                             ; Extend EAX into EDX:EAX for signed division.
        idiv    ecx                     ; Signed division by ECX. EAX = quotient.
        add     eax, ebx                ; Add length of CDD2 (EBX) to the result.

        xor     ecx, ecx                ; Initialize ECX to 0 (default return value: CDD1 preferred).

        cmp     eax, esi                ; Compare result with length of CDD1 (ESI).
        jle     short @F                ; If result <= length of CDD1, CDD1 is preferred.
        mov     cl, 1                   ; Else, set ECX to 1 (literal preferred).
@@:
        cmp     dword [esp+(4*4)+a_leng], 0 ; Check if a_leng is 0.
        jbe     short .ret_ecx          ; If a_leng <= 0, return ECX.

        cmp     ebx, esi                ; Compare length of CDD2 (EBX) with length of CDD1 (ESI).
        jl      short .ret_ecx          ; If length of CDD2 < length of CDD1, return ECX.

        mov     eax, 1                  ; Set EAX to 1 (literal preferred).
        cmp     edi, ebp                ; Compare cp2 (EDI) with cp1 (EBP).
        jl      short @F                ; If cp2 < cp1, return EAX (1).

 .ret_ecx:
        mov     eax, ecx                ; EAX = ECX (final return value).
@@:
        pop     edi ebp esi ebx         ; Restore general-purpose registers.
        retn    4*4                     ; Return, callee cleans 4 arguments.

; == S T A T I C - S U B R O U T I N E ======================================
; The_Packer: Main compression routine. Implements the LZ77 packing logic.
; It iterates through the input data, searching for matches and deciding
; whether to output a literal or an encoded match (codepair).
;
; Input:
;   EAX = Pointer to the `aP_structure` (global context).
;   Arguments on stack:
;     a_src   = Pointer to the source (uncompressed) data stream.
;     a_dst   = Pointer to the destination (compressed) data stream.
;     a_len   = Length of the source data.
;     a_wmem  = Pointer to the working memory area.
;     a_cb    = Pointer to a user-defined callback routine (can be NULL).
;     a_cbp   = Parameter for the user callback routine.
;
; Output:
;   EAX = Size of the packed data in bytes, or -1 (0xFFFFFFFF) on error.
The_Packer:
; Local variables on stack:
v_LiteralLoop   = -30h          ; Counter for literal output loop.
v_countmainloop = -2Ch          ; Counter for main loop iterations (for callback).
v_bakdone       = -28h          ; Backup of 'done' value for `aP_findmatch` optimization.
v_bakscore     = -24h          ; Backup of literal score value for `aP_findmatch` optimization.
v_cdd0_len      = -20h          ; Length of candidate 0.
v_cdd0_dist     = -1Ch          ; Distance of candidate 0.
v_cdd3_len      = -18h          ; Length of candidate 3.
v_cdd3_dist     = -14h          ; Distance of candidate 3.
v_cdd2_len      = -10h          ; Length of candidate 2.
v_cdd2_dist     = -0Ch          ; Distance of candidate 2.
v_cdd1_len      = -8            ; Length of candidate 1.
v_cdd1_dist     = -4            ; Distance of candidate 1.

; Arguments passed on stack (relative to ESP after local var allocation):
a_src   = 4                     ; Source stream pointer.
a_dst   = 8                     ; Destination stream pointer.
a_len   = 0Ch                   ; Length of source data.
a_wmem  = 10h                   ; Working memory area pointer.
idx_cdd = a_wmem                ; Temporary variable, same offset as a_wmem.
a_cb    = 14h                   ; User callback routine pointer.
a_cbp   = 18h                   ; Callback parameter.

        sub     esp, 12*4       ; Allocate space for 12 local DWORDS on the stack.

        push    ebp             ; Save EBP.
; Current ESP is now ESP+(13*4) relative to function entry.

        mov     ebp, eax        ; EBP points to the `aP_structure` (global context).
                                ; This allows efficient access to global variables via [EBP+offset].

        xor     eax, eax        ; Zero EAX.
        cmp     [esp+(13*4)+a_len], eax ; Check if source length is zero.
        jnz     short .chk_src  ; If not zero, proceed to check source pointers.
 .p_ret:
        pop     ebp             ; Restore EBP.
        add     esp, 12*4       ; Deallocate local variables.

        retn    6*4             ; Return, callee cleans 6 arguments.

@@:                             ; Error path for zero length.
        or      eax, 0FFFFFFFFh ; Set EAX to -1 (error code).
        jmp     short .p_ret    ; Jump to return.

 .chk_src:
        mov     ecx, [esp+(13*4)+a_src] ; ECX = Source stream pointer.
        jecxz   @B                      ; If ECX is zero, jump to error path.

        mov     edx, [esp+(13*4)+a_dst] ; EDX = Destination stream pointer.
        test    edx, edx                ; Test EDX.
        jz      short @B                ; If EDX is zero, jump to error path.

        mov     eax, [esp+(13*4)+a_wmem]; EAX = Working memory area pointer.
        test    eax, eax                ; Test EAX.
        jz      short @B                ; If EAX is zero, jump to error path.

        ; Registers at this point:
        ; ECX = src (input stream)
        ; EDX = dst (output stream)
        ; EAX = wmem (working memory)
        ; EBP = aP_structure (global context)
        push    esi edi ebx             ; Save general-purpose registers.
; Current ESP is now ESP+(16*4).

        xor     esi, esi                ; ESI = 0.

        ; Initialize aP_structure fields.
        mov     [ebp+aP_input], ecx     ; Store source pointer in aP_input.
        dec     ecx                     ; Decrement source pointer.
        mov     [ebp+org_input_1], ecx  ; Store (source - 1) in org_input_1.

        mov     [ebp+aP_output], edx    ; Store destination pointer in aP_output.

        mov     edi, eax                ; EDI = wmem (base of lookup table).
        add     eax, 1024*256           ; EAX = wmem + (1024 * 256) = base of hash table.
        mov     [ebp+aP_hashtable], eax ; Store hash table base in aP_hashtable.
        mov     [eax], esi              ; Zero the first entry of the hash table.

        mov     [ebp+aP_lookup], edi    ; Store lookup table base in aP_lookup.

        xor     eax, eax                ; Zero EAX.
        mov     ecx, 256*256            ; ECX = size of lookup table (256 * 256 DWORDS).
        cld                             ; Clear direction flag (for STOSD).
        rep     stosd                   ; Initialize lookup table with zeros.

        xor     edi, edi                ; EDI = 0.
        inc     esi                     ; ESI = 1.
        or      eax, 0FFFFFFFFh         ; EAX = -1.

        ; Initialize more aP_structure fields.
        mov     [ebp+aP_R0], eax        ; aP_R0 = -1 (no previous distance).
        mov     [ebp+aP_hash_base], edi ; aP_hash_base = 0.
        mov     [ebp+aP_nexthashentry], esi ; aP_nexthashentry = 1 (first entry is free).

        mov     ecx, [ebp+aP_input]     ; ECX = Current input pointer.
        mov     [ebp+aP_hashptr], ecx   ; aP_hashptr points to the start of input.
        mov     cl, [ecx]               ; CL = First byte of input.

        mov     edx, [ebp+aP_output]    ; EDX = Current output pointer.
        mov     [edx], cl               ; Transfer the first literal byte from source to destination.
        inc     edx                     ; Advance output pointer.
        mov     [ebp+aP_output], edx    ; Save updated output pointer.
        inc     dword [ebp+aP_input]    ; Advance input pointer.

        mov     [ebp+aP_f_R0], edi      ; aP_f_R0 = 0 (no previous match, literal was just output).
        mov     [ebp+aP_tagcount], esi  ; aP_tagcount = 1 (first gamma byte is empty).

        mov     [esp+(16*4)+v_bakdone], eax ; v_bakdone = -1.

        mov     [esp+(16*4)+idx_cdd], edi ; idx_cdd = 0.

        mov     [esp+(16*4)+v_countmainloop], edi ; v_countmainloop = 0.

        mov     eax, [esp+(16*4)+a_len] ; EAX = Length of source.
        dec     eax                     ; EAX = Length - 1.
        cmp     eax, esi                ; Compare (length - 1) with 1 (i.e., check if length <= 2).
        jbe     .end_of_packing         ; If length <= 2, jump to end of packing.

;=======================================
 .p_mainloop:                           ; Main compression loop.
        ; ESI = current 'done' index (bytes processed).
        ; EDI = current 'remaining' bytes to process.

        ; Handle user callback routine.
        mov     ecx, [esp+(16*4)+a_cb]  ; ECX = Callback routine pointer.
        jecxz   @F                      ; If ECX is zero, skip callback.

        mov     eax, [esp+(16*4)+v_countmainloop] ; EAX = Main loop counter.
        inc     eax                     ; Increment counter.
        mov     [esp+(16*4)+v_countmainloop], eax ; Save updated counter.

        test    eax, 0FFFh              ; Check if (counter % 4096) == 0 (callback frequency).
        jnz     short @F                ; If not, skip callback.

        ; Prepare arguments for callback.
        mov     edx, [esp+(16*4)+a_cbp] ; EDX = Callback parameter.
        mov     eax, [ebp+aP_output]    ; EAX = Current output pointer.
        sub     eax, [esp+(16*4)+a_dst] ; EAX = Bytes written so far.
        push    edx                     ; Push callback parameter.
; Current ESP is now ESP+(17*4).
        mov     edx, [ebp+aP_input]     ; EDX = Current input pointer.
        sub     edx, [esp+(17*4)+a_src] ; EDX = Bytes read so far.
        push    eax                     ; Push bytes written.
; Current ESP is now ESP+(18*4).
        mov     eax, [esp+(18*4)+a_len] ; EAX = Total source length.
        push    edx                     ; Push bytes read.
; Current ESP is now ESP+(19*4).
        push    eax                     ; Push total source length.
; Current ESP is now ESP+(20*4).
        call    ecx                     ; Call user callback routine.
        add     esp, 4*4                ; Remove 4 arguments from stack.
; Current ESP is now ESP+(16*4).
        test    eax, eax                ; Check callback return value.
        jnz     @F                      ; If non-zero, continue packing.

        ; Callback returned 0, indicating an abort.
        or      eax, 0FFFFFFFFh         ; Set EAX to -1 (error code).
        jmp     .p_end                  ; Jump to end of packer.

@@:
        cmp     esi, [esp+(16*4)+v_bakdone] ; Compare current 'done' with backup 'done'.
        jnz     short @F                ; If different, need to call aP_findmatch.
        ; For speed optimization: load previous `aP_findmatch` result if 'done' hasn't changed.
        mov     ecx, [esp+(16*4)+v_cdd1_len] ; ECX = Length of candidate 1.
        mov     edx, [esp+(16*4)+v_cdd1_dist] ; EDX = Distance of candidate 1.
        mov     [esp+(16*4)+v_cdd0_len], ecx ; Store in candidate 0.
        mov     [esp+(16*4)+v_cdd0_dist], edx ; Store in candidate 0.
        jmp     short .chk_cdd0         ; Jump to check candidate 0.

@@:
        ; Call aP_findmatch to find the best match for the current input position.
        mov     eax, [ebp+aP_input]     ; EAX = Current input pointer.
        lea     ecx, [esp+(16*4)+v_cdd0_len] ; ECX = Pointer to candidate 0 structure.
        mov     edx, [esp+(16*4)+a_len] ; EDX = Total source length.
        sub     edx, esi                ; EDX = Remaining bytes.
        push    edx esi eax ecx         ; Push arguments: (remain, done, input_ptr, cdd0_ptr).
        call    aP_findmatch            ; Call findmatch.
; Current ESP is now ESP+(16*4).

 .chk_cdd0:
        cmp     dword [esp+(16*4)+v_cdd0_len], 2 ; Check if candidate 0 length is less than 2.
        jl      .shortcdd               ; If yes, it's a short candidate, handle as literal.
        ; Candidate 0 length >= 2.
        mov     eax, [ebp+aP_R0]        ; EAX = Previous distance (aP_R0).
        cmp     [esp+(16*4)+v_cdd0_dist], eax ; Compare candidate 0 distance with aP_R0.
        jnz     short .fm_cdd1          ; If different, proceed to find candidate 1.

        ; Same as last distance.
        cmp     edi, 1                  ; Compare EDI (remaining bytes) with 1.
        jbe     .p_check_length         ; If EDI <= 1, jump to length check.

        mov     ebx, [esp+(16*4)+v_cdd3_dist] ; EBX = Distance of candidate 3.
        cmp     ebx, eax                ; Compare candidate 3 distance with aP_R0.
        jz      .p_check_length         ; If same, jump to length check.

        ; Calculate literal score.
        mov     eax, [esp+(16*4)+idx_cdd] ; EAX = idx_cdd.
        mov     edx, esi                ; EDX = done.
        mov     ecx, edi                ; ECX = remaining.
        sub     edx, ecx                ; EDX = done - remaining.
        call    aP_getLITERALscore      ; Calculate literal score. Returns score in EAX.

        mov     [esp+(16*4)+v_bakscore], eax ; Save literal score in v_bakscore.

        ; Calculate codepair score for candidate 3.
        mov     edx, edi                ; EDX = remaining.
        mov     eax, ebx                ; EAX = candidate 3 distance.
        call    aP_getCODEPAIRscore     ; Calculate codepair score. Returns score in EAX.

        cmp     eax, [esp+(16*4)+v_bakscore] ; Compare codepair score with literal score.
        jge     .p_check_length         ; If codepair score >= literal score, jump to length check.

        mov     eax, ebx                ; EAX = candidate 3 distance.

        cmp     eax, d_1280             ; Compare distance with 1280.
        jl      short @F                ; If less, jump.

        cmp     edi, 2                  ; Compare remaining with 2.
        jz      .p_check_length         ; If equal, jump to length check.

@@:
        cmp     eax, d_32000            ; Compare distance with 32000.
        jl      short .fm_cdd1          ; If less, proceed to find candidate 1.

        cmp     edi, 3                  ; Compare remaining with 3.
        jz      .p_check_length         ; If equal, jump to length check.

 .fm_cdd1:
        ; Find candidate 1 (at input+1).
        mov     ebx, [esp+(16*4)+a_len] ; EBX = Total source length.
        sub     ebx, esi                ; EBX = Remaining bytes.
        mov     [esp+(16*4)+v_bakscore], ebx ; Save remaining bytes.

        mov     eax, [ebp+aP_input]     ; EAX = Current input pointer.
        inc     eax                     ; Advance input pointer by 1.
        lea     ecx, [esp+(16*4)+v_cdd1_len] ; ECX = Pointer to candidate 1 structure.
        lea     edx, [ebx-1]            ; EDX = Remaining bytes - 1.
        push    edx                     ; Push (remain - 1).
; Current ESP is now ESP+(17*4).
        lea     edx, [esi+1]            ; EDX = done + 1.
        mov     [esp+(17*4)+v_bakdone], edx ; Backup candidate for speed up.
        push    edx eax ecx             ; Push arguments: (done+1, input_ptr+1, cdd1_ptr).
        call    aP_findmatch            ; Call findmatch.

        ; Check_CodePair for candidate 0 and candidate 1.
        lea     eax, [esp+(16*4)+v_cdd0_len] ; EAX = Pointer to candidate 0.
        lea     edx, [esp+(16*4)+v_cdd1_len] ; EDX = Pointer to candidate 1.
        push    0 edi edx eax           ; Push arguments: (mode=0, remaining, cdd1_ptr, cdd0_ptr).
        call    Check_CodePair          ; Call Check_CodePair. Returns 0 or 1 in EAX.
        mov     [esp+(16*4)+v_LiteralLoop], eax ; Save result in v_LiteralLoop.

        test    edi, edi                ; Test remaining bytes.
        jnz     short @F                ; If not zero, jump.

        mov     ecx, [esp+(16*4)+v_cdd0_len] ; ECX = Length of candidate 0.
        cmp     [esp+(16*4)+v_cdd1_len], ecx ; Compare length of candidate 1 with candidate 0.
        jge     short @F                ; If CDD1_Len >= CDD0_Len, jump.

        ; Calculate codepair score for candidate 1.
        mov     edx, [esp+(16*4)+v_cdd1_len] ; EDX = Length of candidate 1.
        mov     eax, [esp+(16*4)+v_cdd1_dist] ; EAX = Distance of candidate 1.
        call    aP_getCODEPAIRscore     ; Calculate codepair score. Returns score in EAX.

        mov     ebx, eax                ; EBX = Codepair score for candidate 1.

        ; Calculate literal score for 1 byte.
        mov     eax, [ebp+aP_input]     ; EAX = Current input pointer.
        mov     edx, esi                ; EDX = done.
        mov     ecx, 1                  ; ECX = length 1.
        call    aP_getLITERALscore      ; Calculate literal score. Returns score in EAX.

        lea     ebx, [eax+ebx+1]        ; EBX = (literal score + codepair score + 1).

        ; Calculate codepair score for candidate 0.
        mov     edx, [esp+(16*4)+v_cdd0_len] ; EDX = Length of candidate 0.
        mov     eax, [esp+(16*4)+v_cdd0_dist] ; EAX = Distance of candidate 0.
        call    aP_getCODEPAIRscore     ; Calculate codepair score. Returns score in EAX.

        cmp     ebx, eax                ; Compare (CDD1_score + Literal_score + 1) with CDD0_score.
        mov     ebx, [esp+(16*4)+v_bakscore] ; Restore v_bakscore.
        jg      short .fm_cdd2          ; If greater, proceed to find candidate 2.

@@:
        cmp     dword [esp+(16*4)+v_LiteralLoop], 0 ; Check result of Check_CodePair.
        jnz     .p_check_cp             ; If non-zero (literal preferred), jump to check codepair.

 .fm_cdd2:
        ; Find candidate 2 (at input+2).
        cmp     dword [esp+(16*4)+v_cdd0_len], 2 ; Check if candidate 0 length is less than or equal to 2.
        jle     short .p_check_length   ; If yes, jump to length check.

        mov     eax, [ebp+aP_input]     ; EAX = Current input pointer.
        add     eax, 2                  ; Advance input pointer by 2.
        lea     ecx, [esp+(16*4)+v_cdd2_len] ; ECX = Pointer to candidate 2 structure.
        lea     edx, [ebx-2]            ; EDX = Remaining bytes - 2.
        push    edx                     ; Push (remain - 2).
        lea     edx, [esi+2]            ; EDX = done + 2.
        push    edx eax ecx             ; Push arguments: (done+2, input_ptr+2, cdd2_ptr).
        call    aP_findmatch            ; Call findmatch.

        ; Check_CodePair for candidate 0 and candidate 2 (mode 1).
        lea     eax, [esp+(16*4)+v_cdd0_len] ; EAX = Pointer to candidate 0.
        lea     edx, [esp+(16*4)+v_cdd2_len] ; EDX = Pointer to candidate 2.
        push    1 edi edx eax           ; Push arguments: (mode=1, remaining, cdd2_ptr, cdd0_ptr).
        call    Check_CodePair          ; Call Check_CodePair. Returns 0 or 1 in EAX.
        test    eax, eax                ; Test result.
        jnz     .p_check_cp             ; If non-zero (literal preferred), jump to check codepair.

        cmp     dword [esp+(16*4)+v_cdd0_len], 3 ; Check if candidate 0 length is less than or equal to 3.
        jle     short .p_check_length   ; If yes, jump to length check.

        ; Find candidate 3 (at input+3).
        mov     eax, [ebp+aP_input]     ; EAX = Current input pointer.
        add     eax, 3                  ; Advance input pointer by 3.
        lea     ecx, [esp+(16*4)+v_cdd2_len] ; ECX = Pointer to candidate 2 structure (reused).
        lea     ebx, [ebx-3]            ; EBX = Remaining bytes - 3.
        lea     edx, [esi+3]            ; EDX = done + 3.
        push    ebx edx eax ecx         ; Push arguments: (remain-3, done+3, input_ptr+3, cdd2_ptr).
        call    aP_findmatch            ; Call findmatch.

        ; Check_CodePair for candidate 0 and candidate 2 (mode 1).
        lea     eax, [esp+(16*4)+v_cdd0_len] ; EAX = Pointer to candidate 0.
        lea     edx, [esp+(16*4)+v_cdd2_len] ; EDX = Pointer to candidate 2.
        push    1 edi edx eax           ; Push arguments: (mode=1, remaining, cdd2_ptr, cdd0_ptr).
        call    Check_CodePair          ; Call Check_CodePair. Returns 0 or 1 in EAX.
        test    eax, eax                ; Test result.
        jnz     .p_check_cp             ; If non-zero (literal preferred), jump to check codepair.

 .p_check_length:
        cmp     edi, 1                  ; Compare remaining bytes with 1.
        jbe     .p_1_outlit             ; If remaining <= 1, output literal.

        mov     eax, [esp+(16*4)+a_len] ; EAX = Total source length.
        sub     eax, esi                ; EAX = (total length - done).
        add     eax, edi                ; EAX = (total length - done + remaining).
        cmp     eax, edi                ; Compare EAX with remaining.
        jbe     @F                      ; If EAX <= remaining, jump.
        mov     eax, edi                ; EAX = remaining.
@@:
        mov     edx, [esp+(16*4)+idx_cdd] ; EDX = idx_cdd.
        lea     ecx, [esp+(16*4)+v_cdd2_len] ; ECX = Pointer to candidate 2 structure.
        mov     ebx, esi                ; EBX = done.
        sub     ebx, edi                ; EBX = done - remaining.
        mov     [esp+(16*4)+v_LiteralLoop], ebx ; Save in v_LiteralLoop.
        push    eax ebx edx ecx         ; Push arguments: (EAX, EBX, EDX, ECX).
        call    aP_findmatch            ; Call findmatch.

        cmp     [esp+(16*4)+v_cdd2_len], edi ; Compare candidate 2 length with remaining.
        jb      short @F                ; If less, jump.

        ; Calculate codepair score for candidate 2.
        mov     eax, [esp+(16*4)+v_cdd2_dist] ; EAX = Distance of candidate 2.
        mov     edx, edi                ; EDX = remaining.
        call    aP_getCODEPAIRscore     ; Calculate codepair score. Returns score in EAX.

        mov     ebx, eax                ; EBX = Codepair score.

        ; Calculate codepair score for candidate 3.
        mov     eax, [esp+(16*4)+v_cdd3_dist] ; EAX = Distance of candidate 3.
        mov     edx, edi                ; EDX = remaining.
        call    aP_getCODEPAIRscore     ; Calculate codepair score. Returns score in EAX.

        cmp     eax, ebx                ; Compare scores.
        mov     ebx, [esp+(16*4)+v_LiteralLoop] ; Restore v_LiteralLoop.
        jle     short @F                ; If EAX <= EBX, jump.

        ; Update candidate 3 with candidate 2's values.
        mov     ecx, [esp+(16*4)+v_cdd2_len] ; ECX = Length of candidate 2.
        mov     eax, [esp+(16*4)+v_cdd2_dist] ; EAX = Distance of candidate 2.
        mov     [esp+(16*4)+v_cdd3_len], ecx ; Store length in candidate 3.
        mov     [esp+(16*4)+v_cdd3_dist], eax ; Store distance in candidate 3.

@@:
        ; Calculate literal score.
        mov     eax, [esp+(16*4)+idx_cdd] ; EAX = idx_cdd.
        mov     edx, ebx                ; EDX = v_LiteralLoop.
        mov     ecx, edi                ; ECX = remaining.
        call    aP_getLITERALscore      ; Calculate literal score. Returns score in EAX.

        mov     [esp+(16*4)+v_bakscore], eax ; Save literal score.

        ; Calculate codepair score for candidate 3.
        mov     eax, [esp+(16*4)+v_cdd3_dist] ; EAX = Distance of candidate 3.
        mov     edx, edi                ; EDX = remaining.
        call    aP_getCODEPAIRscore     ; Calculate codepair score. Returns score in EAX.

        mov     ebx, eax                ; EBX = Codepair score.

        cmp     eax, [esp+(16*4)+v_bakscore] ; Compare codepair score with literal score.
        jge     short .p_1_outlit       ; If greater or equal, output literal.

        mov     ecx, [esp+(16*4)+v_cdd0_dist] ; ECX = Distance of candidate 0.
        cmp     ecx, [ebp+aP_R0]        ; Compare with aP_R0.
        jnz     short @F                ; If different, jump.

        ; Same as last distance.
        mov     edx, [esp+(16*4)+v_cdd0_len] ; EDX = Length of candidate 0.
        lea     eax, [ecx+1]            ; EAX = (distance + 1).
        call    aP_getCODEPAIRscore     ; Calculate codepair score. Returns score in EAX.

        add     eax, ebx                ; EAX = (codepair score + EBX).
        mov     [esp+(16*4)+v_LiteralLoop], eax ; Save in v_LiteralLoop.

        ; Calculate codepair score for candidate 0.
        mov     edx, [esp+(16*4)+v_cdd0_len] ; EDX = Length of candidate 0.
        mov     eax, [esp+(16*4)+v_cdd0_dist] ; EAX = Distance of candidate 0.
        call    aP_getCODEPAIRscore     ; Calculate codepair score. Returns score in EAX.

        add     eax, [esp+(16*4)+v_bakscore] ; EAX = (codepair score + literal score).
        cmp     eax, [esp+(16*4)+v_LiteralLoop] ; Compare scores.
        jle     short .p_1_outlit       ; If less or equal, output literal.

@@:
        mov     eax, [esp+(16*4)+v_cdd3_dist] ; EAX = Distance of candidate 3.
        cmp     eax, [ebp+aP_R0]        ; Compare with aP_R0.
        jnz     short @F                ; If different, jump.

        cmp     dword [ebp+aP_f_R0], 0  ; Check aP_f_R0 flag.
        jz      short .p_1_outCP        ; If zero, output codepair.

; aP_f_R0 == 1.
@@:
        cmp     eax, d_32000            ; Compare distance with 32000.
        jl      short .p_1_outCP        ; If less, output codepair.

        cmp     edi, 3                  ; Compare remaining with 3.
        jbe     short .p_1_outlit       ; If less or equal, output literal.

 .p_1_outCP:
        ; Found match, output codepair.
        mov     edx, edi                ; EDX = remaining (length).
        call    aP_outputCODEPAIR       ; Call outputCODEPAIR.
        xor     edi, edi                ; EDI = 0 (no remaining literals to output).

 .p_1_outlit:
        test    edi, edi                ; Test EDI.
        jz      .p_zerolength           ; If zero, jump to zero length.

        ; Found no match, output literal.
        mov     ebx, [esp+(16*4)+idx_cdd] ; EBX = idx_cdd.
@@:
        mov     eax, ebx                ; EAX = index.
        mov     edx, esi                ; EDX = done.
        sub     edx, edi                ; EDX = done - remaining (distance).
        call    aP_outputLITERAL        ; Call outputLITERAL.
        inc     ebx                     ; Advance index.
        dec     edi                     ; Decrement remaining.
        jnz     short @B                ; If not zero, loop.

        mov     [esp+(16*4)+idx_cdd], ebx ; Save updated idx_cdd.

 .p_zerolength:
        ; EDI == 0.
        mov     ebx, [esp+(16*4)+v_cdd0_len] ; EBX = Length of candidate 0.
        cmp     ebx, 3                  ; Compare length with 3.
        jg      .found_cdd0_ebx         ; If greater, jump to found candidate 0.

        ; v_cdd0_len <= 3.
        ; Calculate literal score.
        mov     eax, [ebp+aP_input]     ; EAX = Current input pointer.
        mov     edx, esi                ; EDX = done.
        mov     ecx, ebx                ; ECX = length.
        call    aP_getLITERALscore      ; Calculate literal score. Returns score in EAX.

        mov     [esp+(16*4)+v_bakscore], eax ; Save literal score.

        ; Calculate codepair score for candidate 0.
        mov     eax, [esp+(16*4)+v_cdd0_dist] ; EAX = Distance of candidate 0.
        mov     edx, ebx                ; EDX = length.
        call    aP_getCODEPAIRscore     ; Calculate codepair score. Returns score in EAX.

        cmp     eax, [esp+(16*4)+v_bakscore] ; Compare codepair score with literal score.
        jg      short .chk_litloop      ; If greater, jump to check literal loop.

        mov     eax, [esp+(16*4)+v_cdd0_dist] ; EAX = Distance of candidate 0.
        cmp     eax, [ebp+aP_R0]        ; Compare with aP_R0.
        jnz     short @F                ; If different, jump.

        cmp     dword [ebp+aP_f_R0], 0  ; Check aP_f_R0 flag.
        jz      short .p_outCP_         ; If zero, output codepair.

; aP_f_R0 == 1.
@@:
        cmp     eax, d_1280             ; Compare distance with 1280.
        jl      short @F                ; If less, jump.

        cmp     ebx, 2                  ; Compare length with 2.
        jz      short .chk_litloop      ; If equal, jump to check literal loop.

@@:
        cmp     eax, d_32000            ; Compare distance with 32000.
        jl      short .p_outCP_         ; If less, output codepair.

 .chk_litloop:
        mov     [esp+(16*4)+v_LiteralLoop], ebx ; Save length in v_LiteralLoop.
        test    ebx, ebx                ; Test length.
        jz      short .advance_src      ; If zero, advance source.

@@:
        ; Found no match, output literal.
        mov     eax, [ebp+aP_input]     ; EAX = Current input pointer.
        mov     edx, esi                ; EDX = done.
        call    aP_outputLITERAL        ; Call outputLITERAL.
        inc     dword [ebp+aP_input]    ; Advance input pointer.
        dec     dword [esp+(16*4)+v_LiteralLoop] ; Decrement literal loop counter.
        jnz     short @B                ; If not zero, loop.

        jmp     short .advance_src      ; Jump to advance source.

 .found_cdd0_ebx:
        ; Found match, length=ebx, output codepair.
        mov     eax, [esp+(16*4)+v_cdd0_dist] ; EAX = Distance of candidate 0.

 .p_outCP_:
        ; Found match, output codepair.
        mov     edx, ebx                ; EDX = length.
        call    aP_outputCODEPAIR       ; Call outputCODEPAIR.

        add     [ebp+aP_input], ebx     ; Advance input pointer by match length.

 .advance_src:
        lea     esi, [esi+ebx-1]        ; ESI = ESI + (length - 1).
        jmp     short .going_on         ; Jump to common point.

;=======================================
 .p_check_cp:
        test    edi, edi                ; Test remaining bytes.
        jnz     short @F                ; If not zero, jump.

        mov     eax, [esp+(16*4)+v_cdd0_len] ; EAX = Length of candidate 0.
        mov     ecx, [esp+(16*4)+v_cdd0_dist] ; ECX = Distance of candidate 0.
        mov     edx, [ebp+aP_input]     ; EDX = Current input pointer.
        mov     [esp+(16*4)+v_cdd3_len], eax ; Store length in candidate 3.
        mov     [esp+(16*4)+v_cdd3_dist], ecx ; Store distance in candidate 3.
        mov     [esp+(16*4)+idx_cdd], edx ; Store input pointer in idx_cdd.

@@:
        inc     edi                     ; Increment remaining bytes.
        jmp     short @F                ; Jump.

 .shortcdd:
        test    edi, edi                ; Test remaining bytes.
        jnz     short @B

        ; Found no match, output literal.
        mov     eax, [ebp+aP_input]     ; EAX = Current input pointer.
        mov     edx, esi                ; EDX = done.
        call    aP_outputLITERAL        ; Call outputLITERAL.

@@:
        inc     dword [ebp+aP_input]    ; Advance input pointer.

 .going_on:
        test    edi, edi                ; Test remaining bytes.
        jz      .p_chk_mainloop         ; If zero, jump to main loop check.

        cmp     edi, [esp+(16*4)+v_cdd3_len] ; Compare remaining with length of candidate 3.
        jnz     .p_chk_mainloop         ; If different, jump to main loop check.

        mov     eax, [esp+(16*4)+a_len] ; EAX = Total source length.
        sub     eax, esi                ; EAX = (total length - done).
        add     eax, edi                ; EAX = (total length - done + remaining).
        cmp     eax, edi                ; Compare EAX with remaining.
        jbe     @F                      ; If EAX <= remaining, jump.
        mov     eax, edi                ; EAX = remaining.
@@:
        mov     edx, [esp+(16*4)+idx_cdd] ; EDX = idx_cdd.
        lea     ecx, [esp+(16*4)+v_cdd2_len] ; ECX = Pointer to candidate 2 structure.
        mov     ebx, esi                ; EBX = done.
        sub     ebx, edi                ; EBX = done - remaining.
        mov     [esp+(16*4)+v_LiteralLoop], ebx ; Save in v_LiteralLoop.
        push    eax ebx edx ecx         ; Push arguments.
        call    aP_findmatch            ; Call findmatch.

        cmp     [esp+(16*4)+v_cdd2_len], edi ; Compare candidate 2 length with remaining.
        jb      short @F                ; If less, jump.

        ; Calculate codepair score for candidate 2.
        mov     eax, [esp+(16*4)+v_cdd2_dist] ; EAX = Distance of candidate 2.
        mov     edx, edi                ; EDX = remaining.
        call    aP_getCODEPAIRscore     ; Calculate codepair score. Returns score in EAX.

        mov     ebx, eax                ; EBX = Codepair score.

        ; Calculate codepair score for candidate 3.
        mov     eax, [esp+(16*4)+v_cdd3_dist] ; EAX = Distance of candidate 3.
        mov     edx, edi                ; EDX = remaining.
        call    aP_getCODEPAIRscore     ; Calculate codepair score. Returns score in EAX.

        cmp     eax, ebx                ; Compare scores.
        mov     ebx, [esp+(16*4)+v_LiteralLoop] ; Restore v_LiteralLoop.
        jle     short @F                ; If EAX <= EBX, jump.

        ; Update candidate 3 with candidate 2's values.
        mov     ecx, [esp+(16*4)+v_cdd2_dist] ; ECX = Distance of candidate 2.
        mov     edx, [esp+(16*4)+v_cdd2_len] ; EDX = Length of candidate 2.
        mov     [esp+(16*4)+v_cdd3_dist], ecx ; Store distance in candidate 3.
        mov     [esp+(16*4)+v_cdd3_len], edx ; Store length in candidate 3.

@@:
        ; Calculate literal score.
        mov     eax, [esp+(16*4)+idx_cdd] ; EAX = idx_cdd.
        mov     edx, ebx                ; EDX = v_LiteralLoop.
        mov     ecx, edi                ; ECX = remaining.
        call    aP_getLITERALscore      ; Calculate literal score. Returns score in EAX.

        mov     ebx, eax                ; EBX = Literal score.

        ; Calculate codepair score for candidate 3.
        mov     eax, [esp+(16*4)+v_cdd3_dist] ; EAX = Distance of candidate 3.
        mov     edx, edi                ; EDX = remaining.
        call    aP_getCODEPAIRscore     ; Calculate codepair score. Returns score in EAX.

        cmp     eax, ebx                ; Compare codepair score with literal score.
        jge     short .p_2_outlit       ; If greater or equal, output literal.

        mov     eax, [esp+(16*4)+v_cdd3_dist] ; EAX = Distance of candidate 3.
        cmp     eax, [ebp+aP_R0]        ; Compare with aP_R0.
        jnz     short @F                ; If different, jump.

        cmp     dword [ebp+aP_f_R0], 0  ; Check aP_f_R0 flag.
        jz      short .p_2_outCP        ; If zero, output codepair.

@@:
        cmp     eax, d_32000            ; Compare distance with 32000.
        jl      short .p_2_outCP        ; If less, output codepair.

        cmp     edi, 3                  ; Compare remaining with 3.
        jbe     short .p_2_outlit       ; If less or equal, output literal.

 .p_2_outCP:
        ; Found match, output codepair.
        mov     edx, edi                ; EDX = remaining (length).
        call    aP_outputCODEPAIR       ; Call outputCODEPAIR.
        xor     edi, edi                ; EDI = 0 (no remaining literals to output).

 .p_2_outlit:
        test    edi, edi                ; Test EDI.
        jz      short .p_chk_mainloop   ; If zero, jump to main loop check.

        mov     ebx, [esp+(16*4)+idx_cdd] ; EBX = idx_cdd.
@@:
        ; Found no match, output literal.
        mov     eax, ebx                ; EAX = index.
        mov     edx, esi                ; EDX = done.
        sub     edx, edi                ; EDX = done - remaining (distance).
        call    aP_outputLITERAL        ; Call outputLITERAL.
        inc     ebx                     ; Advance index.
        dec     edi                     ; Decrement remaining.
        jnz     short @B                ; If not zero, loop.
        mov     [esp+(16*4)+idx_cdd], ebx ; Save updated idx_cdd.

 .p_chk_mainloop:
        inc     esi                     ; Advance 'done' counter.

        mov     eax, [esp+(16*4)+a_len] ; EAX = Total source length.
        dec     eax                     ; EAX = Total length - 1.
        cmp     esi, eax                ; Compare 'done' with (total length - 1).
        jb      .p_mainloop             ; If 'done' < (total length - 1), continue main loop.

;========================================================
 .end_of_packing:
        mov     edi, [esp+(16*4)+a_len] ; EDI = Total source length.
@@:
        ; Output any remaining literals at the end of the input.
        cmp     esi, edi                ; Compare 'done' with total length.
        jnb     short @F                ; If 'done' >= total length, no more literals.

        mov     eax, [ebp+aP_input]     ; EAX = Current input pointer.
        mov     edx, esi                ; EDX = done.
        call    aP_outputLITERAL        ; Call outputLITERAL.
        inc     dword [ebp+aP_input]    ; Advance input stream pointer.
        inc     esi                     ; Increment 'done' counter.
        jmp     @B                      ; Loop back.

@@:
        ; Output end-of-packing marker.
        push_Gamma_1                    ; Prefix '1' (not literal).
        push_Gamma_1                    ; Prefix '1' (not codepair).
        push_Gamma_0                    ; Prefix '0' (shortmatch).

        mov     ecx, [ebp+aP_tagcount]  ; ECX = Current tagcount.
        dec     ecx                     ; Decrement tagcount.
        mov     eax, [ebp+aP_gamma]     ; EAX = Current gamma byte address.

        ; Flush any remaining bits in the last gamma byte.
if AP_MODE
        shl     byte [eax], cl          ; Shift left to fill with zeros (MSB first).
else
        shr     byte [eax], cl          ; Shift right to fill with zeros (LSB first).
end if

        ; Manually output a zero byte to signify the end of the packed data.
        mov     eax, [ebp+aP_output]    ; EAX = Current output pointer.
        mov     [eax], ch               ; Write a zero byte (CH is 0).
        inc     eax                     ; Advance output pointer.
        mov     [ebp+aP_output], eax    ; Save updated output pointer.

;== Call back user routine =============
        mov     eax, [esp+(16*4)+a_cb]  ; EAX = Callback routine pointer.
        test    eax, eax                ; Test EAX.
        jz      short @F                ; If zero, skip callback.

        ; Prepare arguments for callback.
        mov     ecx, [esp+(16*4)+a_cbp] ; ECX = Callback parameter.
        push    ecx                     ; Push callback parameter.
; Current ESP is now ESP+(17*4).
        mov     edx, [ebp+aP_output]    ; EDX = Current output pointer.
        sub     edx, [esp+(17*4)+a_dst] ; EDX = Bytes written.
        mov     ecx, [ebp+aP_input]     ; ECX = Current input pointer.
        sub     ecx, [esp+(17*4)+a_src] ; ECX = Bytes read.
        push    edx ecx edi             ; Push arguments: (bytes_written, bytes_read, total_length).
        call    eax                     ; Call user callback routine.
        add     esp, 4*4                ; Remove 4 arguments from stack.

        test    eax, eax                ; Check callback return value.
        jnz     short @F                ; If non-zero, proceed to return packed size.

        mov     eax, esi                ; Return 'done' (ESI) as error code if callback aborts.
        jmp     short .p_end            ; Jump to end of packer.
@@:
;=======================================
; Return packed size.
        mov     eax, [ebp+aP_output]    ; EAX = Final output pointer.
        sub     eax, [esp+(16*4)+a_dst] ; EAX = (final output pointer - original destination) = packed size.

 .p_end:
        pop     ebx edi esi             ; Restore general-purpose registers.

        jmp     .p_ret                  ; Jump to common return point.

; ============== P U B L I C   R O U T I N E ================================
; _aP_workmem_size: Returns the required size of the working memory area.
;
; Output:
;   EAX = Required working memory size in bytes (0xA0000h).
public _aP_workmem_size as '_aP_workmem_size'
_aP_workmem_size:
        mov     eax, 0A0000h            ; Return 0xA0000h (655360 bytes) as the working memory size.
        retn                            ; Return from function.

; ============== P U B L I C   R O U T I N E ================================
; _aP_max_packed_size: Calculates the maximum possible size of the compressed data
; for a given uncompressed input size. This is an upper bound.
;
; Input:
;   [ESP+4] = Size of the uncompressed input data (arg_0).
;
; Output:
;   EAX = Maximum possible packed size.
public _aP_max_packed_size as '_aP_max_packed_size'
_aP_max_packed_size:
        mov     eax, [esp+4]            ; EAX = arg_0 (uncompressed size).
        mov     edx, eax                ; EDX = arg_0.
        shr     edx, 3                  ; EDX = arg_0 / 8.
        lea     eax, [eax+edx+64]       ; EAX = arg_0 + (arg_0 / 8) + 64.
                                        ; This formula provides a safe upper bound for the compressed size.
        retn                            ; Return from function.

; ============== P U B L I C   R O U T I N E ================================
; _aP_pack: Public entry point for the aPlib compression function.
; This function sets up the `aP_structure` on the stack and calls `The_Packer`.
;
; Input:
;   Arguments on stack:
;     a_src  = Pointer to the source (uncompressed) data stream.
;     a_dst  = Pointer to the destination (compressed) data stream.
;     a_len  = Length of the source data.
;     a_wmem = Pointer to the working memory area.
;     a_cb   = Pointer to a user-defined callback routine (can be NULL).
;     a_cbp  = Parameter for the user callback routine.
;
; Output:
;   EAX = Size of the packed data in bytes, or -1 (0xFFFFFFFF) on error.
public _aP_pack as '_aP_pack'
_aP_pack:
; Arguments passed on stack (relative to ESP before local var allocation):
a_src  = 4                      ; Source stream pointer.
a_dst  = 8                      ; Destination stream pointer.
a_len  = 0Ch                    ; Length of source data.
a_wmem = 10h                    ; Working memory area pointer.
a_cb   = 14h                    ; User callback routine pointer.
a_cbp  = 18h                    ; Callback parameter.

        sub     esp, sz_aPstruc ; Reserve space on the stack for the `aP_structure`.

        mov     eax, esp        ; EAX points to the newly allocated `aP_structure` on the stack.

        ; Push arguments for `The_Packer` onto the stack in reverse order.
        mov     ecx, [esp+sz_aPstruc+a_cbp] ; Load a_cbp.
        push    ecx             ; Push callback parameter.

        mov     ecx, [esp+sz_aPstruc+4+a_cb] ; Load a_cb.
        push    ecx             ; Push user callback routine.

        mov     ecx, [esp+sz_aPstruc+8+a_wmem] ; Load a_wmem.
        push    ecx             ; Push working memory area.

        mov     ecx, [esp+sz_aPstruc+12+a_len] ; Load a_len.
        push    ecx             ; Push length of source.

        mov     ecx, [esp+sz_aPstruc+16+a_dst] ; Load a_dst.
        push    ecx             ; Push destination stream.

        mov     ecx, [esp+sz_aPstruc+20+a_src] ; Load a_src.
        push    ecx             ; Push source stream.

        call    The_Packer      ; Call the main compression routine.
        add     esp, sz_aPstruc ; Deallocate the `aP_structure` from the stack.

        retn                    ; Return from function.
