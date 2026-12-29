#include "SkymacSpawn.h"

#include <dlfcn.h>
#include <errno.h>
#include <signal.h>
#include <spawn.h>
#include <unistd.h>

// Not in the public headers either.
typedef int (*sandbox_check_fn)(pid_t, const char *, int, ...);

int skymac_is_fenced(pid_t pid) {
    sandbox_check_fn check = (sandbox_check_fn)dlsym(RTLD_DEFAULT, "sandbox_check");
    // An app in a sandbox of its own can still ask for its preferences, and a command in skymac's fence cannot.
    return check && check(pid, NULL, 0) == 1 && check(pid, "mach-lookup", 2 | 0x40000000, "com.apple.cfprefsd.agent") == 1;
}

int skymac_is_fenced_in(pid_t pid, const char *inside, const char *outside) {
    sandbox_check_fn check = (sandbox_check_fn)dlsym(RTLD_DEFAULT, "sandbox_check");
    // A path, and no line in the system log for a no.
    const int path = 1 | 0x40000000;
    // An app in a sandbox of its own may have been given a folder to read.
    if (!check || !skymac_is_fenced(pid)) return 0;
    // Both paths have to be there: of one that is not, the answer is always no.
    return check(pid, "file-read-data", path, inside) == 0 && check(pid, "file-read-data", path, outside) == 1;
}

int skymac_spawn(const char *path, char *const argv[], char *const envp[], const char *directory,
                 int input, int output, int error, pid_t *pid) {
    // Not in the public headers. Terminals and browsers use it for the same purpose.
    int (*disclaim)(posix_spawnattr_t *, int) = dlsym(RTLD_DEFAULT, "responsibility_spawnattrs_setdisclaim");
    if (!disclaim) return ENOTSUP;

    posix_spawnattr_t attributes;
    posix_spawn_file_actions_t files;
    int result = posix_spawnattr_init(&attributes);
    if (result) return result;
    if ((result = posix_spawn_file_actions_init(&files))) {
        posix_spawnattr_destroy(&attributes);
        return result;
    }
    sigset_t none;
    sigemptyset(&none);
    if (!result) result = disclaim(&attributes, 1);
    if (!result) result = posix_spawnattr_setsigmask(&attributes, &none);
    if (!result) result = posix_spawnattr_setpgroup(&attributes, 0);
    if (!result) result = posix_spawnattr_setflags(&attributes, POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_CLOEXEC_DEFAULT);
    if (!result) result = posix_spawn_file_actions_adddup2(&files, input, STDIN_FILENO);
    if (!result) result = posix_spawn_file_actions_adddup2(&files, output, STDOUT_FILENO);
    if (!result) result = posix_spawn_file_actions_adddup2(&files, error, STDERR_FILENO);
    if (!result) result = posix_spawn_file_actions_addchdir(&files, directory);
    if (!result) result = posix_spawn(pid, path, &files, &attributes, argv, envp);
    posix_spawn_file_actions_destroy(&files);
    posix_spawnattr_destroy(&attributes);
    return result;
}
