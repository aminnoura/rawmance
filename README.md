<p align="center"><img src="Resources/AppIcon-1024.png" width="128" alt="Rawmance icon: a camera aperture, half blurred and half sharp"></p>

# Rawmance

A native Mac app for the hours after a photo shoot. It rates thousands of RAW photos, finds the sharp
and the best ones, and edits them, all on your Mac.

![The review grid: sample photos rated from 1 to 10, with the top picks outlined](docs/review.png)

*Formerly called Blur Finder. If you used it, Rawmance copies your scores, edits, presets and settings
the first time it opens, and leaves the old data in place.*

## Install

1. Download the zip from the [latest release](https://github.com/aminnoura/rawmance/releases/latest).
2. Unzip it and move **Rawmance** to your Applications folder.
3. Open it and choose a folder of photos.

Requires macOS 15 or later, on Apple silicon or Intel. Releases are signed and notarized by Apple.

## Privacy

Rating, searching, aligning and editing run on your Mac. Photos are sent to an online service only if you
switch on AI and pick a cloud provider in Settings → AI Editor. AI is off by default, and Ollama and
LM Studio can run it locally. There is no account and no tracking.

## What it does

- **Review & Rank** — one scan rates every photo **1–10** and sorts it into **★ Top Pick**,
  **Good**, **Not Good** (dark/blank/accidental/document shots, failed faces) or **Blurry**, plus a
  scene type (sports, portrait, landscape, night, …). Filter by group, rating range and scene, select
  photos and delete, keep ("it's fine") or auto-edit them.
- **Auto Edit** — picks a look and settings for each scene and exports JPGs, without touching the originals.
- **Edit › Advanced tab** — expert tools modelled on RawTherapee, next to the Basic panel:
  wavelet contrast levels (7 detail sizes), tone equalizer, shadows/highlights with tonal width and
  radius, dynamic range compression, local contrast, RL deconvolution / unsharp mask with halo
  control, microcontrast, impulse and chroma noise reduction, RAW engine settings (lens profile,
  camera curve, moiré, manual NR), pastel/saturated vibrance, channel mixer, black & white filters,
  soft light, tone-curve modes, perspective, HaldCLUT film simulation import, and **Selective
  Editing**: ellipse/rectangle/whole-image spots with a soft transition, colour scope (ΔE), brightness
  range, excluding spots and their own adjustments, dragged into place on the photo.
- **Search** — finds photos by the text in them, e.g. a runner's bib number at a marathon (`11584`,
  or several: `11584, 2033`). Text is read on your Mac (Apple Vision) the first time and cached, so
  later searches are instant; matches are outlined, and tolerate misread digits (S→5, O→0, I→1, B→8)
  and numbers split in two. Turn on *Find small text* for distant runners. Copy the matches to a
  folder (one per runner) or Auto Edit them.

- **Align** — keeps one object, e.g. the ball at a football match, on the same spot in every photo.
  Box it once; it is found in the other photos on your Mac (helped by the shot just before in a
  burst) and each photo is cropped so the object lands exactly on the spot you choose. Pick the slide
  shape (16:9, 4:5, 9:16, …), how big the ball is in the slide, and the output size. The ball is
  pinned: in every slide it sits exactly on the spot at exactly that size, so only the background
  changes. Found balls are measured by their outline, and measured again in each full-size slide on
  export; a slide where that can't be done (wrong object, ball hidden) is left out and goes back to
  *Not sure*. The selection is a circle that snaps to a ball's edge; drag it or its corners to
  adjust, zoom up to 8×. Photos where the object is
  too close to the edge for an exact crop, or so far away that the slide would need more than the
  **Max zoom** (and look soft), are skipped (or included anyway, if you say so).
  Check the "not sure" ones (↩ = looks right, or drag a new box); every fix teaches the finder, and
  **Find Again Using My Fixes** retries the rest. **Play** previews the slideshow; **Export** writes
  numbered JPGs in shot order and/or an MP4 slideshow with crossfades. Right-click a photo in Review →
  *Align on This Object…* starts from it (from a selection: only those photos).

Switch with the segmented control in the toolbar (⌘1 – ⌘4; ⇧⌘F opens Search, ⇧⌘A Align). Settings: ⌘,

**Keyboard (grid and preview):** ← → ↑ ↓ move · **D** delete · **K** keep · Space select ·
↩ open preview · **⌘Z** undo delete · Esc close preview. D / K act on the selection if there is one.

**Deleting** has no confirmation: the photo disappears at once and an **Undo** bar gives you
5 seconds (⌘Z). After that the file moves to the **Trash**, or is deleted for good if you turned on
*Delete permanently* in Settings → General. Deletions still pending when you quit are carried out.

![The editor: a photo of the Acropolis split into after and before, with looks below and adjustments on the right](docs/editor.png)

![The Advanced tab of the editor, with wavelet levels, tone equalizer and other expert tools](docs/advanced.png)

## Build from source

Needs Xcode 26.

```sh
./build-app.sh
open build/Rawmance.app
```

Drag `build/Rawmance.app` into /Applications if you like.

Every push to `main` is also built on GitHub Actions (`.github/workflows/build.yml`, macOS 26 / Xcode 26).
The zipped app and the two command-line tools are attached to the run as an artifact for 30 days.
Those builds are not signed or notarized, so macOS blocks them at first; use a release instead.

Run the tests with `swift test`.

## How it works

- Supported RAW: CR2, CR3, CRW, NEF, NRW, ARW, SR2, SRF, DNG, RAF, ORF, RW2, PEF, SRW, 3FR, IIQ, ERF,
  KDC, MRW, X3F, RWL, MOS, GPR, … (anything macOS ImageIO can read). JPEG/HEIC/TIFF optional.
- Each file's embedded preview is read (fast, even over USB), normalised to 1024 px, split into a
  4×4 grid, and scored by variance of the Laplacian. The score is the **sharpest tile**, so a sharp
  subject on a blurry background isn't flagged.
- Images scoring below the threshold slider (default 30) are listed, blurriest first. The slider
  filters live — no rescan needed.

## Score cache (no re-testing)

Every analyzed file's score is saved to
`~/Library/Application Support/Rawmance/score-cache.plist`, keyed by path + size + modification date.

- **Scan** (⌘R) only analyzes new or changed files; everything else comes from the cache instantly,
  even after quitting the app or unplugging/replugging the drive.
- **Rescan Everything** (⇧⌘R, or the arrow next to Scan) ignores the cache and re-tests all files.
- Options → **Clear Cache for This Folder & Rescan** / **Clear Entire Cache**.
- The cache stores scores, not verdicts, so moving the threshold slider never needs a rescan.
  "Keep" decisions are remembered too; deleted files are dropped from the cache.

## Using it

- **Choose Folder** (⌘O) → scan starts automatically. **Scan** rescans.
- Card: **Keep** (false positive, hide it) · **Delete** · right-click → Reveal in Finder.
- Click a thumbnail for a big preview: ← / → navigate, **K** keep, **⌘⌫** delete, Esc close.
- **Delete All** deletes everything currently listed (after confirmation).
- Deletes go to the **Trash** by default (on external drives, the drive's own Trash). Volumes
  without Trash support (some exFAT/network) prompt to delete permanently instead.
- **Options**: include JPEG/HEIC, delete `.xmp` sidecars too (on by default), permanent delete,
  parallel reads (use 2 for slow spinning HDDs, 8 for SSDs).

## Tuning the threshold

`build/blur-score <folder-or-files>` prints scores for files, blurriest first. Run it on a few
photos you consider sharp vs. blurry and set the slider between them.

## Rating, Top Picks and Not Good

Every photo is rated **on-device** (0–100, shown as 1–10) from Apple's aesthetics model, sharpness, exposure
(clipping, mid-tones), face capture quality (eyes open, sharp, posed) and composition (subject
placement and size). Within each burst only the best frame can be suggested, so 30 near-identical
frames give one pick: a **Top Pick** is rated 9–10 *and* the best of its burst. **Not Good** = rated
1–2, or an obvious problem (almost black, blown out, document/screenshot, probably accidental,
main face with eyes closed). **Blurry** = below the blur threshold (rated 1–3). Each card says why.
"Keep" moves a photo to Good and is remembered. With AI on, **AI Judge** (on the Top Picks filter)
asks the AI to judge them like a competition judge (one cached call per photo, capped in Settings);
its suggested look/crop is used when you Auto Edit them.

## Auto Edit

1. **On-device analysis** (free): Vision scene labels, faces, horizon, subject, brightness/colour
   statistics and EXIF (ISO, shutter, light level) → scene category (sports, portrait, landscape,
   sunset, night, indoor, food, architecture, wildlife, …).
2. **Grouping** (free): shots of the same scene (time gap + visual similarity) share one decision.
3. **Recipe**: with AI off, a professional preset per scene adjusted to the measured light
   (harsh sun, clipping, high ISO, colour cast). With AI on, **one call per scene group**: the AI
   sees a 768 px preview (or only the text analysis) and returns the settings as JSON.
4. **Per photo** (free): exposure is normalised on a tiny draft render so the whole group matches;
   tilted horizons are levelled; noise reduction follows each photo's ISO.
5. **Render**: RAW is developed with Core Image's RAW engine (same as Photos), then highlights/
   shadows, clarity, tone curve, vibrance, sharpening, vignette → JPEG with EXIF/GPS kept.

Edited files go to an `Edited` folder inside the scanned folder (sub-folders mirrored), or a folder
you choose. **Originals are never modified.**

### Editor (double-click a card)

- **Live before/after** (drag the divider, or side by side) with an **adjustment panel**: look +
  strength (0–150 %), auto exposure, exposure, contrast, highlights, shadows, temperature, tint,
  vibrance, saturation, clarity, sharpen, noise reduction, vignette. Double-click a slider's label
  to reset it. **⌘S** saves (exports) the photo; leaving with unsaved changes asks first.
- **Over 120 looks**, sorted by family: portrait, landscape, street, cinema, film, vintage, night, food, black &
  white and more. The original 21: Classic (Natural, Vivid, Dramatic, Soft), Colour (Cinematic,
  Golden Hour, Cool Nordic, Portrait Film, Moody, Pastel, Cross Process), Film & Fade (Film, Matte,
  Faded, Bleach Bypass), Light (High Key, Low Key), Black & White (B&W, Sepia, Selenium, Infrared).
- **Crop & rotate**: crop with aspect presets (1:1, 4:5, 3:2, 16:9, 9:16 story, …) and thirds guides,
  rotate 90°, flip, straighten.
- **Presets**: save the current settings as a preset (crop excluded), apply to one photo or to the
  selection, import/export them as JSON (`~/Library/Application Support/Rawmance/presets.json`).
- **Copy / paste settings**: **⇧⌘C** copies, **⇧⌘V** pastes onto the selected photos (all, look only,
  light & colour, crop only, …) — or use the **Apply to** menu / right-click.
- Right-click → **Apply Look** changes the look of the selected photos and keeps their other settings.

- **More tools** in the editor: whites/blacks, **tone curve** (RGB + R/G/B), **colour mixer** (hue /
  saturation / luminance for 8 colours), **colour grading** (shadows, midtones, highlights + balance),
  texture, dehaze, **film grain**, **creative LUTs** (import `.cube` files), live **histogram** with a
  **clipping** view, a **look strip** with every look rendered on the photo, and **undo/redo** (⌘Z / ⇧⌘Z).
- **Masks & retouch** (on-device Vision): brighten/saturate the **subject**, darken or **blur the
  background** (fake bokeh), a **graduated sky** filter, and **skin smoothing** for portraits.
- **Ask AI** (with AI on): type "warmer and moodier" or "brighten the subject" and the AI changes the settings.
- Right-click → **Match Selected Photos to This Look** copies the look and matches colour balance.
- **Share** → contact sheet (PDF) or web gallery (HTML) of the edited photos.
- Grids show **100 photos per page** (200 / 500 / 1000 selectable; ⌘[ / ⌘] change page).

### Export formats

JPEG, HEIC, 16-bit TIFF or PNG (Settings → Export), or a one-click preset in the toolbar:
Instagram (1350 px JPEG), Web (2048 px), Email (1600 px), Print (full-size 16-bit TIFF, P3),
Archive (full-size HEIC, P3). Also in Settings → Export: a **file-name template**
(`{name} {date} {time} {seq} {scene} {look} {camera} {rating}`), a text/logo **watermark**, and
**Lightroom XMP sidecars** next to RAW originals (never overwriting another app's sidecar).

### AI providers (Settings → AI Editor)

| Provider | Where | Notes |
|---|---|---|
| Ollama | your Mac | free, private — e.g. `ollama pull qwen2.5vl:7b` (pick a vision model) |
| LM Studio | your Mac | free, private — load a vision model and start the local server |
| Google Gemini | cloud | fast, cheap, free tier |
| Anthropic Claude | cloud | excellent image understanding |
| Groq | cloud | very fast, free tier |
| DeepSeek | cloud | text only — gets the on-device analysis instead of the image |
| OpenAI, OpenRouter, Custom | cloud / any | any OpenAI-compatible endpoint |

Model and server URL are remembered per provider; **Refresh** lists installed/available models and
**Test Connection** checks it. API keys are stored in
`~/Library/Application Support/Rawmance/api-keys.json`, readable only by your user account
(not the Keychain: without an Apple Developer signature macOS would ask for the password after every rebuild).

**Keeping AI usage low:** one call per scene group (a 120-photo football match ≈ 8 calls), a hard
limit per run, optional review pass (off by default), "send image" can be turned off (text only),
and every answer is cached in `~/Library/Application Support/Rawmance/edit-cache` — running
again costs zero calls. If a call fails or the limit is reached, the on-device edit is used.

### Command line

`build/auto-edit` runs the same pipeline without the UI:

```sh
build/auto-edit --picks 10 <folder>                 # print the 10 best photos
build/auto-edit --analyze --verbose <files>         # show labels, scores and the chosen edit
build/auto-edit --out ~/Desktop/Edited --long-edge 2048 <folder>
build/auto-edit --style cinematic --strength 80 --format heic <folder>
build/auto-edit --preset instagram --watermark "© Me" --sheet sheet.pdf <folder>
build/auto-edit --recipe settings.json --xmp <folder>      # JSON keys override the automatic edit
build/auto-edit --ai ollama --model qwen2.5vl:7b <folder>   # cloud: export RAWMANCE_API_KEY=…
build/auto-edit --find-text 11584 --thorough <folder>       # photos showing bib 11584
# Align: ball boxed in IMG_0005 (x,y,w,h as shares of the photo, top-left origin), 16:9 slides
# with the ball on the left third, crop 8× the ball, plus a 1.5 s-per-slide MP4
build/auto-edit --align-ref IMG_0005.CR3 --align-box 0.456,0.142,0.021,0.032 --align-size 8x \
                --align-anchor 0.333,0.5 --align-aspect 16:9 --mp4 1.5 --out Slides <folder>
```

## Credits

The expert tools in the Advanced tab are modelled on those of [RawTherapee](https://rawtherapee.com). The code is
independent and built on Apple's Core Image; Rawmance is not affiliated with RawTherapee.

The photos in the screenshots are CC0 images from Wikimedia Commons; see [docs/PHOTOS.md](docs/PHOTOS.md).

## Licence

[MIT](LICENSE)
