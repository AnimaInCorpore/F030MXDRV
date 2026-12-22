# F030MXDRV

F030MXDRV plays Sharp X68000 MDX/PDX music on an Atari Falcon. The 68030 runs
an MXDRV-compatible sequencer and the Falcon DSP56001 emulates the Yamaha
YM2151, mixes MSM6258 ADPCM, and feeds 16-bit stereo audio to the Falcon DAC.

The normal player uses a measured 32,779.9479167 Hz DSP kernel that fits the
stock 32 MHz DSP budget. A separate 62.5 kHz, sample-exact YM2151 kernel is
retained as the conformance oracle and is checked against the vendored MAME
ymfm implementation.

## Project status

The playback path is feature-complete and passes every Hatari gate, including
the calibrated stock-clock `stock-audio` cadence gate: every steady production
buffer handoff lands exactly 1024 SSI words after the previous one. It
supports bounded 9- and 16-track MDX execution, automatic PDX lookup, eight
PCM voices, realtime FM/PDX mixing, interrupt-fed double buffering, two-loop
playback, and fadeout.

Dense eight-track FM songs fit the DSP budget as well: an FM-only period
sends no PCM words (protocol v25's silent flag), the carrier, feedback and AM
passes were fused without changing the gate's output, pitch rebuilds are deferred to once per
channel and drain, and a burst-commit bug that dropped every YM write after
the 32nd of a period is fixed. The measured result is in
[`docs/hatari-timing.md`](docs/hatari-timing.md#eight-track-fm-songs).

Realtime playback holds its deadlines through a producer/consumer pipeline on
both processors: the 68030 keeps one completed refill payload announced to
the DSP and one queued behind it while it prepares a third, delivering the
announced block from its sequencer seams and its Timer-A interrupt; the DSP,
in turn, receives the next parked payload during the previous period's
boundary wait through a boundary-aware transfer that can straddle the wrap.
See [`docs/hatari-timing.md`](docs/hatari-timing.md).

This is still a pre-release project:

- production playback has not completed a physical-Falcon validation and
  long-duration soak;
- the resident-independent dispatcher preserves the original 32-entry MXDRV
  call-table shape, but nine public entries still return `-1`; and
- no packaged hardware release is provided yet.

The exact support boundary is documented in
[`docs/mxdrv-api.md`](docs/mxdrv-api.md) and
[`docs/mdx-ground-truth.md`](docs/mdx-ground-truth.md).

## What is implemented

- YM2151 phase, ADSR, feedback, all eight algorithms, panning, four LFO
  waveforms, AM/PM, channel-7 noise, Timer A/B, CSM, busy state, and YM3012
  rounding.
- A codec-rate production kernel with ordered mid-block register events,
  independent feedback depth, DT1/DT2, block-rate envelopes and LFO, noise,
  live SSI output, and planar PDX mixing.
- A bounded MDX executor covering notes/rests, voice and tempo changes,
  repeats and escapes, detune, portamento, legato, key-on delay, software
  pitch/volume LFOs, OPM LFO control, sync, noise/PCM frequency, PCM8 enable,
  loop counting, and fadeout.
- X68000-compatible MSM6258 decoding for raw PDX banks with up to sixteen
  96-entry tables,
  with eight voices, five rates, 16 PCM8 gain levels, global pan, saturation,
  and a DSP-side two-tap reconstruction filter.
- A 512-frame, 15.62 ms production transport. The 68030 prepares the next
  period while SSI repeats the last complete one; the DSP changes buffers only
  at a stereo-period boundary.
- Reproducible native-oracle, perceptual, smoke, stock-clock timing, endurance,
  and DSP-cycle gates.

The integrated worst-case DSP profile measures 350.01 instruction cycles per
32.780 kHz frame against a 489.40-cycle budget. The exact scalar renderer costs
12,271.21 cycles per native 62.5 kHz sample against a 256.68-cycle budget, so it
is deliberately a test oracle rather than the production renderer.

Measured on production material before the two-step feedback loop and the
faster envelope pass (Xevious has not been measured again since), the DSP
occupied 80.1% of that budget — 391.80 cycles of synthesis and transport
plus 0.44 cycles stalled on the 68030 — leaving 97.16 cycles per frame (it
was 87.3% and 62.18 cycles before the eight-track FM work). The
rise from the pre-pipeline 407.59 cycles was the payload receive moving into the
previous period's boundary wait, where it counts as work rather than as a host
stall; it is not new synthesis cost. See
[`docs/hatari-timing.md`](docs/hatari-timing.md); it also explains why the
emulator gates only started reporting this once they moved to a DSP-calibrated
Hatari.

## Build

The supported build flow expects a POSIX shell plus:

- Git with access to the three pinned submodules;
- Python 3, a C++17 compiler, `make`, `tar`, `file`, and `rg`;
- DOSBox Staging or DOSBox for Motorola's DSP assembler; and
- Hatari for emulator integration, capture, endurance, and profiling targets —
  the DSP-calibrated build described in
  [`docs/hatari-timing.md`](docs/hatari-timing.md), because stock Hatari runs
  the Falcon DSP at twice its hardware speed.

On Windows that POSIX shell is MSYS2, and the build must run in its **UCRT64**
environment rather than MINGW64: `rg` and the C++17 compiler are packaged
there, and the two environments ship incompatible `libstdc++`/`libgcc`
runtimes. If `/mingw64/bin` precedes `/ucrt64/bin` on `PATH`, the UCRT64-linked
native oracles load the MINGW64 copies and segfault instead of reporting an
error, which reads as a miscompiled oracle rather than as a search-path fault.

Native GCC also resolves its temporary directory through `GetTempPath()`, which
reads `TMP` and `TEMP` and ignores `TMPDIR`. Recipes that inherit neither fall
back to the unwritable Windows directory, so export both to a writable
Windows-style path:

```sh
export PATH="/c/msys64/ucrt64/bin:/c/msys64/usr/bin:$PATH"
make --eval='export TMP := C:\Users\you\AppData\Local\Temp' \
     --eval='export TEMP := C:\Users\you\AppData\Local\Temp' check
```

DOSBox is needed only to run Motorola's DOS `ASM56000` binary. The `dsptools`
project carries `asm56000c`, the same 4.1.1 assembler ported to C under a 0BSD
license, which would remove that dependency; it has not been evaluated here,
and any swap must reproduce the tracked DSP image checksums exactly.

Initialize the pinned dependencies and build the complete static validation
set:

```sh
git submodule update --init --recursive
make check
```

`make check` bootstraps vasm/vlink from the archived sources in
`third_party/f030dsp3d`, assembles both processors, builds the native ymfm and
MSM6258 oracles, regenerates all lookup/reference data, and validates the
20-scenario perceptual reference model. It does not launch Hatari.

Use `make help` for the complete target summary. The most useful targets are:

| Target | Purpose | Extra input |
| --- | --- | --- |
| `make all` | build the Falcon executables and DSP image | DOSBox |
| `make check` | run static build and oracle gates | DOSBox |
| `make smoke` | run the full non-interactive Hatari integration test | Hatari |
| `make capture-realtime` | capture and compare all 20 production-kernel scenarios | Hatari |
| `make stock-audio` | verify stock-clock SSI cadence and clipping | Hatari + Xevious corpus files |
| `make endurance` | play Xevious through two loops, fade, and shutdown | Hatari + Xevious corpus files |
| `make endurance-batch` | play every uppercase `*.MDX` in the local corpus | Hatari + local corpus |
| `make profile-dsp-rt5` | reproduce the integrated DSP cycle report | Hatari |
| `make profile-dsp-live` | measure DSP occupancy during real playback | Hatari + Xevious corpus files |
| `make ratetest-hatari` | gate the physical-Falcon SSI rate test under Hatari | Hatari |
| `make dspprobe-hatari` | gate the physical-Falcon DSP bus probe under Hatari | Hatari |

The principal outputs are:

```text
release/f030mxdrv.tos  conformance program and GEM launchable player
release/f030mxdrv.ttp  the same program with a Desktop command-line entry
release/xevious.tos    dedicated no-argument Xevious player
release/ratetest.tos   physical-Falcon SSI rate measurement
release/dspprobe.tos   physical-Falcon DSP bus probe (BCR, wait states, decode)
release/ym2151.lod     readable DSP assembler artifact
```

`make clean` removes only generated `build/` and `release/` content. Local
music files belong in `corpus/`, which is ignored and is never removed by that
target.

## Local endurance corpus

MDX/PDX music is not part of the tracked repository. Put local test material
in `corpus/`, or override the directory on the command line:

```text
corpus/
  XEVIOUS.MDX
  XEVIOUS.PDX
  ...
```

```sh
make stock-audio
make endurance
make endurance-batch CORPUS_DIR=/path/to/mdx-corpus
```

The batch gate discovers uppercase `*.MDX` files, reads each embedded PDX
name, and copies the required pair into an isolated Hatari work directory. It
streams the trace through a FIFO, retaining a short tail only for failures.

## Run on a Falcon or in Hatari

The TTP command line accepts one required MDX and one optional PDX override:

```text
F030MXDRV.TTP song.mdx [bank.pdx]
```

When the override is absent, the player reads the PDX name from the MDX
header, appends `.PDX` if necessary, and resolves a basename beside the MDX.
An empty embedded name means FM-only playback. Paths are whitespace-delimited;
the MDX limit is 65,536 bytes and the raw PDX limit is 327,680 bytes.

With no command tail, `AUTOPLAY.INF` beside the program may contain the same
one- or two-token line. `xevious.tos` instead defaults to `XEVIOUS.MDX`; keep
the MDX and its embedded `XEVIOUS.PDX` beside that executable. An explicit
command line still overrides the built-in default.

Playback fades after two complete loops or on the first keypress. A second
keypress stops immediately. All exit paths restore MFP Timer A, DSP SSI,
crossbar routing, codec attenuation, and sound-lock ownership.

For the no-argument conformance program in Hatari:

```sh
make run
```

## Hardware validation: SSI rate test

`release/ratetest.tos` is a standalone physical-Falcon validation program.
It boots a minimal polled DSP frame counter, connects the DSP transmitter to
the DAC, and measures the crossbar-delivered SSI frame rate against the TOS
200 Hz tick for prescales 3, 1, and 2 (10 seconds each, 0.1 % tolerance
against the 25.175 MHz / 256 / (prescale+1) model). It prints deterministic
`PASS`/`FAIL` lines and writes the identical report to `RATETEST.TXT` beside
the program, so a run on a real Falcon can be reported as one file or one
photo. A frame counter frozen at prescale 3 confirms the stopped-SSI
suspicion that `make xevious-verbose50` was built to isolate; a missing
crossbar clock, a wrong clock source, and every wrong-divider outcome each
produce a distinct line. `make ratetest-hatari` runs the same binary under
Hatari and gates its verdict, so a hardware/emulator divergence shows up as
one differing line between the two reports.

`release/dspprobe.tos` is the companion bus probe. It boots its DSP program
the way the player does, prints the Bus Control Register that path leaves
behind, times a sixteen-word loop fetched from internal P, from external P,
and reading external X and Y data before and after clearing the register,
checks that `Y:$2000` aliases `P:$2000` and `X:$2000` aliases `P:$6000`
without either write disturbing the other, and writes `DSPPROBE.TXT`.
Hatari charges no wait states and ignores the register, so it can only
prove the program's mechanics; the "before" lines are the hardware answer.

## Architecture

The 68030 owns the MXDRV-compatible API, file validation, track state, timing,
and PDX decoding. The DSP owns YM2151 state, realtime FM synthesis, final PCM
mixing, saturation, and SSI transport.

Protocol v26 uses 24-bit host words. Production refills batch up to 224
coalesced YM writes, each stamped with the 32-frame block it belongs to, and
512 mono PDX frames; the DSP stages those writes into a 256-entry rolling event
FIFO, renders sixteen 32-frame blocks, and switches the inactive 1024-word
stereo SSI buffer at the next complete boundary. The sequencer's ticks run on
the audio's own time, so notes and samples start on the block they fall in, and
when a period had to play again the ticks catch up. A
drift-free 1920:1007 DDA maps the native 62.5 kHz YM clock to the Falcon quality
rate.

The executable embeds a 111-word `Dsp_ExecBoot` loader and a sparse 10,003-word
DSP program. This bypasses the converted-LOD size ceiling while retaining
`ym2151.lod` as an inspectable build artifact.

See [`docs/architecture.md`](docs/architecture.md) for the protocol and memory
layout.

## Verification model

The repository intentionally separates three contracts:

1. The command-clocked DSP kernel is sample-exact against MAME/ymfm at selected
   phase, envelope, timer, noise, LFO, algorithm, feedback, and YM3012
   checkpoints.
2. The production kernel preserves exact long-term pitch and control timing,
   while timbre is graded against a codec-rate 1024-step-sine reference with
   explicit spectral, envelope, LFO, noise, and splice thresholds.
3. Hatari integration gates exercise the actual player, file loading, MDX/PDX
   execution, refill cadence, shutdown, and optional local song corpus.

The detailed contracts live in
[`docs/ym2151-ground-truth.md`](docs/ym2151-ground-truth.md),
[`docs/perceptual-compatibility.md`](docs/perceptual-compatibility.md), and
[`docs/pdx-ground-truth.md`](docs/pdx-ground-truth.md).

## Repository map

- `src/m68k/main.s`: Falcon bootstrap and conformance/smoke harness.
- `src/m68k/player.s`: command-tail/autoplay parsing, file loading, and player loop.
- `src/m68k/mxdrv_core.s`: resident-independent 32-entry API dispatcher.
- `src/m68k/mdx.s`: bounded 9/16-track MDX executor.
- `src/m68k/mdx_clock.s`: MFP Timer-A accumulation and foreground pump.
- `src/m68k/pdx.s`: checked PDX lookup, MSM6258 voices, and host mixer.
- `src/m68k/dsp_link.s`: packed host/DSP transfer and production refill path.
- `src/dsp/ym2151.asm`: exact and production YM2151 kernels plus SSI service.
- `src/dsp/stage2_loader.asm`: sparse embedded P-memory loader.
- `tests/traces/`: tracked oracle and perceptual register-write fixtures.
- `tools/`: reference generators, capture/comparison tools, endurance runner,
  and cycle profiler.
- `docs/`: API, file-format, DSP, architecture, and compatibility contracts.

The pinned references under `third_party/` are not modified by the build.
