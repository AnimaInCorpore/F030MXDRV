        include "protocol.i"
        include "xbios.i"
        include "verbose.i"

        global  mxdrv_pdx_lookup
        global  mxdrv_pdx_start
        global  mxdrv_pdx_decode
        global  mxdrv_pdx_reset
        global  mxdrv_pdx_precache
        global  mxdrv_pdx_voice_start
        global  mxdrv_pdx_voice_stop
        global  mxdrv_pdx_voice_set_volume
        global  mxdrv_pdx_voice_volume
        global  mxdrv_pdx_set_pan
        global  mxdrv_pdx_active_mask
        global  mxdrv_pdx_mix_frame
        global  mxdrv_pdx_mix_block
        global  mxdrv_pdx_period_begin
        global  mxdrv_pdx_period_end
        global  mxdrv_pdx_period_cancel
        global  mxdrv_pdx_detect_table

PDX_SAMPLE_COUNT        equ     96
PDX_MAX_BANKS           equ     16
PDX_MAX_SAMPLES         equ     PDX_SAMPLE_COUNT*PDX_MAX_BANKS
PDX_TABLE_BYTES         equ     PDX_SAMPLE_COUNT*8

PDX_DECODER_POINTER     equ     0
PDX_DECODER_REMAINING   equ     4
PDX_DECODER_BYTE        equ     8
PDX_DECODER_NIBBLE      equ     9
PDX_DECODER_STEP        equ     10
PDX_DECODER_SIGNAL      equ     12
PDX_DECODER_BYTES       equ     14

PDX_VOICE_ACTIVE        equ     14
PDX_VOICE_RATE          equ     15
PDX_VOICE_VOLUME        equ     16
PDX_VOICE_NEXT_VALID    equ     17
PDX_VOICE_PHASE         equ     18
PDX_VOICE_CURRENT       equ     20
PDX_VOICE_NEXT          equ     22
PDX_VOICE_SCALED_CURRENT equ    24
PDX_VOICE_SCALED_NEXT   equ     28
PDX_VOICE_CACHE_PTR     equ     32
PDX_VOICE_CACHE_LEFT    equ     36
PDX_VOICE_PREVIOUS      equ     40              ; the sample before the current one (cached voices)
PDX_VOICE_BYTES         equ     44
PDX_VOICE_COUNT         equ     8
PDX_RESAMPLE_DENOMINATOR equ    3021
PDX_MIX_BLOCK_FRAMES    equ     DSP_RT_MIX_FRAME_COUNT
; Up to this many voices sounding together have their samples' steps placed inside
; the frame (PDX_STEPPED_PASS); more hold whole frames, for the 68030's time.
PDX_STEPPED_VOICES      equ     2

; Bytes left untouched below the TPA ceiling for the supervisor/user stack
; TOS parked there at process entry. The driver's call depth is shallow, so
; this is generous rather than measured.
PDX_STACK_MARGIN        equ     65536

; Basepage fields used to locate the free TPA tail.
PDX_BP_HITPA            equ     $04
PDX_BP_BSSBASE          equ     $18
PDX_BP_BSSLEN           equ     $1c


; \1.l to the signed 16-bit range.
PDX_CLAMP macro
        cmpi.l  #32767,\1
        ble.s   .low\@
        move.l  #32767,\1
.low\@:
        cmpi.l  #-32768,\1
        bge.s   .done\@
        move.l  #-32768,\1
.done\@:
        endm

; The d4.w+1 frames of a decoded voice (pdx_mix_cached_open), d6 = its current
; scaled sample: \1 label, \2 the store (move.l or add.l) to (\3)+, \4 = 1 for a
; gain, \5 = 1 to clamp, \6 where the voice ends, its last sample just stored.
PDX_CACHED_PASS macro
\1:
        \2  d6,(\3)+
        add.w   d3,d2
        bcc.s   \1_next
        subq.l  #1,d5
        bcs     \6
        sub.w   d0,d2
        move.w  (a0)+,d6
        ifne    \4
        muls.w  d1,d6
        asr.l   #8,d6
        asr.l   #4,d6
        else
        ext.l   d6
        endc
        ifne    \5
        PDX_CLAMP d6
        endc
\1_next:
        dbra    d4,\1
        endm

; The same with each sample's step at its own place inside a frame: the first
; frame of a sample is the one before it up to the step and the sample after it,
; phase / rate of the frame. (On whole frames a step comes up to a frame late,
; each by another amount: noise 28-33 dB under a voice between 300 Hz and 6 kHz,
; against 40-58 dB so.)
; in: a4 = the rate's weights (pdx_mix_stepped_open); d0 and d7 are scratch.
PDX_STEPPED_PASS macro
        move.w  d2,d7
        add.w   d0,d7                   ; the phase
        cmp.w   d3,d7
        bcc.s   \1
        move.w  d7,d2                   ; it starts on a sample's first frame
        addq.w  #1,d4
        move.w  -2(a0),d6
        move.w  PDX_VOICE_PREVIOUS(a2),d7
        bra.s   \1_step
\1:
        \2  d6,(\3)+
        add.w   d3,d2
        bcc.s   \1_next
        subq.l  #1,d5
        bcs     \6
        move.w  (a0)+,d6
        move.w  -4(a0),d7
\1_step:                                ; d6 = the sample, d7 = the one before it
        ext.l   d6
        ext.l   d7
        move.l  d6,d0
        sub.l   d7,d0
        asr.l   #1,d0                   ; (17 bits)
        muls.w  (a4,d2.w*2),d0
        subi.w  #PDX_RESAMPLE_DENOMINATOR,d2
        asr.l   #8,d0
        asr.l   #6,d0
        add.l   d7,d0
        ifne    \4
        muls.w  d1,d6
        asr.l   #8,d6
        asr.l   #4,d6
        muls.w  d1,d0
        asr.l   #8,d0
        asr.l   #4,d0
        endc
        ifne    \5
        PDX_CLAMP d6
        PDX_CLAMP d0
        endc
        dbra    d4,\1_first
        bra.s   \1_done
\1_first:
        \2  d0,(\3)+
        add.w   d3,d2                   ; (no crossing: a sample lasts two frames or more)
\1_next:
        dbra    d4,\1
\1_done:
        endm

; phase / rate in Q15 for every phase a sample can start with.
PDX_STEP_WEIGHTS macro
pdx_step_phase set 0
        rept    \1
        dc.w    (pdx_step_phase*32768)/\1
pdx_step_phase set pdx_step_phase+1
        endr
        endm

        text

; Resolve one raw PDX table entry against the copied bank.
; in:  d0.w = flat sample number (bank * 96 + note)
; out: d0.l = encoded byte length, a0 = first ADPCM byte
;      d0.l = 0 and a0 = 0 for an empty entry
;      d0.l = -1 and a0 = 0 for an invalid index/bank/entry
mxdrv_pdx_lookup:
        moveq   #0,d1
        move.w  d0,d1
        cmpi.w  #PDX_MAX_SAMPLES,d1
        bcc     pdx_lookup_error
        cmp.l   mxdrv_pdx_sample_count,d1
        bcc     pdx_lookup_error

        move.l  mxdrv_pdx_size,d2
        cmpi.l  #PDX_TABLE_BYTES,d2
        bcs     pdx_lookup_error

        lsl.l   #3,d1
        lea     mxdrv_pdx_buffer,a0
        lea     (a0,d1.l),a1
        move.l  4(a1),d0
        beq     pdx_lookup_empty

        move.l  (a1),d3
        move.l  mxdrv_pdx_sample_count,d4
        lsl.l   #3,d4
        cmp.l   d4,d3
        bcs     pdx_lookup_error
        cmp.l   d2,d3
        bhi     pdx_lookup_error

        move.l  d2,d1
        sub.l   d3,d1
        cmp.l   d1,d0
        bhi     pdx_lookup_error

        lea     mxdrv_pdx_buffer,a0
        adda.l  d3,a0
        rts

pdx_lookup_empty:
        suba.l  a0,a0
        moveq   #0,d0
        rts

pdx_lookup_error:
        suba.l  a0,a0
        moveq   #-1,d0
        rts

; Detect the number of 96-entry tables in a raw PDX bank. The first nonempty
; bank-0 record points at the end of the complete table area, which is a
; multiple of the historical 768-byte table width. Keep the result bounded
; so arbitrary data cannot turn into an unbounded table walk.
mxdrv_pdx_detect_table:
        move.l  #PDX_SAMPLE_COUNT,mxdrv_pdx_sample_count
        move.l  mxdrv_pdx_size,d2
        cmpi.l  #PDX_TABLE_BYTES,d2
        bcs     pdx_detect_table_done
        lea     mxdrv_pdx_buffer,a0
        moveq   #PDX_SAMPLE_COUNT-1,d7
pdx_detect_table_scan:
        move.l  4(a0),d0
        beq     pdx_detect_table_next
        move.l  (a0),d1
        cmpi.l  #PDX_TABLE_BYTES,d1
        bcs     pdx_detect_table_next
        cmp.l   d2,d1
        bhi     pdx_detect_table_next
        cmpi.l  #PDX_MAX_SAMPLES*8,d1
        bhi     pdx_detect_table_next

        ; DIVU leaves the remainder in the high word and quotient low.
        move.l  d1,d3
        divu.w  #PDX_TABLE_BYTES,d3
        moveq   #0,d4
        move.w  d3,d4
        swap    d3
        tst.w   d3
        bne     pdx_detect_table_next
        mulu.w  #PDX_SAMPLE_COUNT,d4
        move.l  d4,mxdrv_pdx_sample_count
        rts
pdx_detect_table_next:
        lea     8(a0),a0
        dbra    d7,pdx_detect_table_scan
pdx_detect_table_done:
        rts

; Start the single-voice reference decoder for one PDX entry. The MSM6258
; begins playback with signal=-2 and step=0 and consumes each byte low nibble
; first, matching MAME's X68000 device configuration.
; in:  d0.w = sample number
; out: d0.l = 0 on start, -1 for empty/invalid entries
mxdrv_pdx_start:
        lea     pdx_adpcm_reference_state,a2
        bra     pdx_decoder_start

; Initialize the decoder state at a2 for one PDX entry.
pdx_decoder_start:
        bsr     mxdrv_pdx_lookup
        tst.l   d0
        ble     pdx_start_error
        move.l  a0,PDX_DECODER_POINTER(a2)
        move.l  d0,PDX_DECODER_REMAINING(a2)
        clr.b   PDX_DECODER_NIBBLE(a2)
        clr.b   PDX_DECODER_BYTE(a2)
        clr.w   PDX_DECODER_STEP(a2)
        move.w  #-2,PDX_DECODER_SIGNAL(a2)
        moveq   #0,d0
        rts

pdx_start_error:
        clr.l   PDX_DECODER_REMAINING(a2)
        moveq   #-1,d0
        rts

; Decode one MSM6258 output sample.
; out: d0.l = signed 16-bit sample, d1.l = 1 while a sample was produced
;      d0.l = 0, d1.l = 0 after the encoded entry has ended
mxdrv_pdx_decode:
        lea     pdx_adpcm_reference_state,a2

; Decode from the state at a2. The step arithmetic scratches d3-d5, which
; callers legitimately hold across per-frame mixing — the PCM staging fill
; keeps its frame counter in d4, and an unsaved clobber here once let that
; loop run past its buffer into the MXDRV state block.
pdx_decoder_clock:
        movem.l d3-d5,-(sp)
        tst.b   PDX_DECODER_NIBBLE(a2)
        bne     pdx_decode_high

        tst.l   PDX_DECODER_REMAINING(a2)
        beq     pdx_decode_end
        movea.l PDX_DECODER_POINTER(a2),a0
        moveq   #0,d0
        move.b  (a0)+,d0
        move.l  a0,PDX_DECODER_POINTER(a2)
        subq.l  #1,PDX_DECODER_REMAINING(a2)
        move.b  d0,PDX_DECODER_BYTE(a2)
        andi.w  #$000f,d0
        move.b  #1,PDX_DECODER_NIBBLE(a2)
        bra     pdx_decode_nibble

pdx_decode_high:
        moveq   #0,d0
        move.b  PDX_DECODER_BYTE(a2),d0
        lsr.w   #4,d0
        clr.b   PDX_DECODER_NIBBLE(a2)

pdx_decode_nibble:
        moveq   #0,d2
        move.w  PDX_DECODER_STEP(a2),d2
        add.w   d2,d2
        lea     pdx_adpcm_steps(pc),a0
        move.w  (a0,d2.w),d3

        move.w  d3,d4
        lsr.w   #3,d4
        btst    #0,d0
        beq     pdx_decode_bit1
        move.w  d3,d5
        lsr.w   #2,d5
        add.w   d5,d4
pdx_decode_bit1:
        btst    #1,d0
        beq     pdx_decode_bit2
        move.w  d3,d5
        lsr.w   #1,d5
        add.w   d5,d4
pdx_decode_bit2:
        btst    #2,d0
        beq     pdx_decode_apply
        add.w   d3,d4

pdx_decode_apply:
        move.w  PDX_DECODER_SIGNAL(a2),d5
        btst    #3,d0
        bne     pdx_decode_negative
        add.w   d4,d5
        bra     pdx_decode_clamp_high
pdx_decode_negative:
        sub.w   d4,d5

pdx_decode_clamp_high:
        cmpi.w  #511,d5
        ble     pdx_decode_clamp_low
        move.w  #511,d5
pdx_decode_clamp_low:
        cmpi.w  #-512,d5
        bge     pdx_decode_store_signal
        move.w  #-512,d5
pdx_decode_store_signal:
        move.w  d5,PDX_DECODER_SIGNAL(a2)

        moveq   #0,d2
        move.b  d0,d2
        andi.w  #7,d2
        lea     pdx_adpcm_index_shift(pc),a0
        move.b  (a0,d2.w),d2
        ext.w   d2
        add.w   PDX_DECODER_STEP(a2),d2
        bpl     pdx_decode_clamp_step_high
        moveq   #0,d2
pdx_decode_clamp_step_high:
        cmpi.w  #48,d2
        ble     pdx_decode_store_step
        moveq   #48,d2
pdx_decode_store_step:
        move.w  d2,PDX_DECODER_STEP(a2)

        moveq   #0,d0
        move.w  d5,d0
        ext.l   d0
        lsl.l   #4,d0
        moveq   #1,d1
        movem.l (sp)+,d3-d5
        rts

pdx_decode_end:
        moveq   #0,d0
        moveq   #0,d1
        movem.l (sp)+,d3-d5
        rts

; Reset decoder and all eight PCM8-style voice slots.
mxdrv_pdx_reset:
        lea     pdx_adpcm_reference_state,a0
        moveq   #0,d0
        move.w  #(PDX_DECODER_BYTES+PDX_VOICE_COUNT*PDX_VOICE_BYTES+2)/2-1,d1 ; with pan/padding
pdx_reset_loop:
        move.w  d0,(a0)+
        dbra    d1,pdx_reset_loop
        rts

; Decode every PDX table entry into a linear cache once, right after a bank
; loads through call $03. This removes MSM6258 nibble decode from the
; realtime mixing path entirely: voice start and per-frame advance become
; bump-pointer reads into already-decoded samples (pdx_cache_start/
; pdx_cache_advance below), while pdx_decoder_start/pdx_decoder_clock stay
; exactly as they were for the exact conformance API and for building this
; cache itself, so the decode algorithm is never duplicated or changed.
;
; The cache needs exactly twice the loaded bank's byte count in samples:
; one sample per nibble, and the 96 entries cannot span more encoded bytes
; in total than the bank itself holds.
;
; That workspace comes from this program's own TPA, not from GEMDOS. A
; static worst-case reservation does not fit — Hatari's loader refuses the
; program outright once BSS grows by about a megabyte — and Malloc cannot
; serve it either, because a TOS process owns its whole TPA until it calls
; Mshrink and this driver never does, so Malloc returns 0 (not a negative
; error). Pexec already handed us everything between the end of BSS and the
; stack at the TPA ceiling, so the cache is placed there directly.
;
; If the bank is empty or the tail is too small, pdx_decoded_cache_ptr stays
; zero and pdx_cache_start/pdx_cache_advance fall back to decoding live from
; each voice's own MSM6258 state, exactly as before this cache existed. The
; only cost of that path is the CPU time the cache was meant to save.
mxdrv_pdx_precache:
        clr.l   pdx_decoded_used
        clr.l   pdx_decoded_capacity
        clr.l   pdx_decoded_cache_ptr

        VBV     vb_txt_precache,mxdrv_pdx_size
        move.l  mxdrv_pdx_size,d0
        beq     pdx_precache_clear_index
        move.l  d0,d1
        lsl.l   #2,d1                   ; bytes needed = size * 2 samples * 2 bytes
        move.l  mxdrv_basepage,d2
        beq     pdx_precache_clear_index
        movea.l d2,a0
        move.l  PDX_BP_BSSBASE(a0),d2
        add.l   PDX_BP_BSSLEN(a0),d2    ; first byte past our BSS
        addq.l  #7,d2
        andi.l  #-8,d2                  ; longword-safe alignment
        move.l  PDX_BP_HITPA(a0),d3
        subi.l  #PDX_STACK_MARGIN,d3    ; keep clear of the entry stack
        cmp.l   d2,d3
        bls     pdx_precache_clear_index
        sub.l   d2,d3                   ; bytes actually available
        cmp.l   d1,d3
        bcs     pdx_precache_clear_index

        move.l  d2,pdx_decoded_cache_ptr
        move.l  mxdrv_pdx_size,d0
        add.l   d0,d0
        move.l  d0,pdx_decoded_capacity  ; capacity in samples (words)

        ifd     VERBOSE_BOOT
        VB      vb_txt_cache_ptr
        move.l  pdx_decoded_cache_ptr,d0
        VBH
        VB      vb_txt_cache_cap
        move.l  pdx_decoded_capacity,d0
        VBH
        endc

        movea.l pdx_decoded_cache_ptr,a5
        moveq   #0,d6
pdx_precache_index:
        move.l  d6,d0
        lsl.l   #2,d0
        lea     pdx_decoded_offset,a3
        adda.l  d0,a3
        lea     pdx_decoded_count,a4
        adda.l  d0,a4
        move.l  pdx_decoded_used,(a3)
        clr.l   (a4)

        lea     pdx_precache_state,a2
        move.w  d6,d0
        bsr     pdx_decoder_start
        tst.l   d0
        bne     pdx_precache_next

pdx_precache_decode:
        move.l  pdx_decoded_used,d0
        cmp.l   pdx_decoded_capacity,d0
        bcc     pdx_precache_done_entry
        bsr     pdx_decoder_clock
        tst.l   d1
        beq     pdx_precache_done_entry
        move.w  d0,(a5)+
        addq.l  #1,pdx_decoded_used
        bra     pdx_precache_decode

pdx_precache_done_entry:
        move.l  pdx_decoded_used,d0
        sub.l   (a3),d0
        move.l  d0,(a4)

pdx_precache_next:
        addq.l  #1,d6
        cmp.l   mxdrv_pdx_sample_count,d6
        bcs     pdx_precache_index
        rts

; No bank loaded or the allocation failed: every entry decodes to nothing,
; which the realtime path already renders as silence.
pdx_precache_clear_index:
        VB      vb_txt_nocache
        lea     pdx_decoded_offset,a0
        moveq   #0,d0
        move.w  #PDX_MAX_SAMPLES*2-1,d1
pdx_precache_clear_index_loop:
        move.l  d0,(a0)+
        dbra    d1,pdx_precache_clear_index_loop
        rts

; Drop-in replacements for pdx_decoder_start/pdx_decoder_clock that read the
; cache mxdrv_pdx_precache built instead of running the MSM6258 algorithm.
; Same calling convention as the routines they replace, so every caller below
; only had to change which subroutine it invokes. With no cache available
; they tail into those very routines, so the voice decodes live from its own
; embedded decoder state and behaviour is identical either way.
; in: a2 = voice struct, d0.w = flat sample number (bank * 96 + note)
; out: d0.l = 0 on success, -1 for an empty/invalid entry
pdx_cache_start:
        moveq   #0,d1
        move.w  d0,d1
        cmpi.w  #PDX_MAX_SAMPLES,d1
        bcc     pdx_cache_start_error
        cmp.l   mxdrv_pdx_sample_count,d1
        bcc     pdx_cache_start_error
        tst.l   pdx_decoded_cache_ptr
        bne     pdx_cache_start_cached
        clr.l   PDX_VOICE_CACHE_PTR(a2) ; marks this voice as live-decoding
        bra     pdx_decoder_start
pdx_cache_start_cached:
        moveq   #0,d1
        move.w  d0,d1
        lsl.l   #2,d1
        lea     pdx_decoded_count,a0
        move.l  (a0,d1.l),d0
        tst.l   d0
        beq     pdx_cache_start_error
        move.l  d0,PDX_VOICE_CACHE_LEFT(a2)
        lea     pdx_decoded_offset,a0
        move.l  (a0,d1.l),d0
        add.l   d0,d0
        movea.l pdx_decoded_cache_ptr,a0
        adda.l  d0,a0
        move.l  a0,PDX_VOICE_CACHE_PTR(a2)
        moveq   #0,d0
        rts
pdx_cache_start_error:
        moveq   #-1,d0
        rts

; in: a2 = voice struct
; out: d0.l = signed 16-bit sample, d1.l = 1 while produced, 0 when exhausted
pdx_cache_advance:
        tst.l   PDX_VOICE_CACHE_PTR(a2)
        beq     pdx_decoder_clock       ; live-decoding voice
        tst.l   PDX_VOICE_CACHE_LEFT(a2)
        beq     pdx_cache_advance_done
        movea.l PDX_VOICE_CACHE_PTR(a2),a0
        move.w  (a0)+,d0
        ext.l   d0
        move.l  a0,PDX_VOICE_CACHE_PTR(a2)
        subq.l  #1,PDX_VOICE_CACHE_LEFT(a2)
        moveq   #1,d1
        rts
pdx_cache_advance_done:
        moveq   #0,d0
        moveq   #0,d1
        rts

; Start one codec-rate PDX voice.
; in: d0.w=voice 0-7, d1.w=sample 0-95, d2.w=rate 0-4,
;     d3.w=pan 1 left/2 right/3 both, d4.w=volume 0-15 (2 dB steps)
; out: d0.l=0 on success, -1 on invalid/empty input
mxdrv_pdx_voice_start:
        moveq   #0,d5
        move.w  d0,d5
        cmpi.w  #PDX_VOICE_COUNT,d5
        bcc     pdx_voice_error
        cmpi.w  #4,d2
        bhi     pdx_voice_error
        cmpi.w  #1,d3
        bcs     pdx_voice_error
        cmpi.w  #3,d3
        bhi     pdx_voice_error
        cmpi.w  #15,d4
        bhi     pdx_voice_error
        bsr     pdx_period_sync

        mulu.w  #PDX_VOICE_BYTES,d5
        lea     pdx_voices,a2
        adda.l  d5,a2
        movem.l d2-d4,-(sp)
        move.w  d1,d0
        bsr     pdx_cache_start
        movem.l (sp)+,d2-d4
        tst.l   d0
        bne     pdx_voice_state_error

        move.b  d2,PDX_VOICE_RATE(a2)
        move.b  d4,PDX_VOICE_VOLUME(a2)
        clr.w   PDX_VOICE_PHASE(a2)
        clr.w   PDX_VOICE_PREVIOUS(a2)
        move.b  d3,pdx_pcm_pan
        bsr     pdx_cache_advance
        tst.l   d1
        beq     pdx_voice_state_error
        move.w  d0,PDX_VOICE_CURRENT(a2)
        bsr     pdx_cache_advance
        tst.l   d1
        beq     pdx_voice_single_sample
        move.w  d0,PDX_VOICE_NEXT(a2)
        move.b  #1,PDX_VOICE_NEXT_VALID(a2)
        bra     pdx_voice_started
pdx_voice_single_sample:
        move.w  PDX_VOICE_CURRENT(a2),PDX_VOICE_NEXT(a2)
        clr.b   PDX_VOICE_NEXT_VALID(a2)
pdx_voice_started:
        bsr     pdx_mix_rescale_voice
        move.b  #1,PDX_VOICE_ACTIVE(a2)
        moveq   #0,d0
        rts

pdx_voice_state_error:
        clr.b   PDX_VOICE_ACTIVE(a2)
pdx_voice_error:
        moveq   #-1,d0
        rts

; Stop one PDX voice.
; in: d0.w=voice 0-7
mxdrv_pdx_voice_stop:
        moveq   #0,d1
        move.w  d0,d1
        cmpi.w  #PDX_VOICE_COUNT,d1
        bcc     pdx_voice_error
        bsr     pdx_period_sync
        mulu.w  #PDX_VOICE_BYTES,d1
        lea     pdx_voices,a0
        adda.l  d1,a0
        clr.b   PDX_VOICE_ACTIVE(a0)
        clr.b   PDX_VOICE_NEXT_VALID(a0)
        clr.w   PDX_VOICE_CURRENT(a0)
        clr.w   PDX_VOICE_NEXT(a0)
        clr.l   PDX_VOICE_SCALED_CURRENT(a0)
        clr.l   PDX_VOICE_SCALED_NEXT(a0)
        clr.l   PDX_VOICE_CACHE_PTR(a0)
        clr.l   PDX_VOICE_CACHE_LEFT(a0)
        moveq   #0,d0
        rts

; Update/query one voice's PCM8 gain without restarting its ADPCM decoder.
; set in: d0.w=voice 0-7, d1.w=volume 0-15; out: d0.l=0/-1
mxdrv_pdx_voice_set_volume:
        moveq   #0,d2
        move.w  d0,d2
        cmpi.w  #PDX_VOICE_COUNT,d2
        bcc     pdx_voice_error
        cmpi.w  #15,d1
        bhi     pdx_voice_error
        bsr     pdx_period_sync
        mulu.w  #PDX_VOICE_BYTES,d2
        lea     pdx_voices,a0
        adda.l  d2,a0
        move.b  d1,PDX_VOICE_VOLUME(a0)
        movea.l a0,a2
        bsr     pdx_mix_rescale_voice
        moveq   #0,d0
        rts

; in: d0.w=voice 0-7; out: d0.l=volume 0-15, or -1
mxdrv_pdx_voice_volume:
        moveq   #0,d1
        move.w  d0,d1
        cmpi.w  #PDX_VOICE_COUNT,d1
        bcc     pdx_voice_error
        mulu.w  #PDX_VOICE_BYTES,d1
        lea     pdx_voices,a0
        adda.l  d1,a0
        moveq   #0,d0
        move.b  PDX_VOICE_VOLUME(a0),d0
        rts

; PCM8's hardware pan is common to all channels.
; in: d0.w=1 left, 2 right, 3 both
mxdrv_pdx_set_pan:
        cmpi.w  #1,d0
        bcs     pdx_voice_error
        cmpi.w  #3,d0
        bhi     pdx_voice_error
        move.b  d0,pdx_pcm_pan
        moveq   #0,d0
        rts

; Return one bit per active PDX voice.
mxdrv_pdx_active_mask:
        lea     pdx_voices,a0
        moveq   #0,d0
        moveq   #1,d1
        moveq   #PDX_VOICE_COUNT-1,d2
pdx_active_mask_loop:
        tst.b   PDX_VOICE_ACTIVE(a0)
        beq     pdx_active_mask_next
        or.w    d1,d0
pdx_active_mask_next:
        lsl.w   #1,d1
        lea     PDX_VOICE_BYTES(a0),a0
        dbra    d2,pdx_active_mask_loop
        rts

; Mix one Falcon codec frame from all active voices. Each voice holds its
; cached MSM6258 point while the exact source clocks remain governed by the
; common 3021-phase rate accumulator. Production adds the two-tap FIR on DSP.
; out: d0.l=left signed 16-bit sample, d1.l=right signed 16-bit sample
mxdrv_pdx_mix_frame:
        moveq   #0,d6                  ; mono accumulator before hardware pan
        lea     pdx_voices,a2
        moveq   #PDX_VOICE_COUNT-1,d7
pdx_mix_voice_loop:
        tst.b   PDX_VOICE_ACTIVE(a2)
        beq     pdx_mix_next_voice

        moveq   #0,d2
        move.w  PDX_VOICE_PHASE(a2),d2
        bsr     pdx_mix_scaled_current
        add.l   d0,d6

        moveq   #0,d1
        move.b  PDX_VOICE_RATE(a2),d1
        add.w   d1,d1
        lea     pdx_rate_phase(pc),a0
        add.w   (a0,d1.w),d2
        cmpi.w  #PDX_RESAMPLE_DENOMINATOR,d2
        bcs     pdx_mix_store_phase
        subi.w  #PDX_RESAMPLE_DENOMINATOR,d2
        move.w  d2,PDX_VOICE_PHASE(a2)
        bsr     pdx_mix_advance_source
        tst.l   d1
        beq     pdx_mix_end_voice
        bra     pdx_mix_next_voice

pdx_mix_store_phase:
        move.w  d2,PDX_VOICE_PHASE(a2)
        bra     pdx_mix_next_voice

pdx_mix_end_voice:
        clr.b   PDX_VOICE_ACTIVE(a2)
        clr.b   PDX_VOICE_NEXT_VALID(a2)
        clr.w   PDX_VOICE_CURRENT(a2)
        clr.w   PDX_VOICE_NEXT(a2)
        clr.l   PDX_VOICE_SCALED_CURRENT(a2)
        clr.l   PDX_VOICE_SCALED_NEXT(a2)
        clr.l   PDX_VOICE_CACHE_PTR(a2)
        clr.l   PDX_VOICE_CACHE_LEFT(a2)

pdx_mix_next_voice:
        lea     PDX_VOICE_BYTES(a2),a2
        dbra    d7,pdx_mix_voice_loop

        cmpi.l  #32767,d6
        ble     pdx_mix_clamp_low
        move.l  #32767,d6
pdx_mix_clamp_low:
        cmpi.l  #-32768,d6
        bge     pdx_mix_pan
        move.l  #-32768,d6

pdx_mix_pan:
        moveq   #0,d0
        moveq   #0,d1
        moveq   #0,d2
        move.b  pdx_pcm_pan,d2
        btst    #0,d2
        beq     pdx_mix_right
        move.l  d6,d0
pdx_mix_right:
        btst    #1,d2
        beq     pdx_mix_done
        move.l  d6,d1
pdx_mix_done:
        rts

; Render one complete production PCM period into the host-port staging area.
; The PCM8 pan register is global, so the realtime wire format carries it once
; followed by 512 mono samples instead of expanding every frame to left/right
; on the 68030. Walking voices outside frames also avoids seven inactive-slot
; tests per frame. The stream holds each sample on its exact clock, as the chip
; does, with the step inside its frame (PDX_STEPPED_PASS) while no more than
; PDX_STEPPED_VOICES sound; the DSP-side receive filter suppresses its strongest
; images without taxing the 68030.
; in: a3 = longword-aligned destination
; out: [a3] = pan (0-3), followed by DSP_RT_MIX_FRAME_COUNT signed samples
; out: d0.l = payload words written (the pan word plus any samples)
mxdrv_pdx_mix_block:
        ; Count active voices once. No voice emits silence directly; one voice
        ; (the normal legacy-ADPCM case) can render and saturate straight into
        ; the wire payload. Only true PCM8 overlap needs the three-pass clear,
        ; accumulate, and saturating-store path below.
        lea     pdx_voices,a2
        moveq   #PDX_VOICE_COUNT-1,d1
        moveq   #0,d5
pdx_mix_block_silence_test:
        tst.b   PDX_VOICE_ACTIVE(a2)
        beq     pdx_mix_block_silence_next
        addq.w  #1,d5
        movea.l a2,a0
pdx_mix_block_silence_next:
        lea     PDX_VOICE_BYTES(a2),a2
        dbra    d1,pdx_mix_block_silence_test
        moveq   #0,d0
        move.b  pdx_pcm_pan,d0
        tst.w   d5
        bne     pdx_mix_block_active
        ; A silent period sends no sample words at all: the pan word's silent
        ; flag tells the DSP to produce the block those 512 zeros would have
        ; produced, filter tail included. That spares this side the zero fill
        ; and the 512-word paced blast, and the DSP its per-word receive loop;
        ; an FM-only song never pays for PCM it does not play.
        bset    #DSP_RT_PCM_SILENT_BIT,d0
        move.l  d0,(a3)+
        moveq   #1,d0
        rts

pdx_mix_block_active:
        move.l  d0,(a3)+
        move.w  #PDX_MIX_BLOCK_FRAMES,pdx_mix_frames
        bsr     pdx_mix_block_voices
        move.l  #DSP_RT_PCM_WORD_COUNT,d0
        rts

; The production player's period, rendered while its sequencer ticks run: a tick
; that changes a voice first has the voices rendered as they are up to its own
; 32-frame block (mxdrv_ym_stamp), so a PCM note starts and ends on the block
; its FM writes land on.
; in: a3 = the pan word's place, DSP_RT_MIX_FRAME_COUNT sample longwords after it
mxdrv_pdx_period_begin:
        move.l  a3,pdx_period_base
        clr.w   pdx_period_frames
        clr.b   pdx_period_sounding
        move.b  #1,pdx_period_open
        rts

mxdrv_pdx_period_cancel:
        clr.b   pdx_period_open
        rts

; The rest of the period and its pan word.
; out: d0.l = payload words at the pan word's place (1 for a silent period)
mxdrv_pdx_period_end:
        movem.l d1-d7/a0-a3,-(sp)
        move.w  #PDX_MIX_BLOCK_FRAMES,d0
        bsr     pdx_period_render
        clr.b   pdx_period_open
        movea.l pdx_period_base,a3
        moveq   #0,d1
        move.b  pdx_pcm_pan,d1
        move.l  #DSP_RT_PCM_WORD_COUNT,d0
        tst.b   pdx_period_sounding
        bne.s   pdx_period_end_pan
        bset    #DSP_RT_PCM_SILENT_BIT,d1       ; (see mxdrv_pdx_mix_block)
        moveq   #1,d0
pdx_period_end_pan:
        move.l  d1,(a3)
        movem.l (sp)+,d1-d7/a0-a3
        rts

; A voice is about to change at the current tick's block. Preserves everything;
; outside the player's period (the conformance paths) it does nothing.
pdx_period_sync:
        tst.b   pdx_period_open
        beq.s   pdx_period_sync_done
        movem.l d0-d7/a0-a3,-(sp)
        move.w  mxdrv_ym_stamp,d0
        lsl.w   #5,d0
        bsr     pdx_period_render
        movem.l (sp)+,d0-d7/a0-a3
pdx_period_sync_done:
        rts

; Render the open period from where it stands up to frame d0.w (a multiple of
; 32). Leading silence costs nothing until a voice sounds.
pdx_period_render:
        move.w  pdx_period_frames,d4
        sub.w   d4,d0
        bls.s   pdx_period_render_done
        add.w   d0,pdx_period_frames
        movea.l pdx_period_base,a3
        addq.l  #4,a3
        lea     pdx_voices,a2
        moveq   #PDX_VOICE_COUNT-1,d1
        moveq   #0,d5
pdx_period_count:
        tst.b   PDX_VOICE_ACTIVE(a2)
        beq.s   pdx_period_count_next
        addq.w  #1,d5
        movea.l a2,a0
pdx_period_count_next:
        lea     PDX_VOICE_BYTES(a2),a2
        dbra    d1,pdx_period_count
        tst.b   pdx_period_sounding
        bne.s   pdx_period_render_place
        tst.w   d5
        beq.s   pdx_period_render_done
        move.b  #1,pdx_period_sounding
        move.w  d4,d1                   ; the silence before the first voice
        bsr.s   pdx_period_zero
        bra.s   pdx_period_render_voices
pdx_period_render_place:
        moveq   #0,d1
        move.w  d4,d1
        lsl.l   #2,d1
        adda.l  d1,a3
        tst.w   d5
        bne.s   pdx_period_render_voices
        move.w  d0,d1
        bra.s   pdx_period_zero
pdx_period_render_voices:
        move.w  d0,pdx_mix_frames
        bra     pdx_mix_block_voices
pdx_period_render_done:
        rts

; d1.w silent frames (a multiple of 32, or none) at (a3)+
pdx_period_zero:
        lsr.w   #3,d1
        beq.s   pdx_period_zero_done
        subq.w  #1,d1
        moveq   #0,d2
pdx_period_zero_loop:
        rept    8
        move.l  d2,(a3)+
        endr
        dbra    d1,pdx_period_zero_loop
pdx_period_zero_done:
        rts

; Mix pdx_mix_frames frames (a multiple of 32) of the d5.w active voices, a0 the
; last of them, to (a3)+.
pdx_mix_block_voices:
        move.l  a4,-(sp)
        bsr.s   pdx_mix_block_passes
        movea.l (sp)+,a4
        rts

pdx_mix_block_passes:
        ; Producer seam: splits a dense sequencer drain from the mix passes so
        ; a posted payload never waits behind both. Register-transparent, and
        ; a fall-through while nothing is posted (every conformance path).
        bsr     dsp_rt_submit_poll
        cmpi.w  #1,d5
        bne     pdx_mix_block_render

        ; A lone voice needs no accumulation buffer. This folds the former
        ; clear, read/modify/write mix, and final copy into one output pass;
        ; source-clock and retirement ordering stay identical to the general
        ; mixer, which gives the same PCM words for a voice beside a silent one.
        movea.l a0,a2
        move.w  pdx_mix_frames,d4
        subq.w  #1,d4
        moveq   #0,d2
        move.w  PDX_VOICE_PHASE(a2),d2
        moveq   #0,d3
        move.b  PDX_VOICE_RATE(a2),d3
        add.w   d3,d3
        lea     pdx_rate_phase(pc),a0
        move.w  (a0,d3.w),d3
        move.l  PDX_VOICE_SCALED_CURRENT(a2),d6
        tst.l   PDX_VOICE_CACHE_PTR(a2)
        beq     pdx_mix_block_single_frame

        ; A decoded voice runs out of registers: a frame costs a store and a
        ; phase step, a source sample a fetch and its gain. The samples are
        ; signed 16-bit values, so at unity gain they need no clamp either.
        bsr     pdx_mix_stepped_open
        cmpi.w  #4096,d1
        bne     pdx_mix_single_gain
        PDX_STEPPED_PASS pdx_mix_single_unity,move.l,a3,0,0,pdx_mix_block_single_end_voice
        bra     pdx_mix_cached_close
pdx_mix_single_gain:
        PDX_CLAMP d6
        PDX_STEPPED_PASS pdx_mix_single_scaled,move.l,a3,1,1,pdx_mix_block_single_end_voice
        bra     pdx_mix_cached_close

pdx_mix_block_single_frame:
        move.l  d6,d0
        cmpi.l  #32767,d0
        ble     pdx_mix_block_single_clamp_low
        move.l  #32767,d0
pdx_mix_block_single_clamp_low:
        cmpi.l  #-32768,d0
        bge     pdx_mix_block_single_sample_ready
        move.l  #-32768,d0
pdx_mix_block_single_sample_ready:
        move.l  d0,(a3)+
        add.w   d3,d2
        cmpi.w  #PDX_RESAMPLE_DENOMINATOR,d2
        bcs     pdx_mix_block_single_frame_next
        subi.w  #PDX_RESAMPLE_DENOMINATOR,d2
        move.w  d2,PDX_VOICE_PHASE(a2)
        bsr     pdx_mix_advance_source
        tst.l   d1
        beq     pdx_mix_block_single_end_voice
        move.l  PDX_VOICE_SCALED_CURRENT(a2),d6
        moveq   #0,d2
        move.w  PDX_VOICE_PHASE(a2),d2
pdx_mix_block_single_frame_next:
        dbra    d4,pdx_mix_block_single_frame
        move.w  d2,PDX_VOICE_PHASE(a2)
        rts

pdx_mix_block_single_end_voice:
        clr.b   PDX_VOICE_ACTIVE(a2)
        clr.b   PDX_VOICE_NEXT_VALID(a2)
        clr.w   PDX_VOICE_CURRENT(a2)
        clr.w   PDX_VOICE_NEXT(a2)
        clr.l   PDX_VOICE_SCALED_CURRENT(a2)
        clr.l   PDX_VOICE_SCALED_NEXT(a2)
        clr.l   PDX_VOICE_CACHE_PTR(a2)
        clr.l   PDX_VOICE_CACHE_LEFT(a2)
        ; The terminating source point was already emitted. D4 still denotes
        ; the DBRA count before that frame, so one predecrement converts it to
        ; the exact number of silent tail slots.
        subq.w  #1,d4
        bmi     pdx_mix_block_single_done
        moveq   #0,d0
pdx_mix_block_single_silence:
        move.l  d0,(a3)+
        dbra    d4,pdx_mix_block_single_silence
pdx_mix_block_single_done:
        rts

pdx_mix_block_render:
        move.w  d5,pdx_mix_sounding
        ; Eight zeroed registers per movem clear 32 bytes/instruction instead
        ; of one longword each; the frames are a multiple of the 8-register span.
        ; d4 is dead here — the per-voice loop below sets it fresh before its
        ; first read — so all eight of d0-d7 are free for the broadcast.
        lea     pdx_mix_block_buffer,a1
        moveq   #0,d0
        move.w  pdx_mix_frames,d0
        lsl.l   #2,d0
        lea     (a1,d0.l),a0
        moveq   #0,d0
        move.l  d0,d1
        move.l  d0,d2
        move.l  d0,d3
        move.l  d0,d4
        move.l  d0,d5
        move.l  d0,d6
        move.l  d0,d7
pdx_mix_block_clear:
        movem.l d0-d7,(a1)
        adda.l  #32,a1
        cmpa.l  a0,a1
        bne     pdx_mix_block_clear

        lea     pdx_voices,a2
        moveq   #PDX_VOICE_COUNT-1,d7
pdx_mix_block_voice:
        tst.b   PDX_VOICE_ACTIVE(a2)
        beq     pdx_mix_block_next_voice

        lea     pdx_mix_block_buffer,a1
        move.w  pdx_mix_frames,d4
        subq.w  #1,d4
        moveq   #0,d2
        move.w  PDX_VOICE_PHASE(a2),d2
        moveq   #0,d3
        move.b  PDX_VOICE_RATE(a2),d3
        add.w   d3,d3
        lea     pdx_rate_phase(pc),a0
        move.w  (a0,d3.w),d3
        move.l  PDX_VOICE_SCALED_CURRENT(a2),d6
        tst.l   PDX_VOICE_CACHE_PTR(a2)
        beq     pdx_mix_block_frame

        cmpi.w  #PDX_STEPPED_VOICES,pdx_mix_sounding
        bls     pdx_mix_block_stepped
        bsr     pdx_mix_cached_open
        cmpi.w  #4096,d1
        bne     pdx_mix_block_gain
        PDX_CACHED_PASS pdx_mix_block_unity,add.l,a1,0,0,pdx_mix_block_end_voice
        bsr     pdx_mix_cached_close
        bra     pdx_mix_block_next_voice
pdx_mix_block_gain:
        PDX_CACHED_PASS pdx_mix_block_scaled,add.l,a1,1,0,pdx_mix_block_end_voice
        bsr     pdx_mix_cached_close
        bra     pdx_mix_block_next_voice

pdx_mix_block_stepped:
        move.w  d7,pdx_mix_voices_left
        bsr     pdx_mix_stepped_open
        cmpi.w  #4096,d1
        bne     pdx_mix_block_stepped_gain
        PDX_STEPPED_PASS pdx_mix_block_step_unity,add.l,a1,0,0,pdx_mix_block_stepped_end
        bra     pdx_mix_block_stepped_done
pdx_mix_block_stepped_gain:
        PDX_STEPPED_PASS pdx_mix_block_step_scaled,add.l,a1,1,0,pdx_mix_block_stepped_end
pdx_mix_block_stepped_done:
        bsr     pdx_mix_cached_close
        move.w  pdx_mix_voices_left,d7
        bra     pdx_mix_block_next_voice
pdx_mix_block_stepped_end:
        move.w  pdx_mix_voices_left,d7
        bra     pdx_mix_block_end_voice

pdx_mix_block_frame:
        add.l   d6,(a1)+
        add.w   d3,d2
        cmpi.w  #PDX_RESAMPLE_DENOMINATOR,d2
        bcs     pdx_mix_block_frame_next
        subi.w  #PDX_RESAMPLE_DENOMINATOR,d2
        move.w  d2,PDX_VOICE_PHASE(a2)
        bsr     pdx_mix_advance_source
        tst.l   d1
        beq     pdx_mix_block_end_voice
        move.l  PDX_VOICE_SCALED_CURRENT(a2),d6
        moveq   #0,d2
        move.w  PDX_VOICE_PHASE(a2),d2
pdx_mix_block_frame_next:
        dbra    d4,pdx_mix_block_frame
        move.w  d2,PDX_VOICE_PHASE(a2)
        bra     pdx_mix_block_next_voice

pdx_mix_block_end_voice:
        clr.b   PDX_VOICE_ACTIVE(a2)
        clr.b   PDX_VOICE_NEXT_VALID(a2)
        clr.w   PDX_VOICE_CURRENT(a2)
        clr.w   PDX_VOICE_NEXT(a2)
        clr.l   PDX_VOICE_SCALED_CURRENT(a2)
        clr.l   PDX_VOICE_SCALED_NEXT(a2)
        clr.l   PDX_VOICE_CACHE_PTR(a2)
        clr.l   PDX_VOICE_CACHE_LEFT(a2)

pdx_mix_block_next_voice:
        ; Producer seam between voice passes: one accumulated voice is the
        ; longest uninterruptible stretch of the overlap mixer.
        bsr     dsp_rt_submit_poll
        lea     PDX_VOICE_BYTES(a2),a2
        dbra    d7,pdx_mix_block_voice

        ; Saturate only after all voices have accumulated, matching the scalar
        ; mixer, then leave panning to the DSP-side planar expansion.
        lea     pdx_mix_block_buffer,a1
        move.w  pdx_mix_frames,d4
        subq.w  #1,d4
pdx_mix_block_store:
        move.l  (a1)+,d0
        PDX_CLAMP d0
        move.l  d0,(a3)+
        dbra    d4,pdx_mix_block_store
        rts

; The same as pdx_mix_cached_open for PDX_STEPPED_PASS: a4 = the weights too.
pdx_mix_stepped_open:
        moveq   #0,d0
        move.b  PDX_VOICE_RATE(a2),d0
        add.w   d0,d0
        lea     pdx_step_weights,a4
        adda.w  pdx_step_weight_offset(pc,d0.w),a4

; A decoded voice's stream in registers, for one pass of PDX_CACHED_PASS.
; in:  a2 = voice, d2.w = its phase
; out: a0 -> the sample after the current one, d5.l = the samples left from
;      there, d1.w = Q12 gain, d2.w = phase-3021 (the add carries at a crossing),
;      d0.w = 3021
pdx_mix_cached_open:
        movea.l PDX_VOICE_CACHE_PTR(a2),a0
        move.l  PDX_VOICE_CACHE_LEFT(a2),d5
        tst.b   PDX_VOICE_NEXT_VALID(a2)
        beq.s   pdx_mix_cached_open_last
        subq.l  #2,a0                   ; the prefetched one is not used yet
        addq.l  #1,d5
pdx_mix_cached_open_last:
        moveq   #0,d1
        move.b  PDX_VOICE_VOLUME(a2),d1
        add.w   d1,d1
        move.w  pdx_volume_q12(pc,d1.w),d1
        move.w  #PDX_RESAMPLE_DENOMINATOR,d0
        sub.w   d0,d2
        rts

pdx_step_weight_offset:                 ; in bytes, by rate code (pdx_rate_phase)
        dc.w    0,2*360,2*840,2*1560,2*2520

; Put the stream back as the per-sample paths keep it: the current sample, the
; prefetched one and their scaled values. (A pass is 32 frames or more, three
; samples or more at the lowest rate: the one before the current is behind it.)
pdx_mix_cached_close:
        addi.w  #PDX_RESAMPLE_DENOMINATOR,d2
        move.w  d2,PDX_VOICE_PHASE(a2)
        move.w  -4(a0),PDX_VOICE_PREVIOUS(a2)
        move.w  -2(a0),d0
        move.w  d0,PDX_VOICE_CURRENT(a2)
        sf      PDX_VOICE_NEXT_VALID(a2)
        tst.l   d5
        beq.s   pdx_mix_cached_close_last
        move.w  (a0)+,d0
        subq.l  #1,d5
        move.b  #1,PDX_VOICE_NEXT_VALID(a2)
pdx_mix_cached_close_last:
        move.w  d0,PDX_VOICE_NEXT(a2)
        move.l  a0,PDX_VOICE_CACHE_PTR(a2)
        move.l  d5,PDX_VOICE_CACHE_LEFT(a2)
        bra     pdx_mix_rescale_voice

; PCM8 volume codes 0-15 are -16 dB through +14 dB in 2 dB steps. These
; signed Q12 gains make code 8 exactly unity.
pdx_volume_q12:
        dc.w    649,817,1029,1295,1631,2053,2584,3254
        dc.w    4096,5157,6492,8173,10289,12953,16306,20529

; Return the cached volume-scaled source point. Reconstruction filtering is
; performed while the DSP expands this stream, leaving the stock 16 MHz 68030
; staging loop with no arithmetic on the frames that hold a sample.
pdx_mix_scaled_current:
        move.l  PDX_VOICE_SCALED_CURRENT(a2),d0
        rts

; Refresh the cached Q12-scaled endpoints after start or a live volume change.
pdx_mix_rescale_voice:
        moveq   #0,d0
        move.w  PDX_VOICE_CURRENT(a2),d0
        ext.l   d0
        bsr     pdx_mix_scale_sample
        move.l  d0,PDX_VOICE_SCALED_CURRENT(a2)
        moveq   #0,d0
        move.w  PDX_VOICE_NEXT(a2),d0
        ext.l   d0
        bsr     pdx_mix_scale_sample
        move.l  d0,PDX_VOICE_SCALED_NEXT(a2)
        rts

; Apply the current voice's PCM8 Q12 gain to signed d0.l.
pdx_mix_scale_sample:
        moveq   #0,d1
        move.b  PDX_VOICE_VOLUME(a2),d1
        cmpi.w  #8,d1                  ; PCM8 unity needs no multiply at all
        beq     pdx_mix_scale_done
        add.w   d1,d1
        lea     pdx_volume_q12(pc),a0
        muls.w  (a0,d1.w),d0
        asr.l   #8,d0
        asr.l   #4,d0
pdx_mix_scale_done:
        rts

; Advance to the prefetched source point after the exact rate accumulator
; crosses 3021. The final decoded point remains audible for one full source
; interval before the voice is retired.
; out: d1.l=1 while the voice still has a current point, 0 when complete
pdx_mix_advance_source:
        tst.b   PDX_VOICE_NEXT_VALID(a2)
        beq     pdx_mix_source_done
        move.w  PDX_VOICE_NEXT(a2),PDX_VOICE_CURRENT(a2)
        move.l  PDX_VOICE_SCALED_NEXT(a2),PDX_VOICE_SCALED_CURRENT(a2)
        bsr     pdx_cache_advance
        tst.l   d1
        beq     pdx_mix_source_tail
        move.w  d0,PDX_VOICE_NEXT(a2)
        bsr     pdx_mix_scale_sample
        move.l  d0,PDX_VOICE_SCALED_NEXT(a2)
        move.b  #1,PDX_VOICE_NEXT_VALID(a2)
        moveq   #1,d1
        rts
pdx_mix_source_tail:
        move.w  PDX_VOICE_CURRENT(a2),PDX_VOICE_NEXT(a2)
        move.l  PDX_VOICE_SCALED_CURRENT(a2),PDX_VOICE_SCALED_NEXT(a2)
        clr.b   PDX_VOICE_NEXT_VALID(a2)
        moveq   #1,d1
        rts
pdx_mix_source_done:
        moveq   #0,d1
        rts

        ifd     VERBOSE_BOOT
vb_txt_precache:  dc.b  'PDX bank bytes   ',0
vb_txt_cache_ptr: dc.b  'cache at         ',0
vb_txt_cache_cap: dc.b  'cache samples    ',0
vb_txt_nocache:   dc.b  'NO CACHE - decoding live',13,10,0
        even
        endc

; floor(16 * 1.1^step), step 0-48, from MAME's OKIM6258 decoder.
pdx_adpcm_steps:
        dc.w    16,17,19,21,23,25,28,31,34,37,41,45,50,55,60,66,73
        dc.w    80,88,97,107,118,130,143,157,173,190,209,230,253,279
        dc.w    307,337,371,408,449,494,544,598,658,724,796,876,963
        dc.w    1060,1166,1282,1411,1552

pdx_adpcm_index_shift:
        dc.b    -1,-1,-1,-1,2,4,6,8
        even

; Input samples per 32.780 kHz Falcon codec frame. Prescale 2 is exactly 4/3
; the former 24.585 kHz rate, so scaling those numerators by 3/4 retains the
; common denominator and all five MSM6258 source clocks without drift.
pdx_rate_phase:
        dc.w    360,480,720,960,1440

pdx_step_weights:
        PDX_STEP_WEIGHTS 360
        PDX_STEP_WEIGHTS 480
        PDX_STEP_WEIGHTS 720
        PDX_STEP_WEIGHTS 960
        PDX_STEP_WEIGHTS 1440

        bss

pdx_adpcm_reference_state:
        ds.b    PDX_DECODER_BYTES
pdx_voices:
        ds.b    PDX_VOICE_COUNT*PDX_VOICE_BYTES
pdx_pcm_pan:
        ds.b    1
        ds.b    1                       ; keep reset span word-aligned
pdx_mix_block_buffer:
        ds.l    PDX_MIX_BLOCK_FRAMES
pdx_period_base:
        ds.l    1                       ; the open period's pan word
pdx_period_frames:
        ds.w    1                       ; how much of it is rendered
pdx_mix_frames:
        ds.w    1                       ; the frames of the current mix pass
pdx_mix_sounding:
        ds.w    1                       ; its voices, when more than one
pdx_mix_voices_left:
        ds.w    1                       ; the loop count beside a stepped pass
pdx_period_open:
        ds.b    1
pdx_period_sounding:
        ds.b    1                       ; it holds samples, not only silence
        even

; Precache state: rebuilt in full on every call $03, so none of this needs a
; place in mxdrv_pdx_reset's clear span. pdx_precache_state is a private
; decoder scratch, kept separate from pdx_adpcm_reference_state so building
; the cache never disturbs the exact conformance API's own decoder.
pdx_precache_state:
        ds.b    PDX_DECODER_BYTES
        even
pdx_decoded_used:
        ds.l    1
pdx_decoded_offset:
        ds.l    PDX_MAX_SAMPLES
pdx_decoded_count:
        ds.l    PDX_MAX_SAMPLES
; Malloc'd to exactly 2x the loaded bank's byte size by mxdrv_pdx_precache;
; zero when no bank has been cached (nothing allocated, or allocation
; failed).  pdx_decoded_capacity is the same size expressed in samples.
pdx_decoded_cache_ptr:
        ds.l    1
pdx_decoded_capacity:
        ds.l    1

        end
