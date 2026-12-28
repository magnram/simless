// SPDX-License-Identifier: Apache-2.0
// Part of a modified version of simless. Apache License 2.0, see LICENSE and NOTICE.

// The clock of a film (`simless film`, Runtime/Film.swift). SwiftUI and UIKit
// ask CACurrentMediaTime how far an animation has come. While a film is taken
// they get a time that stands still until the film moves it on, so a picture
// may take as long as it needs and the next one is still 1/60 s later.
//
// Work the app puts off (`asyncAfter`, `Task.sleep`, which both end in
// dispatch_after) waits for the same clock, or a second animation that starts
// 300 ms after the first would start in the middle of it.
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <mach/mach_time.h>
#include <os/lock.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <Block.h>

extern double CACurrentMediaTime(void);

static _Atomic double held;   // 0: the real clock

static double simless_media_time(void) {
    double t = atomic_load_explicit(&held, memory_order_relaxed);
    return t > 0 ? t : CACurrentMediaTime();
}

typedef struct simless_later {
    double due;
    dispatch_queue_t queue;
    dispatch_block_t block;
    int own;   // the app's, not UIKit's or SwiftUI's
    struct simless_later *next;
} simless_later_t;

static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
static simless_later_t *later;   // by due time, equal ones in the order they came

// Seconds from now to a dispatch time: the two top bits say which clock it counts.
static double simless_seconds_until(dispatch_time_t when) {
    static mach_timebase_info_data_t base;
    if (base.denom == 0) mach_timebase_info(&base);
    if ((int64_t)when >= 0) return ((double)when - (double)mach_absolute_time()) * base.numer / base.denom / 1e9;
    if (when & (1ull << 62)) return (double)(-(int64_t)when) / 1e9 - (double)clock_gettime_nsec_np(CLOCK_REALTIME) / 1e9;
    return ((double)(when & ~(1ull << 63)) - (double)mach_continuous_time()) * base.numer / base.denom / 1e9;
}

// Only what belongs to the app's own pace waits for the film: its code, SwiftUI, UIKit and Swift's `Task.sleep`.
// macOS's own services talk to other processes, whose time goes on.
static int simless_paced(const void *caller, int *own) {
    *own = 1;
    Dl_info d;
    if (!dladdr(caller, &d) || !d.dli_fname) return 1;
    if (strncmp(d.dli_fname, "/System/", 8) != 0 && strncmp(d.dli_fname, "/usr/lib/", 9) != 0) return 1;
    const char *name = strrchr(d.dli_fname, '/') + 1;
    static const char *paced[] = { "SwiftUI", "SwiftUICore", "UIKitCore", "UIKit", "Foundation", "libswiftDispatch.dylib", "libswift_Concurrency.dylib", "Combine" };
    for (size_t i = 0; i < sizeof paced / sizeof *paced; i++) {
        if (strcmp(name, paced[i]) == 0) { *own = i >= 4; return 1; }
    }
    return 0;
}

static int simless_hold_back(dispatch_time_t when, dispatch_queue_t queue, dispatch_block_t block, const void *caller) {
    int own;
    if (atomic_load(&held) <= 0 || !simless_paced(caller, &own)) return 0;
    if (when == DISPATCH_TIME_NOW || when == DISPATCH_TIME_FOREVER) return 0;
    os_unfair_lock_lock(&lock);
    double now = atomic_load(&held);
    if (now <= 0) { os_unfair_lock_unlock(&lock); return 0; }
    double wait = simless_seconds_until(when);
    simless_later_t *l = calloc(1, sizeof *l);
    l->due = now + (wait > 0 ? wait : 0);
    l->own = own;
    l->queue = queue;
    dispatch_retain(queue);
    l->block = Block_copy(block);
    simless_later_t **at = &later;
    while (*at && (*at)->due <= l->due) at = &(*at)->next;
    l->next = *at;
    *at = l;
    os_unfair_lock_unlock(&lock);
    return 1;
}

static void simless_dispatch_after(dispatch_time_t when, dispatch_queue_t queue, dispatch_block_t block) {
    if (!simless_hold_back(when, queue, block, __builtin_return_address(0))) dispatch_after(when, queue, block);
}

static void simless_dispatch_after_f(dispatch_time_t when, dispatch_queue_t queue, void *context, dispatch_function_t work) {
    if (!simless_hold_back(when, queue, ^{ work(context); }, __builtin_return_address(0))) dispatch_after_f(when, queue, context, work);
}

// Moves the clock to `t`, or lets the real one go on with 0, and starts the work that is due.
void simless_clock_set(double t) {
    os_unfair_lock_lock(&lock);
    double from = t > 0 ? t : atomic_load(&held);
    atomic_store(&held, t);
    simless_later_t *due = later, **at = &later;
    while (*at && (t <= 0 || (*at)->due <= t + 1e-6)) at = &(*at)->next;
    // `at` is the link to the first one that still waits: the list is cut there.
    if (at == &later) due = NULL;
    simless_later_t *rest = *at;
    *at = NULL;
    later = rest;
    os_unfair_lock_unlock(&lock);
    while (due) {
        simless_later_t *l = due;
        due = l->next;
        // What isn't due yet when the film ends waits out the rest by the real clock.
        if (l->due > from + 1e-6) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((l->due - from) * 1e9)), l->queue, l->block);
        else dispatch_async(l->queue, l->block);
        Block_release(l->block);
        dispatch_release(l->queue);
        free(l);
    }
}

double simless_clock_real(void) { return CACurrentMediaTime(); }
// Seconds until the next thing the app itself put off, or -1. UIKit and SwiftUI also set timers that change nothing on the screen.
double simless_clock_next(void) {
    os_unfair_lock_lock(&lock);
    double next = -1;
    for (simless_later_t *l = later; l && next < 0; l = l->next) if (l->own) next = l->due > atomic_load(&held) ? l->due - atomic_load(&held) : 0;
    os_unfair_lock_unlock(&lock);
    return next;
}

// The film's time, or 0; from any thread.
double simless_clock_held(void) { return atomic_load_explicit(&held, memory_order_relaxed); }

typedef struct { const void *replacement; const void *replacee; } simless_interpose_t;
__attribute__((used)) static const simless_interpose_t simless_clock_interposers[] __attribute__((section("__DATA,__interpose"))) = {
    { (const void *)simless_media_time, (const void *)CACurrentMediaTime },
    { (const void *)simless_dispatch_after, (const void *)dispatch_after },
    { (const void *)simless_dispatch_after_f, (const void *)dispatch_after_f },
};
