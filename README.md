# Loupe

An offline iPhone document scanner (SwiftUI, iOS 18+, Liquid Glass on iOS 26).

- **Quick Scan**: one photo, page edges detected live, editable corners with a magnifier, filters, save.
- **Detail Scan**: one overview photo of the whole page, then 4, 6 or 9 close-up photos. A page map shows which part is next, arrows say where to move, and the photo is taken automatically when the phone is in place. Every close-up is placed on the page by matching it against the overview, then all are blended into one sharp page (up to 600 dpi, 1200 dpi with the macro lens). A side-by-side loupe compares it with the single photo.
- **ID Card**: front and back on one A4 page at real size.
- **Filters**: Original, Enhance (paper color restored to white), Magic Color, No Shadow, Lighten, Grayscale, B&W.
- **Paper sizes**: Auto, A3/A4/A5, B5, Letter, Legal, receipt, business card, ID card, photo, and custom sizes in mm.
- **Library**: scans saved by category (Documents, Receipts, ID Cards, Notes, Books, Certificates, Photos, Other) as JPEG + PDF, also visible in Files › On My iPhone › Loupe.
- Back and Cancel on every screen; an animated intro the first time each mode is used, "?" replays it.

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
| `Loupe/Core/ShotLocalizer.swift` | Places a close-up on the page by matching it against the overview (multi-scale/rotation search, then refine); shot grid |
| `Loupe/Core/Stitcher.swift` | Core Image warp + feathered blending of keyframes over the overview |
| `Loupe/Core/PageDetector.swift` | Vision page detection and flattening |
| `Loupe/Camera/` | AVFoundation: full-resolution photos plus preview frames for live guidance |
| `Loupe/Scan/` | Scan flow, navigation, live shot guidance, filters, paper sizes, categories, saved-scan library |
| `Loupe/Views/` | SwiftUI screens |
| `Tools/SweepSim/` | Mac simulator: fakes hand-held close-ups around each tile and measures placement error; can stitch |

## Test placement on the Mac

```bash
Tools/SweepSim/run.sh path/to/page.png            # placement only
STITCH=1 Tools/SweepSim/run.sh path/to/page.png   # + stitch 4 shots, writes stitched.jpg
```

`page.png` should be a page rendered at 600 dpi. Last run: 72 of 75 simulated close-ups placed (off-center up to 30% of a tile, distance ±25%, rotation ±5°), none placed wrongly, mean corner error 1.9 px at 600 dpi.

## History

The first prototype used a continuous video "sweep". On a real iPhone it failed most of the time and was hard to use, so it was replaced by guided close-up photos, which are located one by one and never depend on each other.

## Not yet

OCR (Persian and other languages), multi-page documents, exposure matching beyond a simple gain, tile-based output for very large scans.
