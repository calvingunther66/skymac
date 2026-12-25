#ifndef SKYMAC_SCREEN_IMAGE_H
#define SKYMAC_SCREEN_IMAGE_H

#include <CoreGraphics/CoreGraphics.h>

CF_ASSUME_NONNULL_BEGIN

// CoreGraphics' own screenshots. macOS still has them, but an app made for macOS 15 or later may
// not call them by name: Apple wants ScreenCaptureKit used instead. The recorder's change detection
// and its hiding of private windows were tuned on these images, so they stay until both have been
// measured on the others.

/// CGDisplayCreateImage: one display as it is, or nothing without the Screen Recording permission.
CGImageRef _Nullable ScreenImageCreateForDisplay(CGDirectDisplayID display) CF_RETURNS_RETAINED
    __asm__("_CGDisplayCreateImage");

/// CGWindowListCreateImage: the windows that \c options and \c window select, inside \c bounds.
CGImageRef _Nullable ScreenImageCreateForWindows(
    CGRect bounds, CGWindowListOption options, CGWindowID window, CGWindowImageOption imageOptions)
    CF_RETURNS_RETAINED __asm__("_CGWindowListCreateImage");

/// CGWindowListCreateImageFromArray: exactly the windows in \c windows, an array of window numbers.
CGImageRef _Nullable ScreenImageCreateFromWindows(
    CGRect bounds, CFArrayRef windows, CGWindowImageOption imageOptions)
    CF_RETURNS_RETAINED __asm__("_CGWindowListCreateImageFromArray");

CF_ASSUME_NONNULL_END

#endif
