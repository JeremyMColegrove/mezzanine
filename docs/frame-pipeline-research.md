# Frame pipeline research (2026-11-29)

How the native engine turns a file into pictures, what was wrong with it, and what comes next for
picture quality: detail processing, Dolby Vision profile 7's full enhancement layer, and tone
mapping. Paths are under `Packages/PlaybackKit/Sources/PlaybackKit/` unless stated.

## 1. The frame path

```
DemuxLoop thread                 video feed queue (userInitiated)                    system
av_read_frame ─► VideoFormat ─► videoQueue ─► VideoDecoder ─► FrameChain ─► RendererSink ─► AVSampleBufferDisplayLayer
 (Demuxer)        .sampleBuffer   (PipelineState,  VTDecompression-  (FrameStage,   CMSampleBuffer   + AVSampleBufferRender-
                  P7 → 8.1 here    6 s / 96 MB)    Session, sync)    none yet)      from the picture   Synchronizer (audio clock)
```

- **Demux** (`Native/Pipeline/DemuxLoop.swift`): one thread owns FFmpeg. Network files are read through
  `ReadAheadCache`, a ring file of 512 MB on tvOS and 1 GB on Mac.
- **Packet to sample** (`Native/VideoFormat.swift`):
  - The packet is copied into a `CMBlockBuffer`. The format description carries `hvcC`/`avcC`/`av1C`,
    plus `dvcC`/`dvvC` for Dolby Vision.
  - Colour comes from the stream's own VUI (VideoToolbox doesn't read it from the atoms), then from
    the container. HDR10 mastering and content light come from container side data.
  - Profile 7 is rewritten to 8.1 per access unit (`Native/DolbyVision/Profile7Conversion.swift`).
- **Decode** (`Native/VideoDecoder.swift`): `VTDecompressionSessionDecodeFrame` runs synchronously
  on the feed queue.
  - The output is decoder-native IOSurfaces (8-bit for SDR, 10-bit for HDR); no pixel format is
    requested.
  - Hardware decoding is required on macOS.
  - VideoToolbox attaches `DolbyVisionRPUData`, `DolbyCompatibilityID` and `HDR10PlusData` to each
    frame itself.
  - Frames before a seek target are decoded with `DoNotOutputFrame`.
- **Order** (`Native/DecoderPolicies.swift`, `FrameReorder`): frames are put back in presentation
  order using decode timestamps. If those turn out to be wrong, ordering switches to a fixed depth.
- **Pacing** (`Native/Pipeline/Feeds.swift`, `FrameLead`): a frame goes to the renderer at most 0.5 s
  *and* 12 frames ahead of the clock. Everything else is the renderer's: it drops what it can't show
  on time. The engine never drops frames itself.
- **Display:** `RendererSink` builds the format description from each picture, so HDR and DV
  attachments reach the display. `VideoSurface` only hosts the layer.

Why we decode instead of handing the layer compressed samples: the layer's own decoding drops about
one frame every 200 ms on an idle Mac (docs/native-engine-plan.md, "Decoding before the renderer").

## 2. Findings and what was done

| # | Finding | Severity | Status |
|---|---|---|---|
| 1 | VideoToolbox errors from the output callback were only counted; the seek wait swallowed its timeout, so `load` succeeded with a black picture and no fallback engine ran. | High | **Fixed.** `DecodeFailurePolicy`: a malfunction, or 24 failures in a row, rebuilds the session once and re-seeks; failures after that throw `keepsFailing`. `PlaybackCore.fail` releases waiting seeks, so `load` throws at once and `EngineAttempts` falls back. |
| 2 | A renderer `.failed` (backgrounding, display change) ended playback; `requiresFlushToResumeDecoding` was only logged. | High | **Fixed.** `NativeEngine.recoverVideo` re-seeks where playback is (which flushes the renderer). After 3 recoveries in 30 s it fails instead. |
| 3 | A lost decoder session froze the picture until the next keyframe while the clock ran. | Medium | **Fixed.** The decoder asks for a re-seek (`.videoLost`) through the same recovery. |
| 4 | The decoded lead was time only: 0.5 s of 4K60 is about 30 frames, about 750 MB. | Medium (Apple TV memory) | **Fixed.** `FrameLead` caps it at 12 frames (`NativePipeline.maxFramesAhead`), and the cap holds while the clock has no valid time. |
| 5 | Reordering trusted decode timestamps. A guessed decode time (MKV) released a P frame before its B frames, so the renderer got frames out of order. | Medium | **Fixed.** `FrameReorder` detects it, switches to depth ordering (8, deepening by 2 up to 16), and drops the late frame. It's counted in the trace (`OUT OF ORDER`). |
| 6 | Hot path: a packet copy, one allocation per decode, `Array.removeFirst` on the queues, a format check per frame, cache writes under the reader's lock. | Low | The per-decode allocation is gone (one reused collector). **The rest is left alone on purpose** (rough figures, not measured): a 4K HEVC packet is 50–200 KB (about 5 MB/s copied); the queues hold a few hundred small items; a page-cache write takes microseconds. None of them shows up next to decoding. Revisit if the trace ever shows the feed queue busy. |
| 7 | Small issues. | Low | **Fixed:** `FinishDelayedFrames` at the end of the file; BT.601/470BG/SMPTE-C/DCI-P3/BT.2020-transfer/SMPTE 240M added to the container colour fallback (SD files were decoded with BT.709's matrix); display criteria prefer the frame rate the engine confirmed over the server's; stale engine doc comment. **Open:** HDR AV1 with no container colour tags would decode as BT.709 (colour isn't read from the sequence header). Verify with a real file before writing an OBU parser. |
| 8 | No pixel format is requested from VideoToolbox. | Note | **Deferred to Phase 2:** Metal stages need a known format (`x420`/`420v`). Requesting one must be checked to keep zero-copy and the DV attachments. |
| 9 | The MPV fallback sets no HDR options (no `target-colorspace-hint`, tone mapping or peak), and its `CAMetalLayer` has no EDR or colour space. On tvOS the TV is put in HDR10 mode while mpv may render SDR. | Medium | **Deferred:** needs the plan→options function from docs/playback-architecture.md:143 and a check on hardware. |
| 10 | `decodesDolbyVision` was hard-coded to true. | Low | **Fixed:** it now uses `VTIsHardwareDecodeSupported(HEVC)`, since the system's DV decoder runs on the hardware HEVC decoder. |
| — | The test run hung: `QualitySwitcher.preparedSwitch()` waits without a time limit. | Tests | **Fixed in tests:** the `prepared(_:)` helper gives up after 5 s. The hang showed up when another full test run was competing for the machine. |

New tests: `VideoDecoderPolicyTests.swift` (`FrameReorder`, `DecodeFailurePolicy`, `FrameLead`)
and `PlaybackCoreTests.failingReleasesAWaitingSeekWithoutStartingTheClock`.

## 3. Detail processing (Phase 2)

The slot exists: `Native/Frames/FrameStage.swift`. Stages are timed, a failing stage is left out
without stopping playback, the stats overlay reports it, and `VideoFrame.replacingPixels` keeps the
HDR/DV attachments. The plan is a conservative set, off by default and SDR-only by default:
- MetalFX spatial upscaling (fallback: Lanczos) for sources below the output size;
- light contrast-adaptive sharpening on luma;
- debanding for 8-bit SDR.

The budget is under 4 ms per stage at 4K24 on the Apple TV 4K (A15).

Upscaling only helps when we know the output is larger than the source (tvOS in a 4K mode, a large
Mac window). Otherwise the TV's own scaler does the job anyway.

## 4. Dolby Vision profile 7: what's possible

**Today:** libdovi's mode 2, ported to Swift and byte-identical to libdovi (`LibdoviReferenceTests`).
The enhancement layer (`UNSPEC63`) is dropped and the residual (NLQ) removed. For FEL the reshaping
curves become identity; MEL keeps them. The matrices are set for 8.1. For MEL this loses nothing,
since the EL carries no information. For FEL the picture is the HDR10 base layer under the original
dynamic metadata.

**What FEL adds, and how to rebuild it.** A dual-layer decoder rebuilds the 12-bit "VDR" signal:
1. **Reshape the base layer (BL)**, per component, with the RPU's piecewise mapping. Pivots are in
   BL code values. Each piece is either:
   - a polynomial of order 1–2 on the normalised BL value; or
   - for chroma, MMR (multivariate multiple regression): order 1–3 over Y, Cb, Cr and their cross
     terms (`y·cb`, `y·cr`, `cb·cr`, `y·cb·cr`), with a constant.

   The parser already reads all of this (`DolbyVisionRPU.Mapping.curves`).
2. **Decode the EL.** It's a second HEVC stream inside `UNSPEC63` NALs, with its own VPS/SPS/PPS in
   band, usually 1920×1080 against a 3840×2160 BL. Upsample it 2×.
3. **Dequantise the EL residual (NLQ, linear dead-zone)**, per component, using `nlq_offset`,
   `vdr_in_max`, `linear_deadzone_slope` and `linear_deadzone_threshold` (also already parsed:
   `DolbyVisionRPU.NLQ`):

   residual = sign(EL − offset) · (slope · (|EL − offset| − threshold)), when |EL − offset| > threshold.

   The result is clamped to `vdr_in_max`.
4. **Add** the reshaped BL and the residual, at `vdr_bit_depth` (12).

Apple's DV decoder takes single-layer streams only. So the route is a GPU composite before the
display:
- the BL and the EL each decoded by VideoToolbox;
- a Metal stage that reshapes the BL, adds the residual and writes the picture;
- attached to it, the RPU converted with identity curves (what mode 2's FEL branch already makes).

Offline, DoViBaker "bakes" FEL into an 8.1 encode the same way; this would do it per frame. Two
questions decide whether it's worth building, and only hardware answers them (Phase 3 spike):
1. Does the display pipeline keep the TV in DV mode for a picture we wrote?
2. Which pixel formats does it accept?

The 12-bit result probably has to be quantised to 10 bits for display. The FEL grade's differences
survive that; the extra precision mostly doesn't.

**References** (reimplement from the maths; check licences before reading code closely):
- quietvoid's `dolby_vision` crate / libdovi (MIT), for RPU syntax;
- libplacebo's DV reshaping shader (LGPL), for reshaping maths;
- DoViBaker, for FEL composition;
- ETSI GS CCM 001 and ETSI TS 103 572, the Dolby Vision specs.

docs/native-engine-plan.md says FEL "can't be reproduced on Apple hardware". That was true for the
system decoder alone; with a GPU composite it's an open question for the spike.

## 5. Tone mapping (Phase 4, on hold)

Where each display gets the best picture:
1. **Dolby Vision TV:** the TV tone-maps for its own panel. That's the best result available, and we
   shouldn't interfere.
2. **Mac (EDR):** the largest win we control. The live headroom is known
   (`maximumExtendedDynamicRangeColorComponentValue`), so a Metal BT.2390 EETF could map using
   per-scene metadata: DV L1 (min/avg/max), L2/L8 trims, HDR10+, or MaxCLL/mastering.
3. **HDR10-only TV:** today it gets the static HDR10 base layer, and the DV dynamic metadata is
   thrown away. First, check whether tvOS's own DV renderer maps DV to HDR10 when we send DV to an
   HDR10 display. If it doesn't, map per scene to a user-chosen target peak. tvOS can't tell us the
   TV's real peak, and the TV tone-maps again after us.
4. **SDR:** the same EETF targeting 100–203 nits, last.
