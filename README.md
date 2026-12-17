# FootScannerSTL — v0.2.0 BETA (untested)

[Русский](README.ru.md) · [Stable v1 — tested predecessor](https://github.com/DIMANYTK/FootScannerSTL/tree/stable-v1)

**Experimental, not device-tested.** `main` and `stable-v1` contain the earlier, manually tested single-frame scanner. This beta is a separate application with its own bundle identifier (`com.dimanytk.FootScannerSTL.beta`) and is not a replacement for the stable version.

## Changes

- StandardCyborgFusion, pinned to upstream commit `8c3bc698944ec41edaa6f627db15a6573e8e2af2` (MIT).
- Synchronized front TrueDepth and RGB buffers, highest Float32/Float16 depth resolution supported by the selected camera preset, calibrated unprojection, ICP registration and surfel fusion.
- A stationary, single-view scan of the sole for 3–12 seconds (default: 5). A 5-second preparation countdown is optional. Actual submitted, assimilated and rejected frame counts are displayed; the scan must never be treated as a fixed 150-frame acquisition.
- Height crop with a horizontal Y cut in the YZ orthographic view; contour crop in the XZ plantar view. Both operate on the same captured cloud, with no second camera view. Contour position, rotation, width and length are adjustable. Cropping is reversible until the editing screen is closed.
- The output is an **open measured plantar surface** with grid spacing selectable at 1.0, 1.5 or 2.0 mm, edge rejection and tiny-fragment removal. No closed hull or reconstructed unseen geometry is invented. A mesh preview is shown before exporting binary STL in millimeters.

## Build and installation

Use the [GitHub Actions build for beta](https://github.com/DIMANYTK/FootScannerSTL/actions) (macOS, XcodeGen, iOS 16+). The workflow checks the geometry/STL writer, builds an unsigned IPA and labels the artifact `BETA-UNTESTED`.

For a local macOS build:

```sh
git clone --branch beta https://github.com/DIMANYTK/FootScannerSTL.git
cd FootScannerSTL
git clone --recurse-submodules https://github.com/StandardCyborg/StandardCyborgCocoa.git Vendor/StandardCyborgCocoa
git -C Vendor/StandardCyborgCocoa checkout 8c3bc698944ec41edaa6f627db15a6573e8e2af2
git -C Vendor/StandardCyborgCocoa submodule update --init --recursive
brew install xcodegen
xcodegen generate
```

The SDK is a local SwiftPM dependency because it contains C++ targets with unsafe flags. Use an Xcode toolchain supporting Swift 6. Install the unsigned IPA with Sideloadly as before; it requires a compatible iPhone with a TrueDepth camera. A successful CI build does not prove that the scanner works on the phone.

## Test protocol (not yet validated)

1. Secure the phone with the front camera pointed at the underside of the foot. Keep the same viewpoint throughout. Place the sole in the center and use the smallest max-depth setting that still includes its entire surface, leaving other objects outside the acquisition range where possible.
2. Scan a rigid flat reference and a known-size object first; compare millimeter measurements and repeatability before relying on foot measurements.
3. Perform at least three repeated foot scans without deliberately moving the camera. Compare the surface and frame statistics. Do not rely on a very small accepted-frame count or a geometrically distorted scan.
4. Check camera orientation, the Y height cut, adjustable XZ silhouette, mesh gaps/edges, share dialog and STL dimensions on an iPhone 13. The upper and side surfaces cannot be inferred by a single-view scanner. Small non-rigid foot movements can still degrade tracking; stationary background can disturb ICP. Raw TrueDepth accuracy and absolute scale must be measured, not assumed.

## License

FootScannerSTL: see [LICENSE](LICENSE). Free for personal, educational and non-commercial use; commercial use requires a written agreement with the author. Licensing: [Telegram](https://t.me/dimanytk) or [Twitter/X](https://x.com/dimanytk).

StandardCyborgFusion is a separate third-party component under the [MIT license](https://github.com/StandardCyborg/StandardCyborgCocoa/blob/8c3bc698944ec41edaa6f627db15a6573e8e2af2/LICENSE). The beta workflow includes its original license with the distributed app; the app's custom license does not override this dependency's license.
