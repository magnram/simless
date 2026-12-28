// SPDX-License-Identifier: Apache-2.0
// Part of a modified version of simless. Apache License 2.0, see LICENSE and NOTICE.

// Fork: whether this process is in the sandbox of its own slot. "Is sandboxed" isn't enough: any sandbox
// would do. sandbox_check takes variable arguments, so the call is made from C.
#include <stdint.h>
#include <unistd.h>

extern int sandbox_check(pid_t pid, const char *operation, int type, ...);
extern const int SANDBOX_CHECK_NO_REPORT;
enum { SIMLESS_FILTER_GLOBAL_NAME = 2 };

/// 1 when the kernel denies this process the service `marker` and not `control`, two names that nothing has.
/// A sandbox that isn't simless's denies neither, or both.
int simless_sandbox_has_marker(const char *marker, const char *control) {
    int type = SIMLESS_FILTER_GLOBAL_NAME | SANDBOX_CHECK_NO_REPORT;
    return sandbox_check(getpid(), "mach-lookup", type, marker) == 1 && sandbox_check(getpid(), "mach-lookup", type, control) == 0;
}
