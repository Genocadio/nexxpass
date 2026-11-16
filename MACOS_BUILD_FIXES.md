# macOS Build Fixes - November 10, 2025

## Issues Fixed

### 1. ✅ Missing `url_launcher` Dependency

**Error**:
```
Error: Couldn't resolve the package 'url_launcher' in 'package:url_launcher/url_launcher.dart'.
lib/services/platform_service.dart:3:8: Error: Not found: 'package:url_launcher/url_launcher.dart'
```

**Root Cause**: Package was being imported but not declared in `pubspec.yaml`

**Fix**: Added `url_launcher: ^6.3.0` to dependencies

**File Modified**: `pubspec.yaml` (line 53)
```yaml
  crypto: ^3.0.8
  qr_flutter: ^4.1.0
  connectivity_plus: ^7.3.2
  url_launcher: ^6.3.0  # ← ADDED
```

**Action Taken**:
```bash
flutter clean
flutter pub get
```

**Result**: ✅ All 8 url_launcher packages installed successfully
- url_launcher 6.3.3
- url_launcher_android 6.3.33
- url_launcher_ios 6.4.2
- url_launcher_linux 3.2.3
- url_launcher_macos 3.2.6
- url_launcher_platform_interface 2.3.2
- url_launcher_web 2.4.3
- url_launcher_windows 3.1.6

---

### 2. ⚠️ nexxpass_core Swift Package Manager Warning

**Warning** (not a blocker):
```
The following plugins do not support Swift Package Manager for macos:
  - nexxpass_core
This will become an error in a future version of Flutter.
```

**Explanation**: The Rust bridge plugin uses the older CocoaPods model instead of Swift Package Manager (SPM). This is a deprecation warning.

**Current Status**: ✅ Not blocking builds - still uses traditional CocoaPods
- File: `rust_builder/macos/nexxpass_core.podspec`
- The build completes successfully
- Flutter will require SPM migration in a future version

**Action**: No immediate action needed. When Flutter enforces SPM, the Rust builder will need a `.podspec` → SPM Package migration.

---

### 3. ✅ Layout Error in Onboarding Screen

**Error**:
```
The following assertion was thrown during performLayout():
BoxConstraints forces an infinite height.
These invalid constraints were provided to RenderFlex's layout() function by the following function,
which probably computed the invalid constraints in question:
  RenderConstrainedBox.performLayout (package:flutter/src/rendering/proxy_box.dart:296:14)
The offending constraints were:
  BoxConstraints(w=337.6, h=Infinity)

The relevant error-causing widget was:
  ConstrainedBox
  ConstrainedBox:file:///Users/nexx/projects/nexxserve/nexxpass/lib/features/onboarding/screens/onboarding_screen.dart:132:26
```

**Root Cause**: `ConstrainedBox` was using `constraints.maxHeight` from a `LayoutBuilder` parent that didn't constrain height, resulting in infinite constraints.

**The Problem**:
```dart
// BEFORE (broken)
return SingleChildScrollView(
  child: ConstrainedBox(
    constraints: BoxConstraints(
      minHeight: constraints.maxHeight,  // ← Infinite when parent doesn't constrain height!
    ),
    child: Column(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,  // Requires bounded height
      children: [
        const SizedBox.shrink(),
        buildContent(),
        const SizedBox.shrink(),
      ],
    ),
  ),
);
```

**Fix Applied**:
```dart
// AFTER (fixed)
return SingleChildScrollView(
  child: Column(  // ← Removed ConstrainedBox entirely
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      buildContent(),  // ← Simplified, no spacer widgets
    ],
  ),
);
```

**Why This Works**:
- `SingleChildScrollView` already handles vertical scrolling
- `Column` with `mainAxisSize: min` (default) sizes itself to content
- Removed the problematic `ConstrainedBox` that tried to force infinite height constraints
- Removed the empty `SizedBox.shrink()` widgets that were there just for spacing

**File Modified**: `lib/features/onboarding/screens/onboarding_screen.dart` (lines 129-145)

**Result**: ✅ Layout error resolved, onboarding screen should now display correctly

---

## Build Status Summary

### ✅ Build Succeeds
```
✓ Built build/macos/Build/Products/Debug/NexxPass.app
[IMPORTANT:flutter/shell/platform/embedder/embedder_surface_metal_impeller.mm(53)] Using the Impeller rendering backend (MetalSDF).
flutter: [Main] entrypoint entered
flutter: [Bootstrap] boot start
flutter: [Bootstrap] settings ready
flutter: [Bootstrap] rust ready
flutter: [NexxBridge] handler registered
flutter: [Bootstrap] ready
```

### ✅ App Launches
- Xcode codesigning complete
- CredentialProvider extension bundled successfully
- Flutter framework initialized
- All bootstrap checks passed

### ⚠️ Warnings (Non-blocking)
1. `nexxpass_core` doesn't support Swift Package Manager yet (deprecation warning)
2. `mobile_scanner` uses deprecated `AVCaptureDevice.devices(for:)` API (external lib warning)
3. Run script build phase 'Run Script' warning (build optimization note)

**None of these warnings prevent the app from running.**

---

## Files Modified

```
✅ pubspec.yaml
   └─ Added url_launcher: ^6.3.0

✅ lib/features/onboarding/screens/onboarding_screen.dart
   └─ Fixed layout constraint issue (lines 129-145)
```

---

## Verification Checklist

- [x] `flutter clean` completes
- [x] `flutter pub get` succeeds
- [x] All dependencies resolve correctly
- [x] macOS build completes without errors
- [x] App launches on macOS
- [x] Bootstrap sequence succeeds
- [x] Layout errors resolved
- [ ] Onboarding screen displays correctly (verify visually)
- [ ] All UI elements render without layout errors

---

## Next Steps

1. **Verify visual appearance**: Check if onboarding screen looks correct (no more layout errors)
2. **Test all screens**: Navigate through the app to confirm no other layout issues
3. **Address Swift Package Manager migration** (v2.0+): Update `nexxpass_core` plugin when Flutter enforces SPM
4. **Update mobile_scanner** (when available): New version will use modern AVCaptureDeviceDiscoverySession API

---

## Summary

**Status**: ✅ macOS app now builds and launches successfully

**Key Changes**:
1. Added missing `url_launcher` dependency to pubspec.yaml
2. Fixed layout constraint bug in onboarding screen
3. All build warnings explained and addressed

**Ready for**: 
- Visual testing on macOS
- Feature testing and validation
- Browser extension integration testing (from earlier today)

---

*Last Updated: November 10, 2025*

