# FootScannerSTL — instructions for contributors and coding agents

Read [docs/HANDOFF_0546.md](docs/HANDOFF_0546.md) before modifying the scanner. Inspect the actual source and current branch HEAD; the handoff documents one known-good build, not necessarily every later change.

## Non-negotiable product requirements

- This is a minimal iOS TrueDepth scanner for the underside of a foot, intended to provide measured geometry for an insole workflow.
- Acquire the sole from **one fixed camera viewpoint**, not a walk-around scan. Capture multiple frames over a few seconds; use rigid tracking/fusion to compensate for small movements, and reject bad frames. No side/top camera shots.
- Before export, show the **same captured geometry** in two orthographic projections: side YZ for an upper horizontal Y clipping plane; bottom XZ for a movable, rotatable, resizable foot-shaped mask. Keep the original cloud intact while editing.
- Export a binary STL in millimeters, with an open measured plantar surface. Do not invent hidden geometry, close the foot volume, or smooth away real relief merely for visual appeal.
- Preserve the lightweight capture/countdown UI and the manually selectable scan duration. Do not silently convert sensor uncertainty into a claim of metric accuracy.
- Keep filenames ASCII with underscores; timestamp exported scan files using HHmm. Use conventional fixed filenames for source, project manifests, and agent instructions.

## Branch policy

- `main` and `stable-v1`: previously device-tested single-frame version. Do not alter or merge into these branches without explicit approval.
- `beta`: experimental StandardCyborgFusion integration. All experimental builds must remain clearly marked **BETA / UNTESTED** until the owner actually tests them on the iPhone. A successful CI build is not physical validation.
- Do not overwrite stable files, tags, or releases. For further experimental work, use a beta commit or a separate development branch and retain the prior commit. Do not label an IPA or release stable without the owner's confirmation.

## Build and verification

- Read `project.yml` and `.github/workflows/build.yml`. Build uses XcodeGen, Swift 5 app code, iOS 16+, a local pinned StandardCyborgCocoa Swift package (MIT), and an unsigned IPA for Sideloadly.
- Always run the synthetic tests in `Tests/SurfaceTests.swift`. If changing acquisition or fusion, also inspect upstream SDK API/coordinate conventions, sensor format, byte stride and thread lifecycle.
- Never assume geometry quality from compilation alone. The iPhone 13 still needs repeatability and known-size reference tests.
- Update this handoff or add a new timestamped handoff when behavior, dependencies, branch status, builds or unresolved bugs change. Record what was actually tested; distinguish hypotheses from observations.
