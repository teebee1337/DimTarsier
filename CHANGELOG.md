# Changelog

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
