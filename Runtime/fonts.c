// SPDX-License-Identifier: Apache-2.0
// Part of a modified version of simless. Apache License 2.0, see LICENSE and NOTICE.

// Sets the system font as an iPhone does: letter spacing (kCTFontTargetEnvironmentAttribute 1), line height, and no
// font smoothing. The Mac's fonts (.SFNS) are recognized by their ascent and descent. SIMLESS_IOS_FONTS=0 turns it off.
#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>
#include <math.h>
#include <stdlib.h>

typedef const struct __CTFontDescriptor *CTFontDescriptorRef;
typedef const struct __CTFont *CTFontRef;
typedef const struct __CTRun *CTRunRef;
typedef const struct __CTLine *CTLineRef;
extern const CFStringRef kCTFontTargetEnvironmentAttribute;
extern CTFontDescriptorRef CTFontDescriptorCreateCopyWithAttributes(CTFontDescriptorRef, CFDictionaryRef);
extern CFTypeRef CTFontDescriptorCopyAttribute(CTFontDescriptorRef, CFStringRef);
extern bool CTFontDescriptorIsSystemUIFont(CTFontDescriptorRef);
extern CTFontDescriptorRef CTFontDescriptorCreateForUIType(uint32_t type, CGFloat size, CFStringRef language);
extern CTFontRef CTFontCreateUIFontForLanguage(uint32_t type, CGFloat size, CFStringRef language);
extern CTFontRef CTFontCreateWithFontDescriptor(CTFontDescriptorRef, CGFloat size, const CGAffineTransform *);
extern CTFontRef CTFontCreateWithFontDescriptorAndOptions(CTFontDescriptorRef, CGFloat size, const CGAffineTransform *, CFOptionFlags);
extern CGFloat CTFontGetSize(CTFontRef);
extern CGFloat CTFontGetAscent(CTFontRef);
extern CGFloat CTFontGetDescent(CTFontRef);
extern CGFloat CTFontGetLeading(CTFontRef);
extern CFArrayRef CTLineGetGlyphRuns(CTLineRef);
extern CFDictionaryRef CTRunGetAttributes(CTRunRef);
extern double CTRunGetTypographicBounds(CTRunRef, CFRange, CGFloat *, CGFloat *, CGFloat *);
extern double CTLineGetTypographicBounds(CTLineRef, CGFloat *, CGFloat *, CGFloat *);

static const CGFloat macAscent = 0.966797, macDescent = 0.210938, iosAscent = 0.952148, iosDescent = 0.241211;

static bool on(void) {
    static int state = -1;
    if (state < 0) { const char *v = getenv("SIMLESS_IOS_FONTS"); state = !(v && v[0] == '0'); }
    return state;
}

// MARK: Letter spacing

/// The descriptor with the iPhone's environment, retained, when it is a system font's with another.
static CTFontDescriptorRef iphone(CTFontDescriptorRef d) {
    if (!d || !on() || !CTFontDescriptorIsSystemUIFont(d)) return NULL;
    CFTypeRef now = CTFontDescriptorCopyAttribute(d, kCTFontTargetEnvironmentAttribute);
    int value = -1;
    if (now) {
        if (CFGetTypeID(now) == CFNumberGetTypeID()) CFNumberGetValue(now, kCFNumberIntType, &value);
        CFRelease(now);
    }
    if (value == 1) return NULL;
    int one = 1;
    CFNumberRef n = CFNumberCreate(NULL, kCFNumberIntType, &one);
    CFDictionaryRef a = CFDictionaryCreate(NULL, (const void **)&kCTFontTargetEnvironmentAttribute, (const void **)&n, 1,
                                           &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CTFontDescriptorRef out = CTFontDescriptorCreateCopyWithAttributes(d, a);
    CFRelease(a);
    CFRelease(n);
    return out;
}

static CTFontRef simless_font(CTFontDescriptorRef d, CGFloat size, const CGAffineTransform *m) {
    CTFontDescriptorRef ios = iphone(d);
    CTFontRef f = CTFontCreateWithFontDescriptor(ios ? ios : d, size, m);
    if (ios) CFRelease(ios);
    return f;
}

static CTFontRef simless_font_options(CTFontDescriptorRef d, CGFloat size, const CGAffineTransform *m, CFOptionFlags o) {
    CTFontDescriptorRef ios = iphone(d);
    CTFontRef f = CTFontCreateWithFontDescriptorAndOptions(ios ? ios : d, size, m, o);
    if (ios) CFRelease(ios);
    return f;
}

static CTFontDescriptorRef simless_ui_type(uint32_t type, CGFloat size, CFStringRef language) {
    CTFontDescriptorRef d = CTFontDescriptorCreateForUIType(type, size, language), ios = iphone(d);
    if (!ios) return d;
    CFRelease(d);
    return ios;
}

static CTFontRef simless_ui_font(uint32_t type, CGFloat size, CFStringRef language) {
    CTFontDescriptorRef d = on() ? CTFontDescriptorCreateForUIType(type, size, language) : NULL;
    if (!d) return CTFontCreateUIFontForLanguage(type, size, language);
    CTFontRef f = simless_font(d, size, NULL);
    CFRelease(d);
    return f;
}

// MARK: Line height

static bool isMacSystem(CGFloat ascent, CGFloat descent, CGFloat size) {
    return on() && size > 0 && fabs(ascent / size - macAscent) < 0.0002 && fabs(descent / size - macDescent) < 0.0002;
}

/// A font's metrics as on an iPhone. A text style's leading fills its line up to a fixed height, so it gives what the line gained.
static void metrics(CTFontRef f, CGFloat *ascent, CGFloat *descent, CGFloat *leading) {
    CGFloat a = CTFontGetAscent(f), d = CTFontGetDescent(f), l = CTFontGetLeading(f), size = CTFontGetSize(f);
    if (isMacSystem(a, d, size)) {
        CGFloat grown = (iosAscent + iosDescent - macAscent - macDescent) * size;
        a = iosAscent * size;
        d = iosDescent * size;
        if (l > 0) l = fmax(0, l - grown);
    }
    if (ascent) *ascent = a;
    if (descent) *descent = d;
    if (leading) *leading = l;
}

static CGFloat simless_ascent(CTFontRef f) { CGFloat v = 0; if (f) metrics(f, &v, NULL, NULL); return v; }
static CGFloat simless_descent(CTFontRef f) { CGFloat v = 0; if (f) metrics(f, NULL, &v, NULL); return v; }
static CGFloat simless_leading(CTFontRef f) { CGFloat v = 0; if (f) metrics(f, NULL, NULL, &v); return v; }

static CTFontRef runFont(CTRunRef r) {
    CFDictionaryRef a = CTRunGetAttributes(r);
    return a ? CFDictionaryGetValue(a, CFSTR("NSFont")) : NULL;
}

static double simless_run_bounds(CTRunRef r, CFRange range, CGFloat *ascent, CGFloat *descent, CGFloat *leading) {
    CGFloat a = 0, d = 0, l = 0;
    double w = CTRunGetTypographicBounds(r, range, &a, &d, &l);
    CTFontRef f = r ? runFont(r) : NULL;
    // Only where the run's bounds are its font's: a run delegate (an attachment) has its own.
    if (f && fabs(CTFontGetAscent(f) - a) < 0.01 && fabs(CTFontGetDescent(f) - d) < 0.01) metrics(f, &a, &d, &l);
    if (ascent) *ascent = a;
    if (descent) *descent = d;
    if (leading) *leading = l;
    return w;
}

static double simless_line_bounds(CTLineRef line, CGFloat *ascent, CGFloat *descent, CGFloat *leading) {
    double w = CTLineGetTypographicBounds(line, ascent, descent, leading);
    if (!line || !on() || (!ascent && !descent && !leading)) return w;
    CFArrayRef runs = CTLineGetGlyphRuns(line);
    CFIndex n = runs ? CFArrayGetCount(runs) : 0;
    if (n == 0) return w;
    CGFloat a = 0, d = 0, l = 0;
    for (CFIndex i = 0; i < n; i++) {
        CGFloat ra = 0, rd = 0, rl = 0;
        simless_run_bounds((CTRunRef)CFArrayGetValueAtIndex(runs, i), CFRangeMake(0, 0), &ra, &rd, &rl);
        a = fmax(a, ra); d = fmax(d, rd); l = fmax(l, rl);
    }
    if (ascent) *ascent = a;
    if (descent) *descent = d;
    if (leading) *leading = l;
    return w;
}

// MARK: Weight

static bool isSmoothing(CFStringRef key) { return key && on() && CFStringCompare(key, CFSTR("AppleFontSmoothing"), 0) == kCFCompareEqualTo; }

static CFIndex simless_pref_integer(CFStringRef key, CFStringRef app, Boolean *exists) {
    if (!isSmoothing(key)) return CFPreferencesGetAppIntegerValue(key, app, exists);
    if (exists) *exists = true;
    return 0;
}

static CFPropertyListRef simless_pref_value(CFStringRef key, CFStringRef app) {
    if (!isSmoothing(key)) return CFPreferencesCopyAppValue(key, app);
    int zero = 0;
    return CFNumberCreate(NULL, kCFNumberIntType, &zero);
}

typedef struct { const void *replacement; const void *replacee; } simless_interpose_t;
__attribute__((used)) static const simless_interpose_t simless_font_interposers[] __attribute__((section("__DATA,__interpose"))) = {
    { (const void *)simless_font, (const void *)CTFontCreateWithFontDescriptor },
    { (const void *)simless_font_options, (const void *)CTFontCreateWithFontDescriptorAndOptions },
    { (const void *)simless_ui_type, (const void *)CTFontDescriptorCreateForUIType },
    { (const void *)simless_ui_font, (const void *)CTFontCreateUIFontForLanguage },
    { (const void *)simless_ascent, (const void *)CTFontGetAscent },
    { (const void *)simless_descent, (const void *)CTFontGetDescent },
    { (const void *)simless_leading, (const void *)CTFontGetLeading },
    { (const void *)simless_run_bounds, (const void *)CTRunGetTypographicBounds },
    { (const void *)simless_line_bounds, (const void *)CTLineGetTypographicBounds },
    { (const void *)simless_pref_integer, (const void *)CFPreferencesGetAppIntegerValue },
    { (const void *)simless_pref_value, (const void *)CFPreferencesCopyAppValue },
};
