#include "LessonQuiet.h"

#ifdef __APPLE__
#include <sandbox.h>

int lesson_shut_network(void) {
    char * why = 0;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    // Deprecated in favour of the App Sandbox, which a helper that reads the
    // person's own files beside an app outside the sandbox cannot enter. The
    // call still works, and the test in smoke-installed-artifact.sh says so on
    // every release.
    int shut = sandbox_init(kSBXProfileNoNetwork, SANDBOX_NAMED, &why);
    if (why) sandbox_free_error(why);
#pragma clang diagnostic pop
    return shut;
}
#else
// The tests on Linux read public recordings and have no network to shut.
int lesson_shut_network(void) { return 0; }
#endif
