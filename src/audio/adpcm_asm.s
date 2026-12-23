@ ARM v4/v5 ADPCM decompressor
@ Author: HorstBaerbel / https://github.com/HorstBaerbel
@ Improvements: aikku93 / https://github.com/Aikku93

#include "resampler_structs.h"
#include "adpcm_structs.h"

 .global ADPCM_DeltaTable_4bit
 .global ADPCM_DitherState

// Applies a 2-tap FIR 3.52dB high-shelf filter before resampling 
// to counter the "muffling" of the audio due to upsampling:
// y[n] = x[n-1] * a0 + x[n] * a1
// Gain = [high gain] (adjust with ADPCM_HIGH_SHELF_SHIFT)
// a0 = 0.5 * (1 + Gain), a1 = 0.5 * (1 - Gain)
// Gain = 10^(x/20) -> 10^(3.52/20)
// Thus @ 3.5dB:
// a0 = 1.25, a1 = -0.25
#define ADPCM_APPLY_HIGH_SHELF
#ifdef ADPCM_APPLY_HIGH_SHELF
    #define ADPCM_HIGH_SHELF_SHIFT 2 // High shelf filter gain (2 = ~3.5dB, 1 = ~6dB, must be > 0)
#endif

.arm
 .align
 .global adpcm_ucw8_8_channel_decode
 .type adpcm_ucw8_8_channel_decode,function
#ifdef __NDS__
 .section .itcm, "ax", %progbits
#else
 .section .iwram, "ax", %progbits
#endif
.adpcm_ucw8_8_channel_decode:
    @ Decode one channel of a frame of ADPCM data w/o resampling
    @ ------------------------------
    @ Input:
    @ r0: pointer to ADPCM frame data (trashed)
    @ r1: pointer to the 8bit sample buffer (trashed)
    @ r3: number of samples in the frame (trashed); decodes nr of samples - 1 nibbles
    @ r8: 0x7FFF sample clip mask (preserved)
    @ r9: adress of ADPCM_DeltaTable_4bit (preserved)
    @ ------------------------------
    @ In function:
    @ r2: size of ADPCM delta table in bytes (2*8*88)
    @ r4: PCM sample
    @ r5: current ADPCM index * 2*8 (uint16_t * number of tables)
    @ r6: current ADPCM word (8*4 bit data)
    @ r10,r12 are scratch registers
    @ ------------------------------
    @ Output:
    @ r0: number of samples generated
    push    {r1}
    @ load first verbatim PCM sample to r4
    ldrb    r4, [r0], #1            @ load lower byte
    ldrsb   r10, [r0], #1           @ load higher byte and sign-extend
    orr     r4, r4, r10, lsl #8     @ combine the two
    @ load first index to r5
    ldrb    r5, [r0], #2            @ load lower byte only (index always in [0,88]) and advance
    lsl     r5, #4                  @ convert index to byte offset (8 hwords per index = 16 bytes)
    @ preload bytes to align ADPCM frame data pointer r0 to word boundary
    ands    r10, r0, #3             @ find out how many bytes we're off from word boundary
    ldrne   r6, [r0, -r10]!         @ load nibbles and move r0 to word boundary
    @ pack nibble count until reload [0-7] into r0 at bit 29-31
    addne   r0, r0, r10, lsl #32-2  @ pack nibble offset into high bits of data pointer
    subs    r0, #1 << (32-3)        @ rewind offset by one nibble
    sublo   r0, #4                  @ move pointer back a word
    lsls    r10, #3                 @ r10 = nibble byte offset * 8 = nibble bit offset
    lsrne   r6, r10                 @ shift ADPCM nibbles to correct byte
    @ set up decoding state
    mov     r2, #2 * 8 * 88         @ r2 = size of index table in bytes
.adpcm_channel_decode_sample_loop:
    mov     r10, r4, asr #8         @ r10 = pcmData >> 8
    strb    r10, [r1], #1           @ store first 8-bit PCM sample
    subs    r3, #1                  @ consume one nibble; no nibbles left -> done
    bls     .adpcm_channel_decode_exit
    @ fetch next nibbles as needed
    adds    r0, #1 << (32-3)       @ nibbles in r6 processed += 1 (r0 bits 29-31)
    ldrcs   r6, [r0, #4]!          @ if r0 overflowed, we've processed all 8 nibbles from r6. r0's top bits will reset. load word
    @ decode nibble to r4
    and     r10, r6, #0x07         @ r10 = nibble & 7 
    add     r12, r5, r10, lsl #1   @ r12 = index * 2*8 + (nibble & 7) * 2
    ldrh    r12, [r9, r12]         @ r12 = delta from table
    subs    r10, #3                @ (nibble & 7) - 3 and set flags
    subls   r5, #2 * 8             @ (nibble & 7) - 3 <= 0 --> index -= 1 (* 2*8)
    addhi   r5, r5, r10, lsl #5    @ (nibble & 7) - 3 >  0 --> index += ((nibble & 7) - 3) * 2 (* 2*8)
    cmp     r5, r2                 @ index > index table size ?
    bichi   r5, r2, r5, asr #31    @ index = clamp(index, 0, index table size)
    lsrs    r6, #4                 @ r6 >>= 4 (shift in next nibble) through carry. Also test if ADPCM value & 8?
    subcs   r4, r4, r12            @ true  -> pcmData -= delta
    addcc   r4, r4, r12            @ false -> pcmData += delta    
    @ clamp PCM data in r4 to [-32768, 32767]
    mov     r12, r4, lsl #16       @ r12 = r4 << 16
    cmp     r4, r12, asr #16       @ shift back and sign-extend r12 and compare with r4. check if r4 fits into signed 16-bit
    eorne   r4, r8, r4, asr #31    @ extract sign bit of r4. xor with r8 and apply to saturate
    b       .adpcm_channel_decode_sample_loop
.adpcm_channel_decode_exit:
    pop     {r0}
    sub     r0, r1, r0             @ calculate number of samples generated
    bx      lr

 .arm
 .align
 .global adpcm_ucw8_8_channel_resample
 .type adpcm_ucw8_8_channel_resample,function
#ifdef __NDS__
 .section .itcm, "ax", %progbits
#else
 .section .iwram, "ax", %progbits
#endif
.adpcm_ucw8_8_channel_resample:
    @ Decode one channel of a frame of ADPCM data with resampling
    @ ------------------------------
    @ Input:
    @ r0: pointer to ADPCM frame data (trashed)
    @ r1: pointer to the 8bit sample buffer (trashed)
    @ r2: resampler channel data (preserved)
    @ r3: number of samples in the frame (trashed); decodes nr of samples - 1 nibbles
    @ r8: 0x80000000 sample clip mask (preserved)
    @ r9: adress of ADPCM_DeltaTable_4bit (preserved)
    @ ------------------------------
    @ In function:
    @ r2: size of ADPCM delta table in bytes (2*8*88)
    @ r4: PCM diff / PCM filtered diff (if ADPCM_APPLY_HIGH_SHELF)
    @ r5: current ADPCM index * 2*8 (uint16_t * number of tables)
    @ r6: current ADPCM word (8*4 bit data)
    @ r7: resampler position
    @ r10: PCM history (q32)
    @ r11: PCM filtered history (q24, if ADPCM_APPLY_HIGH_SHELF)
    @ r12: resampler step
    @ r14 is a scratch registers
    @ ------------------------------
    @ Output:
    @ r0: number of samples generated
    push    {r1, r2, lr}
    @ load first verbatim PCM sample to r4
    ldrb    r4, [r0], #1            @ load lower byte
    ldrsb   r14, [r0], #1           @ load higher byte and sign-extend
    orr     r4, r4, r14, lsl #8     @ combine the two
    @ load first index to r5
    ldrb    r5, [r0], #2            @ load lower byte only (index always in [0,88]) and advance
    lsl     r5, #4                  @ convert index to byte offset (8 hwords per index = 16 bytes)
    @ preload bytes to align ADPCM frame data pointer r0 to word boundary
    ands    r14, r0, #3             @ find out how many bytes we're off from word boundary
    ldrne   r6, [r0, -r14]!         @ load nibbles and move r0 to word boundary
    @ pack nibble count until reload [0-7] into r0 at bit 29-31
    addne   r0, r0, r14, lsl #32-2  @ pack nibble offset into high bits of data pointer
    subs    r0, #1 << (32-3)        @ rewind offset by one nibble
    sublo   r0, #4                  @ move pointer back a word
    lsls    r14, #3                 @ r14 = nibble byte offset * 8 = nibble bit offset
    lsrne   r6, r14                 @ shift ADPCM nibbles to correct byte
    @ load decoding state
    ldmia   r2, {r7, r10, r11, r12} @ load resampler.position, pcmHistory, filteredHistory, step
    mov     r2, #2 * 8 * 88         @ r2 = size of index table in bytes
    sub     r4, r4, r10, asr #32-16 @ r4 = pcmDiff / pcmFilteredDiff = pcmData - resampler.pcmHistory
#ifdef ADPCM_APPLY_HIGH_SHELF
    add     r10, r10, r4, lsl #32-16 @ calculate pcmFilteredDiff
    @ calculate pcmFiltered, and then pcmFilteredDiff to r4
    @ pcmFiltered = resampler.pcmHistory - pcmDiff * g (filter gain)
    @ pcmFilteredDiff = pcmFiltered - resampler.filteredHistory
    subs    r4, r10, r4, lsl #32-16 - ADPCM_HIGH_SHELF_SHIFT
    sbcvs   r4, r8, #0
    rsb     r4, r11, r4, asr #32-24
#endif
    cmp     r7, #RESAMPLER_POSITION_ONE    @ OPTIMIZATION? Not needed, if upsampling (resampler.step < 1)
    bhs     .adpcm_channel_resample_decode @ OPTIMIZATION? Not needed, if upsampling (resampler.step < 1)
    @ resampler position < RESAMPLER_POSITION_ONE means we can output samples
.adpcm_channel_resample_output:
#ifdef ADPCM_APPLY_HIGH_SHELF
    @ calculate output = (resampler.filteredHistory + resampler.position * pcmFilteredDiff) to r14 in q32
    lsrs    r14, r7, #RESAMPLER_PRECISION - 8
    mulne   r14, r4, r14                   @ q24 + q8 = q32
    add     r7, r7, r12                    @ resampler.position += resampler.step
    add     r14, r14, r11, lsl #32-24      @ add to q32 history
#else
    @ calculate output = (resampler.pcmHistory + resampler.position * pcmDiff) to r14 in q32
    lsrs    r14, r7, #RESAMPLER_PRECISION - 8
    mulne   r14, r4, r14                   @ q16 + q8 = q24
    add     r7, r7, r12                    @ resampler.position += resampler.step
    add     r14, r10, r14, lsl #32-24      @ add to q32 history
#endif
    @ store to output and check if we need to decode a new sample
    asr     r14, #32-8                     @ convert output to 8 bit
    strb    r14, [r1], #1                  @ store 8-bit output to buffer
    cmp     r7, #RESAMPLER_POSITION_ONE    @ resampler.position < 1.0?
    blo     .adpcm_channel_resample_output @ < 1.0: not done with current sample, so continue output
    @ resampler position >= RESAMPLER_POSITION_ONE means we need more samples
.adpcm_channel_resample_decode:
#ifdef ADPCM_APPLY_HIGH_SHELF
    add     r11, r11, r4                   @ resampler.filteredHistory += pcmFilteredDiff
#else
    add     r10, r10, r4, lsl #32-16       @ resampler.pcmHistory += pcmDiff
#endif
    sub     r7, #RESAMPLER_POSITION_ONE
    subs    r3, #1                         @ consume one nibble; no nibbles left -> done
    bls     .adpcm_channel_resample_exit
    @ fetch next nibbles as needed
    adds    r0, #1 << (32-3)       @ nibbles in r6 processed += 1 (r0 bits 29-31)
    ldrcs   r6, [r0, #4]!          @ if r0 overflowed, we've processed all 8 nibbles from r6. r0's top bits will reset. load word
    @ decode nibble as diff to r4
    and     r14, r6, #0x07         @ r14 = nibble & 7 
    add     r4, r5, r14, lsl #1    @ r4 = index * 2*8 + (nibble & 7) * 2
    ldrh    r4, [r9, r4]           @ r4 = delta from table
    subs    r14, #3                @ (nibble & 7) - 3
    subls   r5, #2 * 8             @ (nibble & 7) - 3 <= 0 --> index -= 1 (* 2*8)
    addhi   r5, r5, r14, lsl #5    @ (nibble & 7) - 3 >  0 --> index += ((nibble & 7) - 3) * 2 (* 2*8)
    cmp     r5, r2                 @ index > index table size ?
    bichi   r5, r2, r5, asr #31    @ index = clamp(index, 0, index table size)
    lsrs    r6, #4                 @ r6 >>= 4 (shift in next nibble) through carry. Also test if ADPCM value & 8?
    negcs   r4, r4                 @ apply sign to diff
#ifdef ADPCM_APPLY_HIGH_SHELF
    @ resampler.pcmHistory += diff and saturate
    @ diff has a range of +/-F000h, so we must split this
    @ in two parts to be able to use the CPU overflow flag!
    adds    r10, r10, r4, lsl #32-16 - 1
    addvcs  r10, r10, r4, lsl #32-16 - 1
    sbcvs   r10, r8, #0
    @ calculate pcmFiltered, and then pcmFilteredDiff to r4
    subs    r4, r10, r4, lsl #32-16 - ADPCM_HIGH_SHELF_SHIFT
    sbcvs   r4, r8, #0
    rsb     r4, r11, r4, asr #32-24
#else
    @ calculate (resampler.pcmHistory + diff) to r14 and saturate
    adds    r14, r10, r4, lsl #32-16-1
    addvcs  r14, r14, r4, lsl #32-16-1
    sbcvs   r14, r8, #0
    @ get diff (after saturation) to r4
    asr     r4, r14, #32-16
    sub     r4, r4, r10, asr #32-16
#endif
    @ check if we are ready to output more samples
    cmp     r7, #RESAMPLER_POSITION_ONE
    blo     .adpcm_channel_resample_output
    b       .adpcm_channel_resample_decode
.adpcm_channel_resample_exit:
    pop     {r0, r2, lr}
#ifdef ADPCM_APPLY_HIGH_SHELF
    stmia   r2, {r7, r10, r11}     @ store resampler.position, pcmHistory, pcmRaw
#else
    stmia   r2, {r7, r10}          @ store resampler.position, pcmHistory
#endif
    sub     r0, r1, r0             @ calculate number of samples generated
    bx      lr

 .arm
 .align
 .global ADPCMUnCompWrite8bit_8bit
 .type ADPCMUnCompWrite8bit_8bit,function
#ifdef __NDS__
 .section .itcm, "ax", %progbits
#else
 .section .iwram, "ax", %progbits
#endif
ADPCMUnCompWrite8bit_8bit:
    @ Decode a frame of 4-bit ADPCM data and quantize to 8bit
    @ ------------------------------
    @ Input:
    @ r0: pointer to ADPCM frame data (trashed)
    @ r1: pointer to the 8bit sample buffer(s) (trashed)
    @ r2: pointer to resampler data, if resampling enabled, or nullptr
    @ ------------------------------
    @ In function:
    @ r3: number of samples (trashed)
    @ r4: number of channels (save / restored)
    @ r12 trashed, r4-r11 and r14 used and saved / restored
    @ ------------------------------
    @ Output:
    @ r0: number of samples generated
    push    {r4 - r10, lr}
    @ store constants
    ldr     r9, =ADPCM_DeltaTable_4bit
    @ load first header half-word to r4 and extract number of channels
    ldrb    r6, [r0], #1       @ load lower byte of flags
    ldrb    r7, [r0], #1       @ load higher byte of flags
    orr     r4, r6, r7, lsl #8 @ combine the two
    and     r4, r4, #0x60      @ get number of channels into r4
    mov     r4, r4, lsr #5     @ r4 = number of channnels
    @ load number of samples into r3
    ldrb    r6, [r0], #1       @ load lower byte of uncompressed size
    ldrb    r7, [r0], #1       @ load higher byte of uncompressed size
    orr     r3, r6, r7, lsl #8 @ combine the two
    lsr     r3, r3, #1         @ halve count, as we're outputting 8 bits instead of 16
    cmp     r2, #0             @ check if we want resampling or not
    beq     .adpcm_ucw8_8_normal
.adpcm_ucw8_8_resample:
    @ if we're resampling, but resampler.step == 1 we can use the fast routine
    ldr     r5, [r2, #RESAMPLER_OFFSET_STEP]
    cmp     r5, #RESAMPLER_POSITION_ONE
    beq     .adpcm_ucw8_8_normal
    @ store constants
    mov     r8, #0x80000000    @ r8 = clipping mask
    cmp     r4, #1             @ mono or stereo?
    bgt     .adpcm_ucw8_8_resample_stereo
    push    {r11}
    ldr     r1, [r1, #0]       @ get first output buffer
    bl      .adpcm_ucw8_8_channel_resample @ decode first channel
    pop     {r11}
    b       .adpcm_ucw8_8_finish
.adpcm_ucw8_8_resample_stereo:
    mov     r3, r3, lsr #1     @ divide size of data by two for stereo data
    push    {r0, r1, r3, r11}
    ldr     r1, [r1, #0]       @ get first output buffer
    bl      .adpcm_ucw8_8_channel_resample @ decode first channel
    pop     {r0, r1, r3}
    add     r0, r0, r3, lsr #1 @ 2nd frame = 1st frame + ceil((samples - 1) / 2) + 4
    add     r0, #4
    ldr     r1, [r1, #4]       @ get second output buffer
    add     r2, #RESAMPLER_SIZEOF_CHANNEL_DATA @ get second resampler data
    bl      .adpcm_ucw8_8_channel_resample @ decode second channel
    pop     {r11}
    lsl     r0, #1             @ number of samples generated returned in r8
    b       .adpcm_ucw8_8_finish
.adpcm_ucw8_8_normal:
    @ store constants
    ldr     r8, =0x7FFF        @ r8 = clipping mask
    cmp     r4, #1             @ mono or stereo?
    bgt     .adpcm_ucw8_8_normal_stereo
    ldr     r1, [r1, #0]       @ get first output buffer
    bl      .adpcm_ucw8_8_channel_decode @ decode first channel
    b       .adpcm_ucw8_8_finish
.adpcm_ucw8_8_normal_stereo:
    mov     r3, r3, lsr #1     @ divide size of data by two for stereo data
    push    {r0, r1, r3}
    ldr     r1, [r1, #0]       @ get first output buffer
    bl      .adpcm_ucw8_8_channel_decode @ decode first channel
    pop     {r0, r1, r3}
    add     r0, r0, r3, lsr #1 @ 2nd frame = 1st frame + ceil((samples - 1) / 2) + 4
    add     r0, #4
    ldr     r1, [r1, #4]       @ get second output buffer
    bl      .adpcm_ucw8_8_channel_decode @ decode second channel
    lsl     r0, #1             @ number of samples generated returned in r8
.adpcm_ucw8_8_finish:
    pop     {r4 - r10, lr}
    bx      lr

 .arm
 .align
 .global ADPCMUnCompGetSize_8bit
 .type ADPCMUnCompGetSize_8bit,function
#ifdef __NDS__
 .section .itcm, "ax", %progbits
#else
 .section .iwram, "ax", %progbits
#endif
ADPCMUnCompGetSize_8bit:
    @ Calculate decompressed PCM data size
    @ r0: pointer to ADPCM frame data, must be 4-byte-aligned
    ldrh r1, [r0] @ load first header half-word header into r1
    ldrh r0, [r0, #2] @ load uncompressed size into r0
    lsl r0, r0, #3
    add r0, r0, #7
    and r1, r1, #0x1F80 @ get PCM bits per sample into r1
    mov r1, r1, lsr #7
    cmp r1, #8 @ 8 bits / sample
    moveq r0, r0, lsr #3
    beq .adpcm_ucgs_8_end
    cmp r1, #16 @ 16 bits / sample
    moveq r0, r0, lsr #4
    beq .adpcm_ucgs_8_end
    cmp r1, #24 @ 24 bits / sample
    ldr r1, =2863311531
    muleq r1, r0, r1
    moveq r0, r1, lsr #4
    beq .adpcm_ucgs_8_end
    cmp r1, #32 @ 32 bits / sample
    moveq r0, r0, lsr #5
    beq .adpcm_ucgs_8_end
    eor r0, r0, r0
.adpcm_ucgs_8_end:
    bx lr
