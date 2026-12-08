# Loupe

An offline iPhone document scanner (SwiftUI, iOS 18+). Minimal, Apple-style interface; everything runs on the device.

- **Scan**: one photo per page. **Auto** finds the page edges live; **Manual** keeps the whole photo and you set the corners yourself (drag corners or edges, with a magnifier).
- **Flash**: Off, On (light stays on), or Flash (fires only when the photo is taken). The choice is remembered.
- **Multi-page**: Add Page puts more pages into the same PDF. Reorder-free review with per-page filter, crop, rotate, delete.
- **Import**: photos from the library or PDFs/images from Files become pages (edges found the same way).
- **Extract Text**: on-device text recognition (Persian, Arabic, English and more) from a saved scan, from the pages being reviewed, or straight from photos. Saved scans are searchable by their text.
- **Searchable PDF**: once the text is read, it is put invisibly under each page image, so the PDF can be searched and its text selected in any PDF app.
- **PDF tools**: Merge documents, Extract pages into a new document, Reorder or remove pages, Sign (draw once with a finger or Apple Pencil, then place and resize it on any page), Lock with a password, Compress (Small / Medium / Original, with file sizes). All on the Tools page, in each scan's menu, and Merge and Sign on Home.
- **ID Card**: front and back on one A4 page at real size.
- **Filters**: Original, Enhance, Magic Color, No Shadow, Lighten, Grayscale, B&W.
- **Paper sizes**: Auto, A3/A4/A5, B5, Letter, Legal, receipt, business card, photo, and custom sizes in mm.
- **Library**: search, Recents with page count, Share PDF, Share Images, rename, category, delete. Files are in *Files › On My iPhone › Loupe*.
- Back, Close (X) and Help (?) on every camera screen; every control has a full 44 pt touch area.

## Run on your iPhone

1. Open `Loupe.xcodeproj` in Xcode.
2. Select the **Loupe** target › *Signing & Capabilities* › pick your team.
3. Connect the iPhone, pick it at the top of the window, press **Run** (⌘R).

## Tests

`LoupeUITests` walks through every control (camera exit/back/help, flash modes, Auto/Manual, two-page scan, save, viewer, text, delete, ID card, imports, search, merge, reorder, extract, sign, lock, compress). On the Simulator the camera is replaced by a sample page photo.

```bash
xcodebuild test -project Loupe.xcodeproj -scheme Loupe -destination "platform=iOS Simulator,name=iPhone 17"
```

The tests use their own empty library, so running them on a phone leaves your scans alone.

## Code map

| Path | What |
| --- | --- |
| `Loupe/Core/PageDetector.swift` | Vision page detection and flattening |
| `Loupe/Camera/` | AVFoundation photo capture, torch/flash, preview frames; Simulator stand-in camera |
| `Loupe/Scan/ScanModel.swift` | Scan flow (camera → corners → review), imports, ID card, save |
| `Loupe/Scan/ScanStore.swift` | Library on disk: JPEG pages, multi-page PDF, recognized text |
| `Loupe/Scan/TextRecognizer.swift` | On-device OCR |
| `Loupe/Views/` | Home, Tools, camera, corner editor, review, viewer, PDF tools, signing |

## History

Sweep Scan (video) and then Detail Scan (guided close-ups stitched together) were tried and removed: on a real iPhone they failed too often.

## Not yet

Export to Word/Excel, translation, ID photo maker, book mode, auto-capture, finger/stain removal, folders and tags, Face ID lock.
