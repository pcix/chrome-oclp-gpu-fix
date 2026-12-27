// gpu_launcher — stands in for a Chromium GPU-hosting helper (e.g. "Google Chrome
// Helper (Aperitif)", "Brave Browser Helper (GPU)", "<App> Helper" in Electron).
//
// Sets DYLD_INSERT_LIBRARIES to the shim that sits next to this executable,
// then execv()s the original helper with the same argv. execv keeps the PID,
// so the browser's mach rendezvous with the child is unaffected.
//
// Where the original helper lives:
//   - Chrome/Brave: "<name>.real" next to this launcher.
//   - Electron apps: "../Resources/<name>", i.e. under its original file name.
//     Electron derives the paths of the other helpers from the executable's
//     name, so a renamed ".real" helper makes it abort ("Unable to find helper app").
// If the shim is missing, the original helper is exec'd untouched.

#include <libgen.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define SHIM_NAME "liblegacymetalshim.dylib"
#define REAL_SUFFIX ".real"

int main(int argc, char *argv[]) {
  char self[PATH_MAX], resolved[PATH_MAX];
  uint32_t size = sizeof(self);
  if (_NSGetExecutablePath(self, &size) != 0 || !realpath(self, resolved)) return 127;

  char dir[PATH_MAX], base[PATH_MAX];
  if (!dirname_r(resolved, dir) || !basename_r(resolved, base)) return 127;

  char real[PATH_MAX];
  if (snprintf(real, sizeof real, "%s%s", resolved, REAL_SUFFIX) >= (int)sizeof real) return 127;
  if (access(real, X_OK) != 0 &&
      snprintf(real, sizeof real, "%s/../Resources/%s", dir, base) >= (int)sizeof real) {
    return 127;
  }

  // Yandex also uses the same helper for non-GPU services. Leave their
  // environment untouched and avoid loading the Metal shim into them.
  int is_gpu = 0;
  for (int i = 1; i < argc; ++i) {
    if (strcmp(argv[i], "--type=gpu-process") == 0) {
      is_gpu = 1;
      break;
    }
  }

  char shim[PATH_MAX];
  if (is_gpu && snprintf(shim, sizeof shim, "%s/%s", dir, SHIM_NAME) < (int)sizeof shim &&
      access(shim, R_OK) == 0) {
    setenv("DYLD_INSERT_LIBRARIES", shim, 1);
  }

  execv(real, argv);
  perror("legacy-metal gpu_launcher: execv");
  return 127;
}
