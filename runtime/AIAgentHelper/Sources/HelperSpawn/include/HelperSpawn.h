#ifndef HELPER_SPAWN_H
#define HELPER_SPAWN_H

#include <sys/types.h>

/// Starts `path` as `uid`/`gid` with exactly `groups`, in `cwd`, in a new process group, with
/// stdin/stdout/stderr from the three descriptors and every other descriptor below `max_fd`
/// closed. The child only makes async-signal-safe calls between fork and exec, and refuses to
/// run if it could still become root. Returns the pid, or -errno (the exec's own error when
/// the program couldn't start).
pid_t aiagent_spawn_as(uid_t uid, gid_t gid, const gid_t *groups, int ngroups, const char *cwd,
                       const char *path, char *const argv[], char *const envp[],
                       int in_fd, int out_fd, int err_fd, int max_fd);

#endif
