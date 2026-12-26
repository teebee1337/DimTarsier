<p align="center">
  <img src="https://teebee1337.github.io/assets/icons/com.tb.dimtarsier.png" width="96" height="96" alt="DimTarsier icon">
</p>

<h1 align="center">DimTarsier</h1>

<p align="center">
  iOS tweak that dims OLED screens by switching real physical pixels completely off at 1:1 native resolution (<code>UIScreen.nativeScale</code>) with nearest-neighbor sampling, dropping brightness without shifting colors or adding haze to pure black.
</p>

<p align="center">
  <a href="https://teebee1337.github.io/">APT Repo</a> &middot;
  <a href="https://github.com/teebee1337/DimTarsier/releases">Releases</a>
</p>

<p align="center">
  <a href="https://buymeacoffee.com/turkbro" target="_blank"><img src="https://cdn.buymeacoffee.com/buttons/v2/default-yellow.png" alt="Buy Me A Coffee" height="40"></a>
</p>

Supports both rootless (`iphoneos-arm64`, ElleKit, tested on iPhone 13 Pro, iOS 15.1.1, Dopamine) and rootful (`iphoneos-arm`, build-tested) jailbreaks on iOS 15.0+ (`arm64` and `arm64e`). Requires PreferenceLoader and CC Support for the Settings page and Control Center toggle.

## Install

- **APT Repo (Recommended):** Add `https://teebee1337.github.io/` in Sileo, Zebra or Cydia ([open repo page](https://teebee1337.github.io/) for one-tap add buttons) and install **DimTarsier**.
- **Manual `.deb`:** Download the rootless (`iphoneos-arm64`) or rootful (`iphoneos-arm`) `.deb` from [Releases](https://github.com/teebee1337/DimTarsier/releases) and install via Sileo, Zebra or `dpkg -i`.
- Respring (`sbreload`) after installing and add the toggle in **Settings > Control Center > DimTarsier**. All settings apply live with no respring needed for changes.

## Features

- **12 OLED pixel mesh patterns:** From 12.5% Staggered Dots up to 88% Pitch Night, plus Horizontal and Vertical Scanlines or No Mesh if you only want dimming and tint. The 50% 2x2 Block Mesh reduces PenTile color fringing, while 25% Fine Mesh and 33% Diagonal Mesh usually read cleanest for small text.
- **Pixel shifting for OLED care:** Steps the mesh by 1 physical pixel every 15, 30, 60 or 120 seconds so the same subpixels do not stay lit continuously.
- **Extra dimming and night tint:** Layers translucent black dimming (0% to 85%) over hardware `CABackdropLayer` Warm, Amber or Deep Red RGB `colorMatrix` filters (0% to 100%) so pure black stays fully off with no haze.
- **Control Center toggle and long-press menu:** Tap to toggle, or press and hold for a vertical Extra Dimming slider with Color Filter and customizable Mesh cycle buttons underneath (**Settings > DimTarsier > CC Cycle Patterns**). Syncs live with Settings and auto-triggers.
- **Auto-triggers and night schedule:** Auto-enable below a brightness threshold (with hysteresis to prevent flicker), during a custom schedule (overnight ranges like 22:00 to 07:00 work), whenever Reduce White Point is active or while Night Shift is active. Stacks cleanly with AdvancedBrightnessSlider.
- **Per-app rules:** Set any app to Off (hide DimTarsier while open, useful for Camera or Photos) or On (force it on). A manual toggle or shake overrides the rule until you leave the app, and rules pause on the Lock Screen.
- **Shake to disable & Disable During Calls:** Shake twice to turn DimTarsier off immediately if the screen gets too dark to read, and optionally hide it during cellular, FaceTime or VoIP calls.
- **Clean screenshots & zero standby drain:** Optionally exclude the mesh and tint from screenshots and screen recordings without flashing. Fades respect Reduce Motion, and when DimTarsier is off the overlay window hides while timers, trigger polling and motion listeners pause with the screen.

## Automation

Shortcuts helpers, scripts and other tweaks can post Darwin notifications to control DimTarsier:

| Notification | Effect |
| :--- | :--- |
| `com.tb.dimtarsier/enable` | Turns DimTarsier on (safe to post repeatedly) |
| `com.tb.dimtarsier/disable` | Turns DimTarsier off (safe to post repeatedly) |
| `com.tb.dimtarsier/toggle` | Flips the current state |
| `com.tb.dimtarsier/cycleMesh` | Advances to the next mesh pattern in the CC cycle selection |
| `com.tb.dimtarsier/prefsChanged` | Reloads preferences from `com.tb.dimtarsier` |

The current state is published on `com.tb.dimtarsier/stateChanged` (notify state `1` = active, `0` = off), and mesh changes are announced on `com.tb.dimtarsier/meshChanged`:

```bash
notifyutil -p com.tb.dimtarsier/enable
notifyutil -g com.tb.dimtarsier/stateChanged
```

## Notes

- On diamond PenTile OLED panels, the 50% and 75% meshes can make very small text look slightly textured. Try 25% Fine Mesh or 33% Diagonal Mesh first.
- With Display Zoom enabled, iOS scales the screen so the mesh cannot align 1:1 with physical pixels. Settings warns when Display Zoom is detected; Standard zoom gives the cleanest result.
- On displays that always downsample rendering even in Standard mode (such as iPhone 12/13 mini and Plus models), the mesh cannot align 1:1 with physical pixels. 50% 2x2 Block Mesh or Extra Dimming usually looks cleanest there.
- Protected DRM video layers (such as Apple TV+ or Netflix) may occasionally render independently of the system overlay.

## Building

Requires Theos with an iOS 15+ SDK and no spaces in the build path. The tweak, Settings bundle (`Preferences/`) and Control Center module (`CCModule/`) build as Theos subprojects:

```bash
# Rootless (iphoneos-arm64):
make clean package FINALPACKAGE=1

# Rootful (iphoneos-arm):
make clean package THEOS_PACKAGE_SCHEME= FINALPACKAGE=1
```
