# DimTarsier

Rootless iOS tweak that dims the screen by switching real OLED pixels completely off. DimTarsier tiles pure `#000000` pixels at 1:1 native physical resolution (`UIScreen.nativeScale`) with nearest-neighbor sampling, so brightness drops without shifting colors or adding haze to pure black. Layer optional alpha dimming and a warm tint underneath if you want more, or let it follow brightness, Reduce White Point, Night Shift or your night schedule on its own.

Works on rootless jailbreaks with ElleKit (tested on iPhone 13 Pro, iOS 15.1.1, Dopamine) on iOS 15.0+ (`arm64` and `arm64e`), and needs `preferenceloader` and `com.opa334.ccsupport` for the Settings page and Control Center toggle.

<p align="center">
  <a href="https://buymeacoffee.com/turkbro" target="_blank"><img src="https://cdn.buymeacoffee.com/buttons/v2/default-yellow.png" alt="Buy Me A Coffee" height="41"></a>
</p>

## What you get

Grab the prebuilt `.deb` from the [Releases](https://github.com/teebee1337/DimTarsier/releases) page, install it with Sileo, Zebra or `dpkg -i`, then respring (`sbreload`) and add the toggle in **Settings > Control Center > DimTarsier**. Everything applies live, no respring needed for changes.

- **13 OLED pixel mesh patterns**, from the 12.5% Staggered Dots up to 88% Pitch Night (plus Horizontal and Vertical Scanlines, or No Mesh if you only want dimming and tint). The 50% 2x2 Block Mesh reduces PenTile color fringing, and 25% Fine Mesh or 33% Diagonal Mesh usually read cleanest for small text.
- **Pixel shifting for OLED care:** the mesh steps by 1 physical pixel every 15, 30, 60 or 120 seconds so the same subpixels do not stay lit continuously.
- **Extra dimming and night tint:** a translucent black dim (0% to 85%) layered over Warm, Amber or Deep Red color filters (0% to 100%). The tint is a hardware `CABackdropLayer` RGB `colorMatrix` filter beneath the dim layer, so pure black stays fully off with no haze.
- **Control Center toggle and long-press menu:** tap to toggle, or press and hold for a vertical Extra Dimming slider with Color Filter and customizable Mesh cycle buttons underneath (**Settings > DimTarsier > CC Cycle Patterns**). It syncs live with Settings and auto-triggers.
- **Auto-triggers and night schedule:** auto-enable below a chosen brightness threshold (with hysteresis so it does not flicker), during a custom schedule (overnight ranges like 22:00 to 07:00 work), whenever Reduce White Point is active, or while Night Shift is active. Stacks cleanly with AdvancedBrightnessSlider.
- **Per-app rules:** set any app to Off (hide DimTarsier while it is open, handy for Camera or Photos) or On (force it on). A manual toggle or shake overrides the rule until you leave the app, and rules pause on the Lock Screen.
- **Shake to disable** (on by default) and **Disable During Calls:** shake twice to turn DimTarsier off immediately if the screen gets too dark to read, and optionally hide it during cellular, FaceTime or VoIP calls. Toggling or shaking during a call overrides it until the call ends.
- **Clean screenshots:** optionally exclude the mesh and tint from screenshots and screen recordings without flashing. Fades respect Reduce Motion, and when DimTarsier is off the overlay window hides while the pixel-shift timer, trigger polling and accelerometer listener pause with the screen, so there is no standby battery drain.

## Automation

Shortcuts helpers (such as Powercuts), scripts and other tweaks can post Darwin notifications to control DimTarsier:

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

## Notes

- On diamond PenTile OLED panels, the 50% and 75% meshes can make very small text look slightly textured. Try 25% Fine Mesh or 33% Diagonal Mesh first.
- With Display Zoom enabled, iOS scales the screen so the mesh cannot line up 1:1 with physical pixels. Settings warns you when this is detected; Standard zoom gives the cleanest result.
- Protected DRM video layers (such as Apple TV+ or Netflix) may occasionally render independently of the system overlay.

## Building

Requires [Theos](https://theos.dev/) with an iOS 15+ SDK and no spaces in the build path. The tweak, Settings bundle (`Preferences/`) and Control Center module (`CCModule/`) build as Theos subprojects:

```bash
make clean
make package FINALPACKAGE=1
```

## Donations

If DimTarsier makes late-night reading easier and you'd like to help keep it maintained:

<a href="https://buymeacoffee.com/turkbro" target="_blank"><img src="https://cdn.buymeacoffee.com/buttons/v2/default-yellow.png" alt="Buy Me A Coffee" height="41"></a>

## License

MIT. See [LICENSE](LICENSE).
