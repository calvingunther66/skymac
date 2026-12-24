#include <sys/types.h>

/// Starts a program in its own process group, without this app's permissions: macOS then
/// treats it as its own app and not as a part of skymac. Returns 0 or an errno. Fails if
/// the permissions cannot be taken away.
int skymac_spawn(const char *path, char *const argv[], char *const envp[], const char *directory,
                 int input, int output, int error, pid_t *pid);
