# PDX and X68000 ADPCM ground truth

The raw PDX sample bank begins with one or more consecutive 96-entry tables of
big-endian records. Each record is an unsigned 32-bit offset from the beginning
of the raw bank followed by an unsigned 32-bit encoded byte length. The first
encoded sample offset identifies the complete table area: a standard one-bank
file starts data at byte 768, while a multi-bank file starts at a multiple of
768. MXDRV derives sample numbers as `bank * 96 + note` and indexes the tables
as one flat sample space.

The port accepts the raw table-and-data bank rather than MXDRV's historical
resident-memory link wrapper. Lookup rejects banks shorter than the 768-byte
minimum, sample numbers outside the detected table area or sixteen-bank limit,
nonempty offsets inside the table, and ranges that exceed the copied bank.
Empty entries return no sample.

## MSM6258 decoding

The X68000 configuration in the vendored MAME tree uses an OKI MSM6258 in
4-bit, 10-bit-output mode. Playback starts with predictor `-2` and step index
zero. Each encoded byte is consumed low nibble first and then high nibble.

For each nibble, MAME computes `stepval = floor(16 * 1.1^step)`. The magnitude
starts at `stepval/8` and adds `stepval/4`, `stepval/2`, and `stepval` for bits
0, 1, and 2. Bit 3 selects subtraction instead of addition. The predictor is
clamped to `-512..511`, then shifted left four bits for the signed output. The
step index changes by `{-1,-1,-1,-1,2,4,6,8}` selected by the low three bits
and is clamped to `0..48`.

`tools/pdx_adpcm_oracle.cpp` reproduces those operations for a fixed encoded
trace. The Falcon smoke harness copies a synthetic raw PDX through MXDRV call
`$03`, exercises valid, empty, overlapping, overrun, out-of-range, and
undersized cases, then compares all decoded samples with the generated vector.

## PCM8 voice conversion

The software voice layer also stands in for MXDRV's pre-PCM8 IOCS ADPCM path.
That original output call supplies sample, pan, and rate but no volume. Until
an MDX track executes `$e8`, the port therefore forces the legacy track-8
voice to PCM8 code 8 (unity) while continuing to parse and cache FB/FA/F9.
This distinction matters for legacy nine-track songs such as Xevious: applying
their cached `fb $0f` as PCM8 gain would add 14 dB and saturate the Falcon mix.

The PCM8-facing layer has eight independent decoder states and the five MSM6258
clock selections used by MXDRV: 3.90625, 5.20833, 7.8125, 10.4167, and 15.625
kHz. Relative to the Falcon quality clock of `25.175 MHz / 4 / 192`, those rates
are represented exactly by phase increments `360, 480, 720, 960, 1440` over
the common denominator `3021`. The decoder therefore has no long-term clock
drift. The DSP applies a two-tap filter while expanding the host stream, which
attenuates the strongest zero-order images without spending the 68030 refill
budget on per-frame interpolation.

The chip holds each sample until the next, and its steps fall between codec
frames. The production mixer therefore builds the first frame of a sample from
the sample before it and the new one, each by the part of the frame it holds
(`PDX_STEPPED_PASS`, the phase over the rate from a table, one multiply a
sample). Moved to the next whole frame, as before 2026-12-22, a step came up to
30.5 us late, each by another amount, which is noise the chip does not make. In
a simulation against the band-limited held waveform (voice-like material, 15.625
and 7.8125 kHz):

| band | noise before | now |
| --- | ---: | ---: |
| 300 Hz-1 kHz | -33 dB | -58 dB |
| 1-3 kHz | -30 dB | -44 dB |
| 3-6 kHz | -28 dB | -40 dB |

The level at 6-12 kHz is 0.8-0.9 dB lower. The step costs the 68030 roughly 7%
of a period for a voice at 15.625 kHz (counted from the instructions, not
profiled), so it is made while one or two voices sound
(`PDX_STEPPED_VOICES`); with more, and for a voice decoded live because the
cache did not fit, steps stay on whole frames. In calibrated Hatari at 16 MHz
the synthetic songs with up to seven FM channels and two PCM8 voices have no
repeated period, as before, and the deliberately overloaded one repeats as many
as before (114 of 250 handoffs). The words sent to the DSP were compared with
the formula for all five rates and seven gains: equal within the rounding. The
scalar mixer behind the exact conformance path is unchanged.

PCM8 volume codes 0 through 15 map from -16 dB through +14 dB in 2 dB steps;
code 8 is unity. The mixer uses signed Q12 gains, sums all eight voices, and
saturates the result to 16 bits. PCM8 pan is common hardware state rather than
per-voice state: 1 selects left, 2 right, and 3 both. Pan value 0 denotes stop
in the original interface and is not accepted as a routing position.

The generated oracle also runs two voices over the same encoded sample at the
lowest and highest rates and at -16 dB and unity gain. Hatari checks 20 stereo
frames, global left-only pan, active masks, explicit stops, and parameter
bounds against that vector.

## Current implementation

`src/m68k/pdx.s` provides validated lookup plus the eight-voice host mixer. It
renders 512 Falcon codec frames for each realtime transaction.
The production mixer walks active voices outside the frame loop, emitting one
signed mono block plus the common PCM8 pan. The DSP expands it into planar
24-bit accumulators, filters PDX, adds 16 32-frame FM blocks, saturates to the
inactive interleaved SSI buffer, and switches A/B buffers at a whole-buffer boundary.
MDX track 8 starts the fixed-unity legacy voice before E8; after E8, tracks
8-15 start and stop the eight PCM8 voices. The TTP player uses this realtime
start and refill path. The older 1007-frame exact FM/PCM stream remains as a
conformance gate. Hatari's stock-clock SSI gate covers refill contention and
rejects excessive saturated SSI words; a physical Falcon soak remains required
before release.

The real-song gates use an optional, ignored local corpus directory rather
than tracked music files. By default `make stock-audio`, `make endurance`, and
`make endurance-batch` read `corpus/`; set `CORPUS_DIR=/path/to/corpus` to use
another location. Generated executables remain under `release/`, so `make
clean` cannot delete the local source material.
