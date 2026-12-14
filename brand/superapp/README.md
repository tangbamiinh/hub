# SuperApp — brand pack

The mark is an **orbit around a hub**: a thick ring is the hub itself (one place where every
conversation and every model lands), the solid core is the session you are in, and the two nodes on
the ring are the models and tools that plug into it. Ring + core + satellites read as "many things,
one centre" without drawing a literal hub-and-spoke network that every AI app already uses.

## Files

| File | Use |
|---|---|
| `superapp-icon.svg` / `superapp-icon-{1024,512,192,144,96,72,48}.png` | launcher icon, dark plate (squircle, r=232/1024) |
| `hub-mark.svg` / `hub-mark-{1024,512}.png` | mark only, transparent — site header, splash, docs |
| `superapp-icon-light-1024.png` | light-background contexts (README, print) |
| `superapp-adaptive-foreground.svg` / `-432.png` | Android adaptive foreground, 108 dp canvas, mark inside the 66 dp safe circle |
| `superapp-adaptive-background.svg` / `-432.png` | adaptive background layer, solid `#0B131F` |
| `superapp-adaptive-monochrome.svg` / `-432.png` | Android 13 themed-icon layer (transparent gaps, no strokes) |
| `superapp-lockup.svg` / `.png` | horizontal mark + wordmark (960×360) |
| `superapp-hero.svg` / `.png` | stacked hero banner with tagline (1600×900) |

## Palette

| Token | Hex | Role |
|---|---|---|
| ink | `#0B131F` (plate centre `#05080E`) | background plate / adaptive background |
| teal | `#12B892` → `#35D3BE` | ring, start of the gradient |
| azure | `#5FA6FF` | ring end, secondary node |
| paper | `#F2F6FB` | wordmark on dark |

Gradient runs bottom-left → top-right (`userSpaceOnUse`), so ring, core and nodes share one light
direction — do not apply per-element gradients, they drift out of sync.

## Wiring into Android (when you want it in the APK)

```bash
# legacy launcher icons
for d in mdpi:48 hdpi:72 xhdpi:96 xxhdpi:144 xxxhdpi:192; do
  res=${d%%:*}; px=${d##*:}
  cp brand/superapp/superapp-icon-$px.png android/app/src/main/res/mipmap-$res/ic_launcher.png
done
# adaptive icon (API 26+): res/mipmap-anydpi-v26/ic_launcher.xml
#   <adaptive-icon><background android:drawable="@mipmap/ic_launcher_background"/>
#     <foreground android:drawable="@mipmap/ic_launcher_foreground"/>
#     <monochrome android:drawable="@mipmap/ic_launcher_monochrome"/></adaptive-icon>
#   place the -432 pngs as mipmap-xxxhdpi/ic_launcher_{background,foreground,monochrome}.png
```

Keep the foreground inside the safe circle: the mark is already scaled to ~60 % of the 108 dp canvas,
so do not re-scale it per density.
