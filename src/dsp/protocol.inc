; Host/DSP protocol. Keep in sync with src/m68k/protocol.i.

DSP_PROTOCOL_VERSION equ     26

DSP_CMD_PING        equ     $010000
DSP_CMD_WRITE_REG   equ     $020000
DSP_CMD_RESET       equ     $030000
DSP_CMD_CLOCK       equ     $040000
DSP_CMD_QUERY_PHASE equ     $050000
DSP_CMD_QUERY_RIGHT equ     $060000
DSP_CMD_QUERY_ENV   equ     $070000
DSP_CMD_QUERY_STATUS equ    $080000
DSP_CMD_QUERY_LFO   equ     $090000
DSP_CMD_LOAD_TABLES equ     $0a0000
DSP_CMD_START_AUDIO equ     $0b0000
DSP_CMD_STOP_AUDIO  equ     $0c0000
DSP_CMD_QUERY_AUDIO equ     $0d0000
DSP_CMD_QUEUE_WRITE equ     $0e0000
DSP_CMD_QUERY_TIME  equ     $0f0000
DSP_CMD_PROFILE_RT  equ     $100000
DSP_CMD_START_MIXED equ     $110000
DSP_CMD_QUERY_MIX   equ     $120000
DSP_CMD_REFILL_MIXED equ    $130000
DSP_CMD_PROFILE_RT2 equ     $140000
DSP_CMD_PROFILE_RT3 equ     $150000
DSP_CMD_PROFILE_RT4 equ     $160000
DSP_CMD_PROFILE_RT5 equ     $170000
DSP_CMD_START_RT_MIXED equ  $180000
DSP_CMD_REFILL_RT_MIXED equ $190000
DSP_CMD_EARLY_ACCEPT equ    $1a0000

DSP_MIX_FRAME_COUNT equ    1007
; 32.780 kHz production quality mode: 62.5 kHz native time advances by the
; exact 1920:1007 ratio and 512 frames form one 15.62 ms transport period.
DSP_RT_MIX_FRAME_COUNT equ 512
DSP_RT_PCM_WORD_COUNT equ   513
; Pan-word flag of the realtime payload: the period carries no PCM sample
; words at all, the DSP renders the silent block itself.
DSP_RT_PCM_SILENT_BIT equ   2
DSP_RT_EVENT_MAX equ        32
; The rolling event queue: a payload's whole burst lands in the future, each write at its own block.
DSP_RT_QUEUE_SIZE equ       256
DSP_RT_QUEUE_MASK equ       255
DSP_RT_BATCH_MAX equ        224
DSP_RT_MIX_BLOCK_COUNT equ 16
DSP_RT_PROFILE_FRAMES equ  2048
DSP_RT2_PROFILE_BLOCKS equ 32
DSP_RT5_PROFILE_BLOCKS equ 256
DSP_RT2_BLOCK_FRAMES equ   64
DSP_RT5_BLOCK_FRAMES equ   32
DSP_RT2_CHECKSUM_PAIRS equ 2048
DSP_RT_NATIVE_NUMERATOR equ 1920
DSP_RT_NATIVE_DENOMINATOR equ 1007
DSP_RT_BLOCK_NATIVE_BASE equ 61
DSP_RT_BLOCK_NATIVE_REMAINDER equ 13
DSP_RT_NOISE_FRAME_STEP equ 3840

DSP_REPLY_HELLO     equ     $4d5818
DSP_REPLY_BLOCK_READY equ  $524459
DSP_REPLY_OK        equ     $000000
DSP_REPLY_ERROR     equ     $ffffff
