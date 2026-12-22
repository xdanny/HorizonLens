# HorizonLens · On Cue

A 20-second HyperFrames launch film. Calendar alerts and browser windows rush into the MacBook notch. The agenda opens, a click sends a ripple across the glass, and a whip-pan brings the next meeting onto a sunlit Studio Display. Three short feature shots lead into the refracted lens and wordmark.

The film animates the interface in a 2× canvas. It uses fictional events and a simulated pointer. The two displays show separate examples.

| Time | Picture and sound |
| --- | --- |
| 0–3.2 s | Five rising alerts collapse into a matte-black notch. Meet and 2m sit on opposite sides of the camera. |
| 3.2–8.2 s | Bass and a moving highlight introduce the 576 × 176 pt Island with a 28 pt radius. Focus moves from Architecture Review to 1:1 with Maya and Design QA Sync. The Join Zoom press lands at 7.22 s. |
| 8.2–13 s | The 316 × 36 pt resting pill opens into a 436 × 108 pt alert. The clock ticks from 00:15 to 00:11 as the progress line shifts to amber. |
| 13–17 s | Three beats each for the service orbit, privacy and keyboard controls, and six examples from the 23 supported languages. |
| 17–20 s | A ray-traced glass sphere turns against a split blue and amber light as the score resolves to D major. |

The orbit features Google Meet, Zoom, Microsoft Teams, Cisco Webex, FaceTime, Slack, Discord, Jitsi Meet and Whereby. The app also accepts custom links.

## Reproduce the film and poster

Run from `intro/` on macOS with system fonts. The verified build used Node 25.8.1, HyperFrames 0.10.60 and Homebrew FFmpeg 9.0.1. GSAP 3.14.2, both 4096 × 2304 landscapes and the stereo score are bundled in `assets/`. Keep that directory beside `index.html`. HyperFrames serves the large PNGs separately.

```sh
export PATH="/opt/homebrew/bin:$PATH"
mkdir -p .work/rush
npx hyperframes --version
npx hyperframes check --samples 20
npx hyperframes snapshot --at 4.2 --zoom 0,0,1920,1080 --zoom-scale 2 --no-end -o .work/rush/poster
cp .work/rush/poster/frame-00-at-4.2s.png poster.png
npx hyperframes render --fps 60 --quality high --workers 5 -o horizon-lens-intro.mp4
sh source/verify.sh
```

If the installed CLI differs, use `npx hyperframes@0.10.60` in place of `npx hyperframes`.

## Verify delivery

- `horizon-lens-intro.mp4` contains 1,200 H.264 High frames at 1920 × 1080, 60 fps, BT.709, plus 48 kHz stereo AAC-LC. Both streams start at zero and run for 20 seconds.
- `poster.png` is the 3840 × 2160 hero at 4.20 seconds, just before the cursor enters the agenda.
- `sh source/verify.sh` probes both files, measures loudness, checks decoded audio against the source at three beats and extracts 16 PNGs into `frames/`. Inspect `.work/keyframes.png`, `.work/cuts.png` and `.work/features.png` for cursor clearance, readable text and edge clipping. The HyperFrames DOM checks cannot measure contrast inside canvas text.

## Rebuild the score or twilight landscape

The 135 BPM score combines synthesized bass, percussion, chimes, clicks and stereo air sweeps. The seed and cue times are in `source/score.mjs`. The daytime artwork ships as `assets/alpine.png`. Rebuilding the twilight painting requires Apple Clang.

```sh
node source/score.mjs | /opt/homebrew/bin/ffmpeg -v error -y -f f32le -ar 48000 -ac 2 -i - assets/pacific.wav
sh source/paint.sh
```
