#include "TestHome.h"

#include <limits.h>
#include <mach/mach.h>
#include <pwd.h>
#include <servers/bootstrap.h>
#include <stdio.h>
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
