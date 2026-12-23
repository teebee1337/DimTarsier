# Changelog

## 1.4.2 - 2026-12-23 06:26

- Improved rootful packaging compatibility and refreshed documentation.

## 1.4.1 - 2026-12-23 06:20

- Added package icon metadata for package managers.

## 1.4.0 - 2026-12-19 18:08

- Packaging: added rootful (`iphoneos-arm`) build support alongside rootless (`iphoneos-arm64`) by switching `THEOS_PACKAGE_SCHEME` to `?=` across the tweak and subproject Makefiles and adding `/Library/...` bundle path fallbacks in Settings and Control Center.
- Docs: updated `README.md` and `control` description to cover both rootless and rootful builds.

## 1.3.15 - 2026-12-19 18:05

- Tweak: switched shake-to-disable to `CMDeviceMotion.userAcceleration` at 25 Hz (with accelerometer fallback) so upright vertical shakes trigger symmetrically like sideways shakes, reset `gBlueLightClient` when `getBlueLightStatus:` fails so "Follow Night Shift" recovers after a CoreBrightness restart, rounded the oversized overlay square to an even dimension so `gMeshView` stays integer-aligned on all screen sizes, and synced window/context secure flags with `Clean Screenshots` so toggling it off includes the overlay in screenshots.
- Settings: removed the hardcoded version string fallback in favor of the bundle `Info.plist`, and switched schedule time formatting to a DST-safe wall-clock formatter with `NSCalendarMatchNextTime` for the picker date.
- Build & docs: stamped `CFBundleShortVersionString` and `CFBundleVersion` in both staged bundles from `control` during `after-stage::`, clarified the README mesh pattern count (12 meshes plus No Mesh), and removed external URLs and package IDs from the README prose.

## 1.3.14 - 2026-12-18 06:26

- Tweak: guarded Darwin notification and state callbacks until SpringBoard finishes launching so early-boot events cannot overwrite preferences or start timers prematurely, switched schedule evaluation to `autoupdatingCurrentCalendar`, and observed `NSSystemTimeZoneDidChangeNotification` so traveling across timezones updates the night schedule immediately.
- Settings: switched schedule formatting and time pickers to `autoupdatingCurrentCalendar` and live local timezone, guarded Section 3 sliders per-control with `sl.tracking` so holding a finger still never snaps back and unrelated slider touches never block Color Filter syncing, hardened App Rules against malformed plist values, and set `UIViewAutoresizingFlexibleWidth` on the App Rules search bar.

## 1.3.13 - 2026-12-18 06:21

- Tweak: skipped recalculating the next schedule boundary via `NSCalendar` on every timer update while the schedule timer is already armed for the same hours, and avoided a duplicate `stateChanged` broadcast on SpringBoard launch.
- Settings: propagated disabled state to inner `UIControl` subviews so VoiceOver announces disabled sliders/segments as dimmed and cannot modify them, cancelled pending slider flushes on Reset to Defaults, skipped redundant saves when re-tapping the active Mesh Pattern, and kept the Scheduled range subtitle synced with 12h/24h locale changes.

## 1.3.12 - 2026-12-18 06:18

- Tweak: added a 0.5s safety margin to schedule boundary timers against clock skew, cleared `CABackdropLayer` filters on overlay hide and skipped fade-out timers while the display is blanked, skipped redundant orientation relayouts when hidden or bounds are unchanged, and ignored pre-ready or duplicate `hasBlankedScreen` notifications.
- Control Center: moved `gCachedActive` refresh onto the main thread in `dtcc_stateChangedCallback` to eliminate a Darwin callback data race, and added a touch-end handler to flush pending vertical slider changes immediately on release.
- Settings: kept configured App Rules for uninstalled or offloaded apps visible so every counted rule can be managed, skipped queued App Rules icon decodes after navigating away, trimmed whitespace in App Rules search, and ensured deferred section-footer resizes complete after VoiceOver slider adjustments.

## 1.3.11 - 2026-12-18 06:12

- Tweak: coalesced burst `CBBlueLightClient` Night Shift rechecks with a main-queue generation guard, sanitized `tintMode`/`pixelShiftInterval` and `tintIntensity` with `isfinite()`, skipped unused fade transitions when switching to `0% No Mesh`, and folded Reduce Motion show transitions into a single `CATransaction`.
- Control Center: consolidated redundant `CFPreferencesAppSynchronize` calls in Color Filter and Pixel Mesh button taps and relaxed the expanded slider minimum height/width so landscape layouts do not clip button captions.
- Settings: serialized App Rules icon loading onto a dedicated background queue to prevent thread/XPC bursts while scrolling, flushed Extra Dimming before auto-enabling and deferred section-footer height animations until slider touch-up so rows do not jump mid-drag, reset armed Reset to Defaults confirmations on `viewWillDisappear:`, sanitized `tintMode`/`pixelShiftInterval` on load, and removed duplicate VoiceOver stops on slider, segment and time-picker caption labels.

## 1.3.10 - 2026-12-18 05:55

- Guarded wake-up Auto Brightness against transient `0.0` backlight readings right after screen wake with a short post-wake recheck, preventing daylight flashes.
- Switched schedule boundary calculation to `NSCalendar` time matching so 23h/25h DST transition nights fire on time.
- Hardened the Control Center module with `isfinite()` and tint-mode bounds checks, and skipped preference sync and hidden control updates while collapsed.
- Settings: restore Tint Strength to 50% when enabling a Color Filter from 0% (matching Control Center), load App Rules icons asynchronously with a fixed-size placeholder, flush pending slider debounces in `viewWillDisappear:`, and add reuse identifiers to root table cells.

## 1.3.9 - 2026-12-17 19:52

- Performance & hardening: fixed 32-bit `int` ABI cast for `-[TUCall status]` on arm64/arm64e, tightened shake reversal window so same-direction jolts cannot extend the timeout, load installed apps asynchronously in App Rules (with race-safe re-sorting if Clear All is tapped mid-load), skip expanded CC layout passes while collapsed, guard section-footer resize against off-screen table updates, clamp float and schedule preferences with `isfinite()` in both tweak and Settings, hide the dim layer at 0%, and trim unused calendar units in schedule calculation.
- Flush hygiene: deduplicated delayed slider flushes in Settings and flushed pending CC slider changes immediately on collapse.
- Accessibility & Settings polish: locale-aware 12h/24h schedule time formatting, hid the overlay window from VoiceOver, removed duplicate VoiceOver stops on CC caption labels, synced Extra Dimming `accessibilityValue` and App Rules segment labels, auto-scrolled the Mesh Pattern picker to the active pattern, added a "No Matching Apps" empty search state, and enabled font-size fitting on the Settings header subtitle.

## 1.3.8 - 2026-12-17 19:33

- Prevented off-screen backlight readings from latching Auto Brightness when preferences or automation notifications arrive while the display is asleep.
- Fixed edge cases where the overlay window could stay unhidden at 0 opacity or skip its initial fade-in animation, and hid the mesh view when `0% No Mesh` is selected.
- Improved Disable During Calls to check `currentAudioAndVideoCalls` first so FaceTime Video calls are reliably detected, and cleared frontmost app-rule overrides immediately when that app's rule is edited.
- Control Center module now avoids slider snap-back during the 60ms debounce window, skips unnecessary `prefsChanged` work while collapsed, and avoids redundant writes when only one cycle pattern is selected.
- Settings polish: re-sort App Rules immediately after Clear All, disable Select All in CC Cycle Patterns when all patterns are selected, clarify identical schedule start/end times, and list all active Standby triggers in the header subtitle.

## 1.3.7 - 2026-12-17 19:11

- Hardened Clean Screenshots layer masking against a nil backdrop view by avoiding Objective-C array literals.
- Fixed Disable During Calls status check so ringing, dialing and held calls are treated as active calls while ended calls still clear immediately.
- `com.tb.dimtarsier/meshChanged` now fires on mesh changes from Settings and Control Center as well as `cycleMesh`.
- Schedule timer now re-arms automatically on significant time, timezone and DST changes, and schedule minutes are bounds-checked on load.
- Reduced idle work during trigger polling by caching overlay frame/shift state, skipping redundant shake-stop dispatches and avoiding duplicate `stateChanged` broadcasts on manual toggles.
- Control Center module now observes `prefsChanged` to live-sync expanded controls, and automatically restores a 50% tint strength if enabling a color filter while strength is 0%.
- Settings polish: live-active checks for mesh preview hint and auto-enable, immediate slider flush on touch-up, live-synced Tint Strength slider and Mesh Pattern picker checkmark, and no brief Active flicker on Reset to Defaults.

## 1.3.6 - 2026-12-15 08:09

- Schedule now flips on time: a one-shot timer armed for the next start/end boundary replaces the 60 second poll lag (the poll still covers Night Shift and Reduce White Point).
- Shake to disable is harder to trip accidentally: the second spike must reverse direction, so a single hard knock or drop no longer counts as a shake.
- Calls: DimTarsier checks each TUCall status, so a just-ended call no longer keeps the overlay hidden after hangup.
- Clean Screenshots now sets the capture-exclusion mask on the dim, mesh and tint layers too, not just the window.
- Rotation relayout also listens for status bar orientation changes alongside device orientation.
- New automation: post `com.tb.dimtarsier/cycleMesh` to advance the mesh pattern using the CC cycle selection, and listen on `com.tb.dimtarsier/meshChanged` for changes.
- Mesh pattern definitions and names now live in one shared helper used by the tweak, Settings swatches and the Control Center module, so previews cannot drift from the real mesh.
- README now documents the Disable During Calls option.
