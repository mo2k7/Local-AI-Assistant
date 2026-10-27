#include "HelperSpawn.h"

#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <sys/wait.h>
#include <unistd.h>

static void report(int fd, int code) {
    int value = code;
    while (write(fd, &value, sizeof value) < 0 && errno == EINTR) {}
    _exit(126);
}

pid_t aiagent_spawn_as(uid_t uid, gid_t gid, const gid_t *groups, int ngroups, const char *cwd,
                       const char *path, char *const argv[], char *const envp[],
                       int in_fd, int out_fd, int err_fd, int max_fd) {
    if (uid == 0) return -EPERM;  // this path is only for dropping to the owner
    int status_pipe[2];
    if (pipe(status_pipe) != 0) return -errno;
    if (fcntl(status_pipe[0], F_SETFD, FD_CLOEXEC) != 0 || fcntl(status_pipe[1], F_SETFD, FD_CLOEXEC) != 0) {
        int saved = errno;
        close(status_pipe[0]);
        close(status_pipe[1]);
        return -saved;
    }
    pid_t pid = fork();
    if (pid < 0) {
        int saved = errno;
        close(status_pipe[0]);
        close(status_pipe[1]);
        return -saved;
    }
    if (pid == 0) {
        // Child: async-signal-safe calls only.
        int status_fd = status_pipe[1];
        sigset_t none;
        sigemptyset(&none);
        sigprocmask(SIG_SETMASK, &none, NULL);
        struct sigaction dfl;
        dfl.sa_handler = SIG_DFL;
        dfl.sa_flags = 0;
        sigemptyset(&dfl.sa_mask);
        for (int sig = 1; sig < NSIG; sig++) sigaction(sig, &dfl, NULL);
        if (setpgid(0, 0) != 0) report(status_fd, errno);
        if (dup2(in_fd, 0) < 0 || dup2(out_fd, 1) < 0 || dup2(err_fd, 2) < 0) report(status_fd, errno);
        for (int fd = 3; fd < max_fd; fd++) {
            if (fd != status_fd) close(fd);
        }
        if (setgroups(ngroups, groups) != 0) report(status_fd, errno);
        if (setgid(gid) != 0) report(status_fd, errno);
        if (setuid(uid) != 0) report(status_fd, errno);
        if (setuid(0) == 0 || getuid() != uid || geteuid() != uid || getegid() != gid) report(status_fd, EPERM);
        if (chdir(cwd) != 0) report(status_fd, errno);
        execve(path, argv, envp);
        report(status_fd, errno);
    }
    close(status_pipe[1]);
    int code = 0;
    ssize_t n;
    while ((n = read(status_pipe[0], &code, sizeof code)) < 0 && errno == EINTR) {}
    close(status_pipe[0]);
    if (n == (ssize_t)sizeof code) {  // the child reported why it couldn't start, then exited
        int ignored;
        while (waitpid(pid, &ignored, 0) < 0 && errno == EINTR) {}
        return -(code ? code : EPERM);
    }
    return pid;  // exec succeeded: the close-on-exec pipe closed with nothing written
}
