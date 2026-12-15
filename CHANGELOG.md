# Changelog

## 1.3.6 - 2026-12-15 08:09

- Schedule now flips on time: a one-shot timer armed for the next start/end boundary replaces the 60 second poll lag (the poll still covers Night Shift and Reduce White Point).
- Shake to disable is harder to trip accidentally: the second spike must reverse direction, so a single hard knock or drop no longer counts as a shake.
- Calls: DimTarsier checks each TUCall status, so a just-ended call no longer keeps the overlay hidden after hangup.
- Clean Screenshots now sets the capture-exclusion mask on the dim, mesh and tint layers too, not just the window.
- Rotation relayout also listens for status bar orientation changes alongside device orientation.
- New automation: post `com.tb.dimtarsier/cycleMesh` to advance the mesh pattern using the CC cycle selection, and listen on `com.tb.dimtarsier/meshChanged` for changes.
- Mesh pattern definitions and names now live in one shared helper used by the tweak, Settings swatches and the Control Center module, so previews cannot drift from the real mesh.
- README now documents the Disable During Calls option.
