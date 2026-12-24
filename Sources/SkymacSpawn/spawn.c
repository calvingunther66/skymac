#include "SkymacSpawn.h"

#include <dlfcn.h>
#include <errno.h>
#include <signal.h>
#include <spawn.h>
#include <unistd.h>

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
