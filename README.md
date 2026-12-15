# DimTarsier

A configurable rootless OLED pixel-mesh dimmer for jailbroken iOS 15+.

DimTarsier tiles pure `#000000` pixels at 1:1 native physical resolution (`UIScreen.nativeScale`) with nearest-neighbor sampling so alternating OLED pixels switch completely off while keeping colors accurate.

## Features

- **13 OLED Pixel Mesh Patterns:** From subtle to pitch-black: 12.5% Staggered Dots, 25% Fine Mesh, 33% Diagonal Mesh, 37.5% Bayer Dither, 44% Micro Grid, 50% Checkerboard, 50% 2x2 Block Mesh (reduces PenTile color fringing), 67% Deep Diagonal, 75% Deep Mesh, 88% Pitch Night, Horizontal Scanlines, Vertical Scanlines or No Mesh (tint/dim only).
- **Pixel Shifting (OLED Care):** Shifts the mesh by 1 physical pixel every `15s`, `30s`, `60s` or `120s` so the same subpixels do not stay lit continuously.
- **Extra Dimming & Night Tint:** Optional translucent black dim (`0%` to `85%`) and Warm, Amber or Deep Red filters (`0%` to `100%`). The tint uses a hardware `CABackdropLayer` RGB `colorMatrix` filter beneath the dim layer, so pure black pixels stay fully off with no haze.
- **Control Center Toggle & Long-Press Menu:** Native template white tarsier glyph (`CCSupport`) that syncs live with Settings and auto-triggers. Tap to toggle on/off, or press and hold for a vertical Extra Dimming slider (`0%` to `85%`) with Color Filter and customizable Mesh cycle buttons underneath (**Settings > DimTarsier > CC Cycle Patterns**).
- **Auto-Triggers & Night Schedule:** Auto-enable below a chosen brightness threshold (with hysteresis), during a custom night schedule (supports overnight ranges like `22:00` to `07:00`), whenever Reduce White Point is active or while Night Shift is active. Stacks cleanly with AdvancedBrightnessSlider.
- **Per-App Rules:** Set any app to Off (hide DimTarsier while it is open, handy for Camera or Photos) or On (force it on). A manual toggle or shake overrides the rule until you leave the app, and rules pause on the Lock Screen.
- **Shake to Disable:** Enabled by default. Shake your iPhone twice to turn DimTarsier off immediately from any app or the Lock Screen if the screen gets too dark to read.
- **Clean Screenshots & Live Settings:** Optionally excludes the mesh and tint from screenshots and screen recordings without flashing. All settings apply live with no respring needed, and fade/crossfade transitions respect Reduce Motion.
- **Disable During Calls:** Optionally hides DimTarsier while a cellular, FaceTime or VoIP call is active (toggle or shake during the call overrides it until the call ends).

## Installation & Setup

1. Grab the latest `.deb` from the [Releases](https://github.com/teebee1337/DimTarsier/releases) page and install it with Sileo, Zebra or `dpkg -i`.
2. Respring your device (`sbreload`).
3. Add the toggle in **Settings > Control Center > DimTarsier**.
4. Configure patterns, pixel shifting, tint, triggers, schedule and app rules in **Settings > DimTarsier**.

## Compatibility

- **iOS:** 15.0+ (tested on iPhone 13 Pro, iOS 15.1.1, Dopamine / ElleKit)
- **Architecture:** Rootless `iphoneos-arm64` (`arm64` + `arm64e`)
- **Dependencies:** `mobilesubstrate` (or ElleKit), `preferenceloader`, `com.opa334.ccsupport`

## Automation (Darwin Notifications)

DimTarsier listens for these Darwin notifications so Shortcuts helpers (such as Powercuts), scripts or other tweaks can control it:

| Notification | Effect |
| --- | --- |
| `com.tb.dimtarsier/enable` | Turns DimTarsier on (safe to post repeatedly) |
| `com.tb.dimtarsier/disable` | Turns DimTarsier off (safe to post repeatedly) |
| `com.tb.dimtarsier/toggle` | Flips the current state |
| `com.tb.dimtarsier/cycleMesh` | Advances to the next mesh pattern in the CC cycle selection |
| `com.tb.dimtarsier/prefsChanged` | Reloads preferences from `com.tb.dimtarsier` |

The current state is published on `com.tb.dimtarsier/stateChanged` (notify state `1` = active, `0` = off), and mesh changes are announced on `com.tb.dimtarsier/meshChanged`. From a shell:

```bash
notifyutil -p com.tb.dimtarsier/enable
notifyutil -g com.tb.dimtarsier/stateChanged
```

## Building from Source

Requires [Theos](https://theos.dev/) with an iOS 15+ SDK and no spaces in the build path:

```bash
make clean
make package FINALPACKAGE=1
```

The tweak, Settings bundle (`Preferences/`) and Control Center module (`CCModule/`) build as Theos subprojects.

## Notes & Trade-Offs

- On diamond PenTile OLED panels, 50% and 75% physical-pixel meshes can make very small text look slightly textured; 25% Fine Mesh or 33% Diagonal Mesh usually reads cleanest.
- With Display Zoom enabled, iOS scales the screen so the mesh cannot map 1:1 to physical pixels. Settings shows a warning when this is detected.
- Protected DRM video layers (such as Apple TV+ or Netflix) may occasionally render independently of system overlays.
- When DimTarsier is off, the overlay window is hidden. The pixel-shift timer, trigger polling and accelerometer shake listener all pause whenever the screen turns off, preventing pocket triggers and standby battery drain.

## License

MIT. See [LICENSE](LICENSE).
