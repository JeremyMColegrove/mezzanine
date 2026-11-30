# Native engine plan (approved as the next milestone, 2026-11-27)

**Schedule (owner):** not started yet; it is the next milestone after M3, before M4's player
screen. It starts with the spike (step 1), which is a go/no-go point.

**Test hardware the owner has:** Apple TV 4K, a Dolby Vision TV, a 5.1 surround system (no Atmos),
a Mac with an M4 Pro, and an iPhone 18 Pro. So:
- Dolby Vision mode switching, HDR10 and frame-rate matching: verified on Apple TV + the DV TV.
- Passthrough: verified as Dolby Digital / Dolby Digital Plus reaching the 5.1 receiver (the
  receiver's display shows the incoming format). **Atmos itself can't be verified by the owner**:
  the EAC3 Atmos path is the same passthrough, but the Atmos objects need an Atmos device.
- Decoded DTS/TrueHD: verified as 5.1 multichannel LPCM on the receiver.
- The M4 Pro decodes AV1 in hardware, so the Mac exercises the AV1 path; the Apple TV's AV1 support
  depends on its generation (to check).
- iPhone 18 Pro: the engine is shared, so it gets a build and a smoke check there too.

**Goal:** play the files enthusiasts actually have (mostly MKV) with the picture and sound the
hardware can produce: real Dolby Vision output, HDR10/HDR10+, Atmos where the platform allows it,
frame-rate and dynamic-range matching. Stability and correctness come first.

## Why the current engines can't

- **AVPlayer** gives native Dolby Vision and Atmos, but only opens MP4/MOV with `hvc1`/`dvh1`. On the
  owner's server, every sampled file is MKV, or MP4 tagged `hev1`.
- **MPV** opens everything, but renders through its own GPU pipeline (libplacebo): Dolby Vision is
  tone-mapped by mpv, the TV never enters Dolby Vision mode, and audio is decoded to PCM (no Atmos
  passthrough).

## The approach: our own pipeline on Apple's video and audio renderers

This is what Infuse does: FFmpeg for demuxing and unusual audio decoding, Apple's system frameworks for
decoding and presenting the picture.

```
 file/HTTP ──▶ FFmpeg libavformat (demux MKV/MP4/TS, any track)
                 │ video packets (HEVC/H.264/AV1)      │ audio packets              │ subtitle packets
                 ▼                                      ▼                            ▼
   NAL rewriting (Annex B ⇄ length-prefixed,     passthrough AC3/EAC3(+Atmos)    text: our overlay
   Dolby Vision RPU handling via libdovi:         as compressed buffers;          PGS/VobSub: FFmpeg
   P5/P8 as-is, P7 → P8.1, drop the EL)          DTS/TrueHD/FLAC/Opus decoded    decodes bitmaps →
                 │                                by FFmpeg → multichannel LPCM   our overlay
                 ▼                                      ▼
   CMSampleBuffer with an HEVC/DV format       CMSampleBuffer
   description (hvcC + dvcC/dvvC atoms)                │
                 ▼                                      │
   VTDecompressionSession (VideoToolbox hardware        │
   decode; frames in presentation order, ≤0.5 s ahead)  │
                 ▼                                      ▼
   AVSampleBufferDisplayLayer  ◀── AVSampleBufferRenderSynchronizer (one clock) ──▶ AVSampleBufferAudioRenderer
   (decoded frames; system HDR/DV presentation)
                 │
   tvOS: AVDisplayManager.preferredDisplayCriteria (frame rate + DV/HDR mode switch on the TV)
```

What this gives:
- **Dolby Vision from MKV**, as the system's own DV path (the same one AVPlayer uses): profiles 5 and 8
  directly. Profile 7 (UHD Blu-ray, two layers) is converted to 8.1 with libdovi, dropping the
  enhancement layer, as other players do.
- **HDR10 / HDR10+ / HLG** with correct colour metadata attached to the sample buffers.
- **Atmos in EAC3** (streaming-style Atmos) passed through compressed, so the receiver decodes it.
- **One subtitle system** for every format, including PGS and VobSub, drawn by the app (an
  extension of the M3 overlay decision). With this, subtitles never limit the engine.
- **Picture-in-picture** works with `AVSampleBufferDisplayLayer` (AVKit supports it as a PiP source).

## Platform limits (true for every app, Infuse included)

- **TrueHD (and its Atmos) and DTS-HD/DTS:X can't be bitstreamed on Apple TV.** tvOS has no
  passthrough for them. They are decoded to multichannel LPCM. The channels are kept, but TrueHD
  Atmos height objects are lost.
- **Dolby Vision profile 7's full enhancement layer** can't be reproduced by the system's decoder
  (single layer only); conversion to 8.1 is the approach today. A GPU composite of both layers
  before display may get it back: see docs/frame-pipeline-research.md §4 (needs a hardware spike).
- **On a Mac,** Dolby Vision and HDR are shown through EDR (tone-mapped to the display). True DV
  output needs an Apple TV and a DV display. Final picture and sound verification is on Apple TV
  hardware (M6 for the full pass).

## Where each engine fits afterwards

| Engine | Plays |
| --- | --- |
| **Native engine (new, primary)** | Everything VideoToolbox decodes (HEVC, H.264 8-bit, AV1 with hardware) in any container FFmpeg demuxes |
| AVPlayer | HLS: Plex transcode sessions (M5 quality step-down) |
| MPV | Fallback only: codecs Apple can't decode (VC-1, MPEG-2, 10-bit H.264, VP9 where unsupported, AV1 without hardware) |

`EngineSelector` stays a pure, table-tested function and gains the new engine.

## Steps

The decisions (which engine, DV handling, audio and subtitle paths) come from the `PlaybackPlanner`
package in `docs/playback-architecture.md`; the engine only carries out a `PlaybackPlan`. Building the
planner comes before step 1.

Each step ends with tests passing; nothing moves on with a known bug.

1. **Spike (de-risk first).** In a test target: open the owner's real DV files through FFmpeg (P5 MKV
   3343, P7 MKV 3342, P8 MP4 3064; read-only, first ~10 s over the network). Build HEVC and DV format
   descriptions and decode through `AVSampleBufferVideoRenderer`. Check the decoded frames are 10-bit,
   carry PQ and BT.2020 attachments, and that DV metadata is present. **Go/no-go point**: if Apple's
   renderer won't take DV from these files, we stop and rethink before building more.
2. **Engine core.** Demux thread with bounded packet queues; network reading through FFmpeg's HTTP
   with reconnects; render synchronizer clock; play, pause and seek (flush, then accurate seek by
   decoding from the previous keyframe); end-of-stream; typed errors. It conforms to `PlayerAdapter`
   and must pass the existing contract suite unchanged.
3. **Audio.** EAC3/AC3 passthrough; FFmpeg decode of DTS, TrueHD, FLAC, Opus and others to
   multichannel LPCM with correct channel layouts; track switching without a stall; audio delay.
4. **Dolby Vision and HDR details.** RPU NAL handling, P7 → P8.1 conversion, HDR10+ metadata,
   colour attachments; tvOS display criteria (frame rate, dynamic range).
5. **Subtitles.** Text through the existing overlay; PGS/VobSub decoded to bitmaps with their own
   positions.
6. **Hardening.** Truncated and corrupt files, mid-stream network loss, seeks during buffering,
   rapid track switching, a long soak run checking memory stays flat, dropped-frame and decode-error
   counters for the stats overlay. Every bug found becomes a test.

## Spike results, part 1 (2026-11-27, macOS 27.2, M4 Pro)

Method: the first 12 s of 3343 (P5 MKV) and 3064 (P8.1 + HDR10+, `hev1` MP4) remuxed without
re-encoding to `dvh1` MP4 with FFmpeg 9.1 (`-c copy -tag:v dvh1 -strict unofficial`; FFmpeg writes
`dvcC`/`dvvC`). Then: AVFoundation inspection, decode through `AVAssetReader`, and the native engine's
exact path — compressed samples re-wrapped with a **format description built by hand** from the raw
`hvcC` + `dvcC`/`dvvC` bytes (what the MKV path will have), enqueued into `AVSampleBufferDisplayLayer`
driven by `AVSampleBufferRenderSynchronizer`.

- **P8.1 (`hev1` source): works.** Hardware decode, 10-bit, PQ/BT.2020, and every frame carries
  `DolbyVisionRPUData`, `DolbyCompatibilityID` and `HDR10PlusData` attachments. Through the display
  layer, in a window, all frames were displayed. The hand-built format description was accepted. So
  P8 from MKV (and P7 once converted to 8.1) can use the native path. Offscreen layers display nothing
  (expected: the layer must be in a window).
- **P5: works once the `hvcC` carries the parameter sets.** The first attempt failed everywhere
  (AVPlayer, `AVAssetReader`, the display layer) with `VTVideoDecoderSelection err=-12906` (no
  decoder). **Cause: the Blocks MKV's `hvcC` (CodecPrivate) has no VPS/SPS/PPS; they are only
  in-band.** `hvc1`/`dvh1` streams need them in the record (only `hev1`/`dvhe` may carry them in-band
  alone), and Apple's Dolby Vision decoder refuses the stream without them.
  - Corrections (owner pointed out the first one): this note first said macOS had no P5 decoder,
    then that the file's HEVC level 6.1 was the cause. Both were wrong. FFmpeg's `hevc_metadata`
    filter, used to change the level, also rebuilt the `hvcC` from the in-band units, which is what
    fixed it. A clip with the full `hvcC` and level 6.1 unchanged plays without errors.
- **Engine rule from this:** when an HEVC `hvcC` lacks parameter sets, the native engine reads the
  first video packets after opening, takes the in-band VPS/SPS/PPS and rebuilds the record
  (`HEVCParameterSets`). Lossless; the stream is untouched.
- **Still to test:** P7 → 8.1 (libdovi; FFmpeg 9.1's `dovi_split` can drop the EL but can't convert the
  RPU), P5/P8 on Apple TV, the DV mode switch on the TV.

## Step 2 (engine core) as built, 2026-11-27

`Packages/PlaybackKit/Sources/PlaybackKit/Native/`: `NativeEngine` (main actor, `PlayerAdapter`),
`NativePipeline` (demux thread, bounded queues: 6 s per stream / 96 MB, two feed queues for
`AVSampleBufferVideoRenderer` and `AVSampleBufferAudioRenderer`, one `AVSampleBufferRenderSynchronizer`,
numbered seeks), `Demuxer` (libavformat; HTTP headers, reconnects, 15 s read timeout, interruptible),
`VideoFormat` (format description + sample buffers), `AudioDecoder` (FFmpeg → float PCM, channel layout
kept), `TextSubtitles` (embedded SRT/ASS/WebVTT/mov_text → cues), `HEVCParameterSets`.

- **Passes the shared contract suite unchanged**, plus native tests: frames displayed in a window for
  H.264, HEVC, HDR10 and AV1; every fixture audio codec (AC3, EAC3, TrueHD, DTS, FLAC, AAC); rapid
  seeks; stop during load; reload; audio delay. Live test (AppCoreTests, read-only): Blocks (P5 MKV),
  GOAT (P8.1 `hev1` MP4) and Art (P7 MKV, base layer) stream from the owner's server, 4K frames shown,
  Dolby Vision metadata on P5/P8 frames, opened and positioned in ~1.3–1.6 s.
- **Colour must be in the format description.** VideoToolbox doesn't read colour from the `hvcC`/`avcC`
  atoms: without the extensions it tags HDR10 frames as BT.709 (washed-out SDR). The engine takes
  primaries/transfer/matrix from the stream's own parameter sets
  (`CMVideoFormatDescriptionCreateFromHEVCParameterSets`/`H264`), then from the container (FFmpeg's
  codec parameters often lack the VUI values). Tested by decoding with VideoToolbox. **Open: AV1**
  takes colour from the container only; check AV1 HDR in hardening.
- **The display layer must be in a window before frames are enqueued**; frames handed over outside a
  window are never shown. `redisplay()` re-enqueues from the current position (the player view calls
  it when it moves to a window). `displayedPixelBuffer()` is already converted for the screen, so its
  colour tags can't be used to check the stream.
- **What the plan may ask of it** is limited by `NativeFeature` (PlaybackPlanner): none of passthrough,
  profile 7 conversion, bitmap subtitles, libass or MPEG-TS are built, so plans don't use them
  (ASS shows as plain text, PGS isn't offered, P7 plays its base layer, EAC3 is decoded). Each later
  step adds its feature to `NativeFeature.built`.
- **Not enabled in the app yet** (`PlaybackEnvironment.conservative` has AVPlayer and MPV only):
  switching it on before bitmap subtitles would hide PGS on files MPV plays with them today.
- Known limits for hardening: a seek waits for a blocking network read to finish (up to the 15 s read
  timeout) before it starts; Annex B streams; **when the video renderer stops taking frames (display
  off with the lid closed was seen; likely also a minimized window or an iOS app in the background),
  playback stalls and seeks wait for their 10 s timeout** instead of carrying on with sound only.

## Step 3 (audio) as built, 2026-11-27

- **AC3/EAC3 go to `AVSampleBufferAudioRenderer` compressed** (`CompressedAudio`: one packet per
  sample buffer, `TrimDurationAtStart` for the frame straddling a seek). The system bitstreams them
  where the output takes them (HDMI: the receiver decodes, Atmos intact) and decodes them itself
  otherwise, which keeps Atmos as spatial audio on headphones that support it. Verified on macOS:
  the renderer accepts both with no error; the owner's EAC3 Atmos files (Blocks, GOAT) stream this
  way. **To verify on the Apple TV: the receiver shows Dolby Digital Plus / Atmos.**
- Everything else (TrueHD, DTS, FLAC, Opus, AAC…) is decoded by FFmpeg to float PCM with its channel
  layout. The plan's `compressedAudio` says which formats go compressed, for any track.
- **Audio-only restart** for track switches and delay changes: the audio queue and renderer are
  cleared, the file is re-read from the keyframe before the restart point (0.4 s ahead while
  playing) with already-queued video skipped by decode time, and buffering ignores audio until the
  new audio arrives. Tested: state stays "playing" and the clock keeps moving through a switch.
- **Audio session (iOS/tvOS):** playback category, movie mode (iOS: long-form video policy),
  multichannel content, preferred output channels = the route's maximum (up to 8), so decoded
  5.1/7.1 reaches a receiver as multichannel PCM. Build-verified only: check 5.1 PCM on the Apple TV.

## Step 4 (Dolby Vision and HDR details) as built, 2026-11-28

- **Profile 7 → 8.1 is a Swift port of libdovi's conversion** (`Native/DolbyVision/DolbyVisionRPU.swift`,
  `Profile7Conversion.swift`), not a call into libdovi. MPVKit does bundle libdovi 3.3.2 (all platforms), but
  its parser has `unimplemented!()` paths (polynomial interpolation) that panic, and a Rust panic across
  the C API aborts the app. The port throws instead, and that frame's RPU is dropped and counted
  ("RPUs dropped" in the stats). Extension metadata blocks (L1–L11, L254/255) are copied as raw bits.
- **What the conversion does** (libdovi mode 2): per access unit, `UNSPEC63` (enhancement layer) units are
  removed and each `UNSPEC62` RPU gets `disable_residual_flag = 1`, no NLQ, profile 8.1 matrices; for a
  **FEL** the reshaping curves become identity (without the EL, FEL curves would distort the base layer),
  a MEL keeps them. The format description gets `dvvC` profile 8, compatibility 1, no EL. Only
  single-track profile 7 (RPUs in the base layer's stream, as in MakeMKV/dovi_tool remuxes) is converted;
  anything else plays its HDR10 base layer.
- **Verified:** all 241 RPUs of Art's first 4 s (FEL; fixture `Fixtures/dolbyvision/art-p7-rpus.bin`)
  round-trip bit-exactly and convert **byte-identically to libdovi** (`LibdoviReferenceTests`, using the
  bundled libdovi as the oracle; the MEL branch too, via libdovi's mode 1). Live: Art streams from the
  server through the system Dolby Vision decoder, frames carry `DolbyVisionRPUData`, no RPU dropped, and
  the picture matches the base layer's (checked by eye from saved frames:
  `NATIVE_SNAPSHOT_DIR=<folder>` on `NativePlaybackIntegrationTests`).
- **HDR10 static metadata** (mastering display, MaxCLL/MaxFALL) from the container goes into the format
  description, so the system tone-maps with the real mastering range. HDR10+ needs nothing: VideoToolbox
  reads its SEI and attaches `HDR10PlusData` to frames (spike).
- **tvOS display criteria:** `PlayerAdapter.displayCriteria` (tvOS only) is the plan's frame rate and
  dynamic range as `AVDisplayCriteria`: the native engine uses its real format description (so Dolby
  Vision switches the TV to DV), AVPlayer the asset's own criteria, MPV a stand-in with the plan's signal.
  tvOS applies only what the user's Match Content settings allow. **The tvOS app sets it on its window in
  M6** (`avDisplayManager.preferredDisplayCriteria`, cleared when playback ends); build-checked only.
- `NativeFeature.built = [.passthrough, .profile7Conversion]`; planner goldens re-recorded (only the P7 rows changed).
- **Owner check, on the Apple TV with the DV TV (M6):** Art (and any P7 FEL/MEL remux) puts the TV in
  Dolby Vision mode and looks right.

## Step 5 (subtitles) as built, 2026-11-28

- **PGS, VobSub and DVB are decoded by FFmpeg to images** (`Native/BitmapSubtitles.swift`): each palette
  rectangle becomes a premultiplied BGRA `CGImage` with its place as fractions of the subtitle canvas (the
  decoder's: PGS presentation size, VobSub `size:`, DVB display definition; else the video size). They
  travel as `SubtitleText.images` through the same cue store and timeline as text, and the app draws them
  over the aspect-fit video rect (`SubtitleImagesOverlay` on the Mac; `PlayerModel.subtitlePictures`).
- **PGS has no end times:** a display set stays up until the next one (often an empty "clear" set), so every
  event ends the stream's previous cue (`SubtitleCueStore.close`); a cue nothing ends stops after 30 s.
  VobSub's own end times are used. Decoders are flushed on seeks and audio restarts so a display set cut
  by a jump doesn't merge with the next one. The rectangle's `forced` flag is kept for M5's forced-only mode.
- Tested on `subs_pgs.mkv` (decoder: image size, placement, palette alpha; engine: offered, shown, cleared,
  turned off) and the cue store's closing/dedup logic.
- `NativeFeature.built` now includes `.bitmapSubtitles`; planner goldens re-recorded.
- **The native engine is on in the app** (`PlaybackFactory.live`): native first, AVPlayer and MPV as the
  session's fallbacks. `CapabilityProbe` (AppCore, first version) gives the planner the real device: all
  three engines, hardware AV1 from VideoToolbox, and HDR10/HLG/Dolby Vision (plus HDR10+ on the Mac) when
  `AVPlayer.eligibleForHDRPlayback`; stereo PCM. tvOS details (DV TV, Match Content, HDMI channels and
  passthrough) come with M6.
- **Not built yet:** libass (`styledASS`): embedded ASS shows as plain text on the native engine, and ASS
  sidecars aren't offered there (MPV showed both styled before).

## Testing

- **Contract suite:** the existing one, unchanged, plus extra cases: DV signalling, passthrough
  format, PGS bitmaps.
- **Fixtures:** new local fixtures for HDR10 MKV (already have one), DV P8.1 and P5 (generated if the
  tooling allows, otherwise short read-only segments of the owner's files streamed in integration
  tests), multichannel DTS/TrueHD, PGS.
- **Owner checks on real hardware:** DV mode on the TV, Atmos on the receiver, frame-rate switching,
  picture quality against Infuse on the same files.

## Costs and risks

- **The largest single piece of the project.** This is a media engine, not a wrapper. It replaces
  much of what MPV does for us, so it needs the hardening step and the tests above, not shortcuts.
- **Direct use of FFmpeg's C API** (already linked through MPVKit). The static-linking LGPL issue in
  docs/licenses.md becomes more important to settle before release.
- **Unknowns the spike answers:** whether `AVSampleBufferDisplayLayer` accepts DV signalling built
  from MKV metadata on macOS and tvOS, and how passthrough behaves on the Mac.

## Decoding before the renderer (2026-11-28)

The engine first handed `AVSampleBufferDisplayLayer` compressed samples and let it decode. On the
owner's MacBook Pro (ProMotion, macOS 27.2) that dropped about one frame every 200 ms whenever nothing
else on screen redrew: every frame reached the renderer on time, the renderer's own metrics counted
them dropped (frame delay 0, not shown directly). Any other app redrawing (even the terminal) hid it.
QuickTime, Safari and Infuse were smooth on the same Mac. Bisected with idle background runs:

| Fed to the layer (Mac idle) | Dropped per second |
|---|---|
| Our engine, compressed, audio clock | 2–8 |
| Our engine, compressed, no audio | 2–8 |
| `AVAssetReader` compressed samples, host-clock timebase, 24/25/30 fps | 2–8 |
| `AVAssetReader` **decoded** frames (NV12 IOSurfaces) | 0 |
| Our engine with `VideoDecoder` (Dan in Real Life 25 fps H.264; GOAT 4K DV P8.1) | 0 |

Not the cause: Low Power Mode, the audio clock, the display refresh rate (display links asking
100/120 Hz changed nothing), the layer tree, other windows. So `VideoDecoder` (VTDecompressionSession,
decoder-native output format in IOSurfaces) now decodes on the video feed queue and the renderer
gets finished frames, at most `decodedLead` (0.5 s) ahead of the clock (decoded 4K is ~25 MB a
frame; peak app memory measured 269 MB on GOAT). Frames are released in presentation order once a
later decode timestamp has been fed. Frames before a seek target are decoded as references only
(`DoNotOutputFrame`). A lost session (`kVTInvalidSessionErr`) restarts at the next keyframe. Dolby
Vision metadata survives (`DolbyVisionRPUData` on the frames, live integration tests P5/P8.1/P7→8.1).

**Testing trap:** a foreground tool run keeps the terminal redrawing, which hides the drops. Measure
smoothness in an idle Mac (background run after a delay, nothing else animating) with the renderer's
counts in the `d` trace (`renderer: … dropped, … direct to display`).

## Engine structure (2026-11-29)

The engine was split by responsibility; behaviour is unchanged (same tests, same golden plans).

```
NativeEngine (PlayerAdapter: translates calls, sends events)
 ├─ PlaybackCore        the brain: transport state + intent, seeks, buffering rules, catch-up rate
 │   ├─ PlaybackClock   the only code that touches AVSampleBufferRenderSynchronizer (lint)
 │   └─ BufferPolicy    pure: stall / resume / end, and "may the clock start after this seek"
 ├─ NativeTracks        stream index ↔ TrackID
 ├─ SubtitleController  the subtitle to draw now; ASSRenderScheduler (one libass render at a time)
 ├─ PlaybackTracer      the Debug trace (engineLog); only watches
 └─ NativePipeline      coordinator below the main actor
     ├─ SampleQueues    the one lock, around PipelineState (a plain, tested value)
     ├─ DemuxLoop       the demux thread: open, seek, audio resync, read, route packets
     ├─ SubtitleSinks   text / bitmap / libass decoders
     ├─ AudioFeed       queue → audio renderer
     └─ VideoFeed       queue → VideoDecoder → FrameChain → RendererSink → video renderer
```

- **One seek path.** The opening seek, `seek(to:)`, redisplay and play-after-end are all a
  `SeekRequest` through `PlaybackCore.seek`. A newer seek supersedes one still waiting for its
  preroll: the older returns at once and leaves the clock alone, so scrubbing ends where the last
  seek went (before, every seek waited for its own preroll and set the clock on the way out).
- **Frame stages** (`Native/Frames/`): `FrameStage` is the interface for every step after decoding
  (upscaling, sharpening, interpolation, learned filters). Pictures in, any number out (2× for
  interpolation, none while a lookahead fills), `flush` on seeks, `drain` at the end, `configure`
  per file (may change size or frame rate). `FrameChain` runs them in order, times each, and leaves
  out a stage that fails, without stopping playback; what's left out shows in the stats overlay
  ("Processing Off"). The decoder now hands out `VideoFrame` (pixel buffer + timing; colour, HDR and
  Dolby Vision metadata ride as attachments, kept by `replacingPixels`), and `RendererSink` wraps
  each picture for the renderer at the last moment. tvOS display criteria use the chain's *output*
  frame rate. Only `PassthroughStage` exists (tests); a real stage is added with its
  `NativeFeature` in `NativeFeature.built`.
