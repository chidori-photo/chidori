#include "TestHome.h"

#include <limits.h>
#include <mach/mach.h>
#include <pwd.h>
#include <servers/bootstrap.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

bool realLibraryIsWritable(void) {
    struct passwd *user = getpwuid(getuid());
    char library[PATH_MAX];
    // Without a known home, nothing shows that it is safe.
    if (user == NULL || user->pw_dir == NULL) return true;
    if (snprintf(library, sizeof library, "%s/Library", user->pw_dir) >= (int)sizeof library) return true;
    return access(library, W_OK) == 0;
}

bool preferencesServiceIsReachable(void) {
    mach_port_t port = MACH_PORT_NULL;
    if (bootstrap_look_up(bootstrap_port, "com.apple.cfprefsd.agent", &port) != KERN_SUCCESS) return false;
    mach_port_deallocate(mach_task_self(), port);
    return true;
}

bool volumesAreReadable(void) {
    return access("/Volumes", R_OK) == 0;
}

/// Runs when macOS loads the test bundle, before any test, and ends the process
/// if the tests could reach the real home or the NAS. A failing test would be too late: the
/// others run beside it.
__attribute__((constructor)) static void stopUnlessProtected(void) {
    if (getenv("CFFIXED_USER_HOME") != NULL && !preferencesServiceIsReachable() && !realLibraryIsWritable()
        && !volumesAreReadable()) return;
    fputs("error: These tests could reach your real home folder or the disks in /Volumes, so none of them ran. "
          "Use `just test`, not `swift test`.\n", stderr);
    _exit(1);
}
