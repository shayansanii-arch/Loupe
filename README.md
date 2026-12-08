# Loupe

An offline iPhone document scanner. First prototype: **Sweep Scan**.

Sweep Scan works like a hand-held flatbed scanner:

1. **Overview photo**: one photo of the whole page (48 MP when available). Loupe finds the page edges and flattens it. This is the geometric reference ("the map").
2. **Sweep**: start with the whole page in view, come closer, then sweep slowly row by row. Every frame is tracked on the page and regularly re-anchored to the overview, so errors do not build up. A live map shows what is covered at the target dpi.
3. **Stitch & compare**: sharp close-up frames are warped onto the page and blended over the overview. A side-by-side loupe compares the result with the single photo.

Modes: **Document** (~600 dpi, main camera) and **Texture** (1200 dpi goal, ultra-wide macro; output is capped at 60 MP in this prototype, so use small paper for full resolution).

## Run on your iPhone

1. Open `Loupe.xcodeproj` in Xcode.
2. Select the **Loupe** target › *Signing & Capabilities* › pick your team (Personal Team works).
3. Connect the iPhone, pick it at the top of the window, press **Run** (⌘R).
4. First time only: on the iPhone, *Settings › General › VPN & Device Management* › trust your developer certificate. Developer Mode must be on (*Settings › Privacy & Security › Developer Mode*).

Scans are saved in *Files › On My iPhone › Loupe*.

## Code map

| Path | What |
| --- | --- |
| `Loupe/Core/Registration.swift` | Image-to-image homography for documents: coarse translation + guided NCC patch matching + RANSAC |
| `Loupe/Core/SweepTracker.swift` | Frame-to-frame tracking chain, overview anchoring, coverage grid, keyframe choice, live hints |
| `Loupe/Core/Stitcher.swift` | Core Image warp + feathered blending of keyframes over the overview |
| `Loupe/Core/PageDetector.swift` | Vision page detection and flattening |
| `Loupe/Camera/` | AVFoundation: 48 MP overview photo, 4K portrait video for the sweep |
| `Loupe/Scan/` | Scan flow state and the per-frame engine |
| `Loupe/Views/` | SwiftUI screens |
| `Tools/SweepSim/` | Mac simulator: fakes a hand-held sweep over a page image and measures tracking error and stitch quality |

## Test the tracker on the Mac

```bash
Tools/SweepSim/run.sh path/to/page.png            # tracking only
STITCH=1 Tools/SweepSim/run.sh path/to/page.png   # + stitch, writes stitched.jpg
```

`page.png` should be a page rendered at 600 dpi. Last run (letter page, 570 simulated frames): no tracking loss, mean corner error 1.4 px at 600 dpi (0.06 mm), keyframe error at most 1.4 px, about 9 ms per frame on a Mac; mean pixel error vs the original drops from 19.3 (single blurred overview) to 5.4 (stitched).

## Not yet

OCR (Persian and other languages), animated intros (Lottie/Rive), manual corner editing, exposure matching between frames, tile-based output for very large scans, multi-page documents.
