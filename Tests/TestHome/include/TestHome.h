#ifndef TEST_HOME_H
#define TEST_HOME_H

#include <stdbool.h>

/// Whether this process may change the Library folder of the real home, the one
/// in the user database. It only asks for the permission and opens nothing.
bool realLibraryIsWritable(void);

/// Whether this process can reach cfprefsd, the service that stores the settings
/// of `UserDefaults`. It uses the real home, whatever `CFFIXED_USER_HOME` says.
bool preferencesServiceIsReachable(void);

/// Whether this process may read `/Volumes`, where the NAS and all other disks are.
/// It only asks for the permission and opens nothing.
bool volumesAreReadable(void);

#endif
