; vecjmp.asm -- C[i] = A[i] + B[i], but laid out out of order with JMP
;
; Same result as vecadd.asm. The point is to exercise JMP on the real core:
;   - a FORWARD jump over a block of "poison" code that must never run
;   - a BACKWARD jump to the RET
; If JMP is broken, the kernel either falls into RET before storing
; (C stays 0xEE) or runs the poison STR (C becomes 0xAA). Either way
; tb_core fails.
;
; JMP is unconditional and applies to every lane at once (all lanes share
; one pc), so it can skip code but cannot make a loop that ends.
;
; Memory layout:  A at 0..7   B at 8..15   C at 16..23

    MUL   r0, %blockIdx, %blockDim   ; r0 = blockIdx * blockDim
    ADD   r0, r0, %threadIdx         ; r0 = i  (global thread id)
    CONST r1, 0                      ; &A[0]
    CONST r2, 8                      ; &B[0]
    CONST r3, 16                     ; &C[0]
    JMP   compute                    ; forward jump

finish:
    RET

poison:                              ; never executed
    ADD   r7, r3, r0                 ; r7 = &C[i]
    CONST r6, 0xAA
    STR   r7, r6                     ; C[i] = 0xAA  (would fail the test)

compute:
    ADD   r4, r1, r0                 ; r4 = &A[i]
    LDR   r4, r4                     ; r4 = A[i]
    ADD   r5, r2, r0                 ; r5 = &B[i]
    LDR   r5, r5                     ; r5 = B[i]
    ADD   r6, r4, r5                 ; r6 = A[i] + B[i]
    ADD   r7, r3, r0                 ; r7 = &C[i]
    STR   r7, r6                     ; C[i] = r6
    JMP   finish                     ; backward jump
