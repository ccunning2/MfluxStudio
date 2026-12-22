# Mflux Studio

A native SwiftUI front end for [mflux](https://github.com/mflux-community/mflux). It drives the installed `mflux-*` CLIs.

The UI is generated from `mflux-capabilities --format json`, so every pipeline (FLUX.1, Qwen, Z-Image, FLUX.2/3, FIBO, Krea 2, Kontext, fill, ControlNet, SeedVR2 upscale…) shows exactly the options it honours. Ignored, rejected and deprecated flags are hidden. Conditional flags carry a note.

## Build

    ./build.sh            # -> build/Mflux Studio.app
    ./build.sh --install  # also copies to ~/Applications

Requires macOS 14+ and Swift 5.10+ (Xcode command line tools).

## Features
- Pipeline picker grouped into Text to Image / Edit & Inpaint / Guided & ControlNet / Upscale
- Model picker with suggested built-ins, HF repo or local folder; quantization
- Size presets, steps, guidance, random or fixed seeds, batch count
- Drag-and-drop image wells for init images, masks and references (from Finder or the history)
- LoRA list with scales
- Generated "Advanced" section covering every other option
- Live progress (step, ETA), optional live step previews, Stop (⌘.), job queue
- History gallery: reuse settings or seed, use as input, copy command line, drag out to Finder
- Log console (⌘L)

Settings (⌘,): mflux bin folder (auto-detected) and output folder (default `~/Pictures/Mflux Studio`).
App data: `~/Library/Application Support/Mflux Studio/`.
