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
                 ▼                                      ▼
   AVSampleBufferDisplayLayer  ◀── AVSampleBufferRenderSynchronizer (one clock) ──▶ AVSampleBufferAudioRenderer
   (VideoToolbox hardware decode, system HDR/DV presentation)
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
- **Dolby Vision profile 7's full enhancement layer** can't be reproduced on Apple hardware;
  conversion to 8.1 is the accepted approach.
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
