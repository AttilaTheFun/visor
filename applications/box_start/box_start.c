// box-start: makes a box in a container (docs/containers.md, "Boxes"): a set of processes with a file tree, process
// numbers, users, network and host name of their own, in which a program that wants to be a whole system can run.
//
//   box-start <container> <group> <boxes> <name> <shown folder>...
//
// A + before a shown folder: with the box's owners, root's files being the box's root's in it.
//
// Run by Visor's engine in the container's VM, outside every container, with the rights the container's agents don't
// have; it ends once the box stands. An agent chooses the name alone. The rest is the engine's: the container's name, the
// control group the box counts in ("-": the container's own), the folder of the boxes, and what a box sees read-only.
// Nothing that an agent can change is run or trusted here: no program of the container is started, no link is followed,
// and each of the container's folders is opened once and used through that descriptor.
//
// The box's tree is built where the container can't reach it. An agent is the container's root: it can rename or replace
// any folder of the container at any moment, and stop and continue the processes made here that are among its own (a
// signal needs no more than the same user). So the tree is a file system with no name in the container: made by itself,
// put over this process's own view of the root, and from then on named only by what is relative to it, which starts in it
// and never at "/". No process of the container can look into one of these, or follow it to its files, until the box is
// whole (they aren't "dumpable"). One that is stopped only takes longer, and where one is ended no box is made.
//
// It says "box <its first process, as the container
// numbers it>" and ends with 0; 3 if the folder has a box already; 2 for a wrong call; else 1, saying why.
//
// Why it is needed: a program may make a /proc of its own only where it sees a whole one, and a container's isn't. A
// whole one in the box would let its programs set the kernel's settings, as an ordinary user of the box is the
// container's root outside. So both of a box's are made here, covered, and locked, before anything in it can look.
//
// A box: its root is an ordinary user outside (501) and its user 501 the container's root, so what that user makes in
// shared folders is the container's. Its folder holds its own /tmp, /var/tmp, /var/lib and /work. Its first process
// only reaps; a second, the first of a process namespace inside the box's, waits for a program's path and arguments,
// each ended by a zero byte, in /run/box/start, and becomes that program, with the box's rights.
#define _GNU_SOURCE
#include <arpa/inet.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <grp.h>
#include <net/if.h>
#include <sched.h>
#include <signal.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/ioctl.h>
#include <sys/mount.h>
#include <sys/prctl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/sysmacros.h>
#include <sys/wait.h>
#include <unistd.h>

// Linux's own headers (linux/mount.h, linux/openat2.h) aren't in the static SDK this is built with: what is used of them.
struct open_rule { unsigned long long flags, mode, resolve; };
#define RESOLVE_NO_XDEV 0x01
#define RESOLVE_NO_MAGICLINKS 0x02
#define RESOLVE_NO_SYMLINKS 0x04
#define RESOLVE_BENEATH 0x08
#define RESOLVE_IN_ROOT 0x10
struct mount_rule { unsigned long long set, clear, propagation, users; };
enum { FS_SET_STRING_ = 1, FS_CREATE_ = 6, FS_CLOEXEC = 1, F_EMPTY = 0x04, T_EMPTY = 0x40 };
#undef MOUNT_ATTR_RDONLY
#undef MOUNT_ATTR_NOSUID
#undef MOUNT_ATTR_NODEV
#undef OPEN_TREE_CLONE
#undef OPEN_TREE_CLOEXEC
#define MOUNT_ATTR_RDONLY 0x1
#define MOUNT_ATTR_NOSUID 0x2
#define MOUNT_ATTR_NODEV 0x4
#define OPEN_TREE_CLONE 1
#define OPEN_TREE_CLOEXEC O_CLOEXEC
#undef MOUNT_ATTR_IDMAP
#define MOUNT_ATTR_IDMAP 0x00100000
#ifndef AT_RECURSIVE
#define AT_RECURSIVE 0x8000
#endif

// A box's users and groups, as the container has them: its root is 501 (20) there, its 501 (20) the container's root.
#define USERS "0 501 1\n1 1 500\n501 0 1\n502 502 4294966793\n"
#define GROUPS "0 20 1\n1 1 19\n20 0 1\n21 21 4294967274\n"

static int procfd = -1;   // this VM's own /proc
static int rootfd = -1;   // the container's root folder
static int treefd = -1;   // the box's tree, which is this process's working folder too, while it's built
static int lockfd = -1;   // the box's lock, which its first process keeps

static void die(const char *what, ...) {
    int number = errno;
    va_list arguments;
    va_start(arguments, what);
    fprintf(stderr, "box-start: ");
    vfprintf(stderr, what, arguments);
    fprintf(stderr, ": %s\n", strerror(number));
    exit(1);
}

#define must(value, ...) ({ __typeof__(value) result_ = (value); if ((long)result_ < 0) die(__VA_ARGS__); result_; })

static void join(char *out, size_t size, const char *format, ...) {
    va_list arguments;
    va_start(arguments, format);
    int length = vsnprintf(out, size, format, arguments);
    va_end(arguments);
    if (length < 0 || (size_t)length >= size) { errno = ENAMETOOLONG; die("a path"); }
}

// MARK: Files and mounts

static int beneath(int folder, const char *path, int flags) {
    struct open_rule how = { .flags = (unsigned long long)flags | O_CLOEXEC, .resolve = RESOLVE_BENEATH | RESOLVE_NO_SYMLINKS | RESOLVE_NO_MAGICLINKS };
    return (int)syscall(SYS_openat2, folder, path, &how, sizeof how);
}

// A folder of the container's, opened once: no link followed anywhere on its path.
static int inside(const char *path) {
    struct open_rule how = { .flags = O_PATH | O_DIRECTORY | O_CLOEXEC, .resolve = RESOLVE_IN_ROOT | RESOLVE_NO_SYMLINKS | RESOLVE_NO_MAGICLINKS };
    return must((int)syscall(SYS_openat2, rootfd, path, &how, sizeof how), "%s (a link, or not there)", path);
}

// A folder of the tree, made with those on the way to it where they aren't there, one step at a time by descriptor: part
// of the way may be a folder of the container's that is in the tree already, so no link is followed here either.
static int place(const char *path) {
    int at = must(fcntl(treefd, F_DUPFD_CLOEXEC, 3), "the tree");
    char part[256];
    while (*path) {
        size_t length = strcspn(path, "/");
        join(part, sizeof part, "%.*s", (int)length, path);
        if (mkdirat(at, part, 0755) && errno != EEXIST && errno != EROFS) die("making %s", part);
        int next = must(beneath(at, part, O_PATH | O_DIRECTORY), "%s in the box", part);
        close(at);
        at = next;
        path += length;
        while (*path == '/') path++;
    }
    return at;
}

static void write_text(int folder, const char *path, const char *text);

// A user namespace with the box's users, for folders shown with the box's owners. Not the box's own, which isn't made yet.
static int owners(void) {
    int ready[2], done[2];
    must(pipe2(ready, O_CLOEXEC), "a pipe");
    must(pipe2(done, O_CLOEXEC), "a pipe");
    pid_t keeper = must(fork(), "fork");
    char byte, path[64];
    if (!keeper) {
        close(ready[0]);
        close(done[1]);
        must(unshare(CLONE_NEWUSER), "the owners");
        must(write(ready[1], "", 1), "ready");
        if (read(done[0], &byte, 1) < 0) _exit(1);
        _exit(0);
    }
    close(ready[1]);
    close(done[0]);
    if (read(ready[0], &byte, 1) != 1) { errno = ECHILD; die("the owners"); }
    join(path, sizeof path, "%d/uid_map", keeper);
    write_text(procfd, path, USERS);
    join(path, sizeof path, "%d/gid_map", keeper);
    write_text(procfd, path, GROUPS);
    join(path, sizeof path, "%d/ns/user", keeper);
    int users = must(openat(procfd, path, O_RDONLY | O_CLOEXEC), "the owners");
    close(done[1]);
    close(ready[0]);
    waitpid(keeper, NULL, 0);
    return users;
}

// A folder of the container's, open as `folder`, at `to` in the tree, with what is mounted under it; or, where `users` are
// given, without that, and with its files' owners as those have them: what is root's in the container is the box's root's.
static void graft(int folder, const char *to, int readonly, int users) {
    int tree = must((int)syscall(SYS_open_tree, folder, "", AT_EMPTY_PATH | OPEN_TREE_CLONE | OPEN_TREE_CLOEXEC | (users < 0 ? AT_RECURSIVE : 0)), "a copy of /%s", to);
    struct mount_rule attributes = { .set = (readonly ? MOUNT_ATTR_RDONLY : 0) | MOUNT_ATTR_NOSUID | MOUNT_ATTR_NODEV, .propagation = MS_PRIVATE };
    if (users >= 0) {
        attributes.set |= MOUNT_ATTR_IDMAP;
        attributes.users = (unsigned long long)users;
    }
    must(syscall(SYS_mount_setattr, tree, "", AT_EMPTY_PATH | AT_RECURSIVE, &attributes, sizeof attributes), "/%s's settings", to);
    int at = place(to);
    must(syscall(SYS_move_mount, tree, "", at, "", F_EMPTY | T_EMPTY), "/%s in the box", to);
    close(at);
    close(tree);
}

static void graft_path(const char *path, int readonly, int users) {
    int folder = inside(path);
    graft(folder, path + 1, readonly, users);
    close(folder);
}

static void empty(const char *path, mode_t mode) { close(must(open(path, O_CREAT | O_EXCL | O_NOFOLLOW | O_WRONLY | O_CLOEXEC, mode), "making %s", path)); }

// The paths given to mount() are relative, and of the box's own file systems all the way.
static void fresh(const char *kind, const char *at, unsigned long flags, const char *options) {
    close(place(at));
    must(mount(kind, at, kind, flags, options), "a %s at %s", kind, at);
}

// The tree: a file system made by itself, then put over the root, which no one can rename, and this process's root too:
// the kernel lets none make users of its own whose root isn't the top one. The container's is reached by `rootfd` alone.
static void make_tree(void) {
    int kind = must((int)syscall(SYS_fsopen, "tmpfs", FS_CLOEXEC), "the box's tree");
    static const char *const settings[][2] = { { "source", "tree" }, { "mode", "755" }, { "size", "1m" } };
    for (size_t i = 0; i < sizeof settings / sizeof *settings; i++)
        must(syscall(SYS_fsconfig, kind, FS_SET_STRING_, settings[i][0], settings[i][1], 0), "the box's tree");
    must(syscall(SYS_fsconfig, kind, FS_CREATE_, NULL, NULL, 0), "the box's tree");
    treefd = must((int)syscall(SYS_fsmount, kind, FS_CLOEXEC, MOUNT_ATTR_NOSUID | MOUNT_ATTR_NODEV), "the box's tree");
    close(kind);
    must(syscall(SYS_move_mount, treefd, "", rootfd, "", F_EMPTY | T_EMPTY), "the box's tree over the root");
    must(fchdir(treefd), "the tree");
    must(chroot("."), "the tree as the root");
}

static void write_text(int folder, const char *path, const char *text) {
    int file = must(openat(folder, path, O_WRONLY | O_CLOEXEC), "%s", path);
    must(write(file, text, strlen(text)), "writing %s", path);
    close(file);
}

// MARK: The box's /proc

// Hidden: what only root may read or write, as the box's ordinary user is the container's root outside, and what
// a program could ask of the kernel through. One that a kernel doesn't have is passed over.
static const char *const hidden[] = { "acpi", "bus", "fs", "irq", "kcore", "keys", "kpagecgroup", "kpagecount", "kpageflags", "pagetypeinfo",
                                      "scsi", "slabinfo", "sysrq-trigger", "timer_list", "vmallocinfo", NULL };

static void covered_proc(const char *at) {
    must(mount("proc", at, "proc", MS_NOSUID | MS_NODEV | MS_NOEXEC, NULL), "a proc at %s", at);
    char path[600];
    join(path, sizeof path, "%s/sys/kernel/pid_max", at);   // this process namespace's own
    write_text(AT_FDCWD, path, "100000");
    for (int i = 0; hidden[i]; i++) {
        struct stat about;
        join(path, sizeof path, "%s/%s", at, hidden[i]);
        if (lstat(path, &about)) { if (errno == ENOENT) continue; die("%s", path); }
        // A link can't be covered, only what it leads to.
        if (S_ISLNK(about.st_mode)) { errno = ELOOP; die("%s", path); }
        must(mount(S_ISDIR(about.st_mode) ? "run/nothing/folder" : "run/nothing/file", path, NULL, MS_BIND, NULL), "covering %s", path);
    }
    join(path, sizeof path, "%s/sys", at);
    must(mount(path, path, NULL, MS_BIND | MS_REC, NULL), "%s", path);
    must(mount(NULL, path, NULL, MS_REMOUNT | MS_BIND | MS_RDONLY | MS_NOSUID | MS_NODEV | MS_NOEXEC, NULL), "%s read-only", path);
}

static void wait_for(pid_t child, const char *what) {
    int status = 0;
    while (waitpid(child, &status, 0) < 0) if (errno != EINTR) die("%s", what);
    if (status) exit(1);
}

// A /proc shows the process namespace of whoever mounts it: made by a process of `of`'s.
static void proc_of(pid_t of, const char *at) {
    pid_t helper = must(fork(), "fork");
    if (!helper) {
        int box = must((int)syscall(SYS_pidfd_open, of, 0), "the box's process");
        must(setns(box, CLONE_NEWPID), "the box's process numbers");
        pid_t maker = must(fork(), "fork");
        if (!maker) { covered_proc(at); _exit(0); }
        wait_for(maker, "the box's proc");
        _exit(0);
    }
    wait_for(helper, "the box's proc");
}

// MARK: Words between box-start and the box's processes

// A byte with, or without, a descriptor.
static int say(int socket, int descriptor) {
    char byte = 0;
    union { char bytes[CMSG_SPACE(sizeof(int))]; struct cmsghdr header; } control = { .bytes = { 0 } };
    struct iovec text = { &byte, 1 };
    struct msghdr message = { .msg_iov = &text, .msg_iovlen = 1 };
    if (descriptor >= 0) {
        message.msg_control = control.bytes;
        message.msg_controllen = sizeof control.bytes;
        struct cmsghdr *header = CMSG_FIRSTHDR(&message);
        header->cmsg_level = SOL_SOCKET;
        header->cmsg_type = SCM_RIGHTS;
        header->cmsg_len = CMSG_LEN(sizeof descriptor);
        memcpy(CMSG_DATA(header), &descriptor, sizeof descriptor);
    }
    return (int)sendmsg(socket, &message, MSG_NOSIGNAL);
}

// The next word's control part of `type`; whether there was one.
#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wsign-compare"   // in musl's CMSG_NXTHDR
static int hear(int socket, int type, void *out, size_t size) {
    char byte;
    union { char bytes[CMSG_SPACE(sizeof(struct ucred))]; struct cmsghdr header; } control;
    struct iovec text = { &byte, 1 };
    struct msghdr message = { .msg_iov = &text, .msg_iovlen = 1, .msg_control = control.bytes, .msg_controllen = sizeof control.bytes };
    if (recvmsg(socket, &message, MSG_CMSG_CLOEXEC) != 1) return 0;
    for (struct cmsghdr *header = CMSG_FIRSTHDR(&message); header; header = CMSG_NXTHDR(&message, header)) {
        if (header->cmsg_level != SOL_SOCKET || header->cmsg_type != type || header->cmsg_len != CMSG_LEN(size)) continue;
        memcpy(out, CMSG_DATA(header), size);
        return 1;
    }
    return 0;
}
#pragma GCC diagnostic pop

// Who spoke, by this process's own numbers.
static pid_t speaker(int socket) {
    struct ucred who;
    if (!hear(socket, SCM_CREDENTIALS, &who, sizeof who) || who.pid <= 0) { errno = ECONNRESET; die("the box's process ended"); }
    return who.pid;
}

// MARK: The box's processes

static void enter_mounts(int socket) {
    int mounts;
    if (!hear(socket, SCM_RIGHTS, &mounts, sizeof mounts)) _exit(1);
    must(setns(mounts, CLONE_NEWNS), "the box's files");
    must(chdir("/"), "the box's root");
    close(mounts);
}

// The first process of the inner process namespace: becomes the program named to it, once.
static void second(int socket) {
    close(lockfd);
    enter_mounts(socket);
    int nothing = must(open("/dev/null", O_RDONLY | O_CLOEXEC), "/dev/null");
    int log = must(open("/run/box/second/log", O_CREAT | O_WRONLY | O_CLOEXEC, 0600), "the log");
    must(say(socket, -1), "ready");
    close(socket);
    dup2(nothing, 0);
    dup2(log, 1);
    dup2(log, 2);
    setsid();
    char text[4096];
    size_t length = 0;
    ssize_t count;
    int from = must(open("/run/box/start", O_RDONLY | O_CLOEXEC), "/run/box/start");
    while (length < sizeof text && (count = read(from, text + length, sizeof text - length)) > 0) length += (size_t)count;
    if (!length || length == sizeof text || text[length - 1] || text[0] != '/') { fprintf(stderr, "no program\n"); _exit(1); }
    char *arguments[64];
    int number = 0;
    for (char *at = text; at < text + length; at += strlen(at) + 1) {
        if (number == 63) { fprintf(stderr, "more than 63 arguments\n"); _exit(1); }
        arguments[number++] = at;
    }
    arguments[number] = NULL;
    unlink("/run/box/start");
    execv(arguments[0], arguments);
    fprintf(stderr, "%s: %s\n", arguments[0], strerror(errno));
    _exit(127);
}

// The box's first process: stays to reap what the others leave, and ends the box when it ends.
static void first(int own, int inner, const char *name) {
    must(unshare(CLONE_NEWPID), "process numbers of its own");
    pid_t child = must(fork(), "fork");
    if (!child) { close(own); must(say(inner, -1), "the box's second process"); second(inner); }
    close(inner);
    must(say(own, -1), "the box's first process");
    enter_mounts(own);
    must(sethostname(name, strlen(name)), "its name");
    struct ifreq loopback = { .ifr_name = "lo", .ifr_flags = IFF_UP | IFF_RUNNING };
    int network = must(socket(AF_INET, SOCK_DGRAM | SOCK_CLOEXEC, 0), "its network");
    must(ioctl(network, SIOCSIFFLAGS, &loopback), "its loopback");
    close(network);
    int nothing = must(open("/dev/null", O_RDWR | O_CLOEXEC), "/dev/null");
    must(say(own, -1), "ready");
    // It lives on only if box-start has said its number, or no one would know of it.
    char byte;
    if (recv(own, &byte, 1, 0) != 1) _exit(1);
    for (int i = 0; i < 3; i++) dup2(nothing, i);
    setsid();
    prctl(PR_SET_NAME, "box");
    // Until here the kernel let no process of the container look into this one or enter it: it changed its users and
    // has run no program since. The box is whole now, and its owner may come in.
    prctl(PR_SET_DUMPABLE, 1);
    say(own, -1);
    close(own);
    sigset_t ended;
    sigemptyset(&ended);
    sigaddset(&ended, SIGCHLD);
    sigprocmask(SIG_BLOCK, &ended, NULL);
    for (int signal;; sigwait(&ended, &signal)) while (waitpid(-1, NULL, WNOHANG) > 0) {}
}

// MARK: The box's files

static void build_tree(const char *boxes, const char *name, char *const *shown) {
    make_tree();
    // Its folder first, refused where it or anything on the way to it is a link; at the same path in the box.
    char from[600];
    join(from, sizeof from, "%s/%s", boxes, name);
    int folder = inside(from);
    graft(folder, from + 1, 0, -1);
    // One box at a time for a folder. A file is locked, not the folder: from a descriptor of a folder that is outside the
    // box, ".." would lead out of it.
    struct open_rule how = { .flags = O_RDONLY | O_CREAT | O_NONBLOCK | O_CLOEXEC, .mode = 0600, .resolve = RESOLVE_BENEATH | RESOLVE_NO_SYMLINKS | RESOLVE_NO_XDEV };
    lockfd = must((int)syscall(SYS_openat2, folder, "box.lock", &how, sizeof how), "%s/box.lock", from);
    struct stat about;
    must(fstat(lockfd, &about), "box.lock");
    if (!S_ISREG(about.st_mode)) { errno = EINVAL; die("%s/box.lock isn't a file", from); }
    if (flock(lockfd, LOCK_EX | LOCK_NB)) {
        if (errno != EWOULDBLOCK) die("%s/box.lock", from);
        fprintf(stderr, "box-start: this folder has a box already\n");
        exit(3);
    }
    static const struct { const char *own, *at; mode_t mode; } parts[] = {
        { "tmp", "tmp", 01777 }, { "vartmp", "var/tmp", 01777 }, { "varlib", "var/lib", 0755 }, { "work", "work", 0777 },
    };
    for (size_t i = 0; i < sizeof parts / sizeof *parts; i++) {
        if (mkdirat(folder, parts[i].own, parts[i].mode) && errno != EEXIST) die("%s/%s", from, parts[i].own);
        int part = must(beneath(folder, parts[i].own, O_PATH | O_DIRECTORY), "%s/%s", from, parts[i].own);
        graft(part, parts[i].at, 0, -1);
        close(part);
    }
    close(folder);

    // What of the container's system it sees.
    int users = -1;
    for (int i = 0; shown[i]; i++) {
        int owned = shown[i][0] == '+';
        if (owned && users < 0) users = owners();
        graft_path(shown[i] + owned, 1, owned ? users : -1);
    }
    if (users >= 0) close(users);
    graft_path("/sys", 1, -1);
    static const char *const links[][2] = { { "usr/bin", "bin" }, { "usr/sbin", "sbin" }, { "usr/lib", "lib" } };
    for (size_t i = 0; i < sizeof links / sizeof *links; i++) must(symlink(links[i][0], links[i][1]), "%s", links[i][1]);

    fresh("tmpfs", "run", MS_NOSUID | MS_NODEV, "mode=755,size=64m");
    fresh("tmpfs", "run/nothing", MS_NOSUID | MS_NODEV, "mode=755,size=4k");
    close(place("run/nothing/folder"));
    empty("run/nothing/file", 0444);
    must(mount(NULL, "run/nothing", NULL, MS_REMOUNT | MS_RDONLY | MS_NOSUID | MS_NODEV, NULL), "the covers");
    close(place("run/box/second/proc"));
    must(mkfifo("run/box/start", 0600), "/run/box/start");

    // Six devices, made here: the box can make none, and binding the container's would be a mount for each.
    fresh("tmpfs", "dev", MS_NOSUID, "mode=755,size=1m");
    static const struct { const char *at; unsigned major, minor; } devices[] = {
        { "dev/null", 1, 3 }, { "dev/zero", 1, 5 }, { "dev/full", 1, 7 },
        { "dev/random", 1, 8 }, { "dev/urandom", 1, 9 }, { "dev/tty", 5, 0 },
    };
    for (size_t i = 0; i < sizeof devices / sizeof *devices; i++)
        must(mknod(devices[i].at, S_IFCHR | 0666, makedev(devices[i].major, devices[i].minor)), "%s", devices[i].at);
    fresh("devpts", "dev/pts", MS_NOSUID | MS_NOEXEC, "newinstance,ptmxmode=0666,mode=620");
    fresh("tmpfs", "dev/shm", MS_NOSUID | MS_NODEV, "mode=1777");
    close(place("dev/mqueue"));
    static const char *const names[][2] = { { "pts/ptmx", "dev/ptmx" }, { "/proc/self/fd", "dev/fd" }, { "/proc/self/fd/0", "dev/stdin" },
                                            { "/proc/self/fd/1", "dev/stdout" }, { "/proc/self/fd/2", "dev/stderr" } };
    for (size_t i = 0; i < sizeof names / sizeof *names; i++) must(symlink(names[i][0], names[i][1]), "%s", names[i][1]);
    close(place("proc"));
}

// MARK: The container

// Its numbers in each process namespace it is in, outermost first; how many.
static int numbers(const char *pid, int *out, int room) {
    char path[64], text[4096];
    join(path, sizeof path, "%s/status", pid);
    int file = openat(procfd, path, O_RDONLY | O_CLOEXEC);
    if (file < 0) return 0;
    ssize_t length = read(file, text, sizeof text - 1);
    close(file);
    if (length <= 0) return 0;
    text[length] = 0;
    char *at = strstr(text, "\nNSpid:");
    if (!at) return 0;
    at += strlen("\nNSpid:");
    int count = 0;
    for (; count < room; count++) {
        while (*at == ' ' || *at == '\t') at++;
        if (*at < '0' || *at > '9') break;
        out[count] = (int)strtol(at, &at, 10);
    }
    return count;
}

// The container's first process, held: number 1 of a process namespace right under this VM's, in the container's group.
static int container_process(const char *container) {
    char group[256];
    join(group, sizeof group, "0::/container/%s", container);
    DIR *all = fdopendir(must(openat(procfd, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC), "/proc"));
    if (!all) die("/proc");
    int found = -1;
    for (struct dirent *entry; found < 0 && (entry = readdir(all));) {
        int own[3];
        if (entry->d_name[0] < '1' || entry->d_name[0] > '9' || numbers(entry->d_name, own, 3) != 2 || own[1] != 1) continue;
        int held = (int)syscall(SYS_pidfd_open, atoi(entry->d_name), 0);
        if (held < 0) continue;
        char path[64], text[512];
        join(path, sizeof path, "%s/cgroup", entry->d_name);
        int file = openat(procfd, path, O_RDONLY | O_CLOEXEC);
        ssize_t length = file < 0 ? -1 : read(file, text, sizeof text - 1);
        if (file >= 0) close(file);
        text[length > 0 ? length : 0] = 0;
        size_t prefix = strlen(group);
        if (!strncmp(text, group, prefix) && (text[prefix] == '\n' || text[prefix] == '/')) found = held;
        else close(held);
    }
    closedir(all);
    if (found < 0) { errno = ESRCH; die("the container %s", container); }
    return found;
}

// The control group the box counts in: under the container's, by the name Visor gives a session's.
static int control_group(const char *container, const char *group) {
    if (!strcmp(group, "-")) return -1;
    char path[400];
    join(path, sizeof path, "/sys/fs/cgroup/container/%s/%s/cgroup.procs", container, group);
    int procs = open(path, O_WRONLY | O_CLOEXEC | O_NOFOLLOW);
    if (procs < 0 && errno == ENOENT) {
        fprintf(stderr, "box-start: this session has no control group of its own, which its box would count in\n");
        exit(1);
    }
    return must(procs, "the session's group");
}

static int plain(const char *text, size_t most) {
    size_t length = strlen(text);
    return length > 0 && length <= most && strspn(text, "abcdefghijklmnopqrstuvwxyz0123456789-") == length;
}

// Whole, and with no step that is empty, "." or "..".
// Nor in what a box has of its own, or over it: what is mounted there is named by a path, which must stay the box's.
static int plain_path(const char *path) {
    if (path[0] != '/' || strlen(path) > 150) return 0;
    static const char *const own[] = { "/run", "/dev", "/proc", "/sys", "/tmp", "/work", "/var/tmp", "/var/lib", "/bin", "/sbin", "/lib" };
    for (size_t i = 0; i < sizeof own / sizeof *own; i++) {
        size_t shorter = strlen(path) < strlen(own[i]) ? strlen(path) : strlen(own[i]);
        if (!strncmp(path, own[i], shorter) && (path[shorter] == '/' || !path[shorter]) && (own[i][shorter] == '/' || !own[i][shorter])) return 0;
    }
    for (const char *step = path; *step;) {
        size_t length = strcspn(++step, "/");
        if (!length || (length == 1 && step[0] == '.') || (length == 2 && step[0] == '.' && step[1] == '.')) return 0;
        step += length;
    }
    return 1;
}

int main(int argc, char **argv) {
    dup2(1, 2);   // the engine reads one
    int right = argc >= 5 && plain(argv[1], 60) && (!strcmp(argv[2], "-") || plain(argv[2], 80)) && plain_path(argv[3]) && plain(argv[4], 80);
    for (int i = 5; right && i < argc; i++) right = plain_path(argv[i] + (argv[i][0] == '+'));
    if (!right) { fprintf(stderr, "Usage: box-start <container> <group> <boxes> <name> <shown folder>...\n"); return 2; }
    const char *name = argv[4];

    // No process of the container may look into this one, or into those it makes, until a box is whole.
    must(prctl(PR_SET_DUMPABLE, 0), "its own privacy");

    // What is read outside the container, before its files are this process's.
    procfd = must(open("/proc", O_PATH | O_DIRECTORY | O_CLOEXEC), "/proc");
    int container = container_process(argv[1]);
    int group = control_group(argv[1], argv[2]);

    must(setns(container, CLONE_NEWNS), "the container's files");
    must(unshare(CLONE_NEWNS), "mounts of its own");
    must(mount(NULL, "/", NULL, MS_REC | MS_PRIVATE, NULL), "mounts of its own");
    rootfd = must(open("/", O_PATH | O_DIRECTORY | O_CLOEXEC), "the container's root");
    umask(0);
    build_tree(argv[3], name, argv + 5);

    // The box's two processes, which wait among the container's, with its rights and fewer. They count in the group from
    // their first moment, so all of the box does.
    int outer[2], inner[2], on = 1;
    must(socketpair(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0, outer), "a socket");
    must(socketpair(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0, inner), "a socket");
    must(setsockopt(outer[0], SOL_SOCKET, SO_PASSCRED, &on, sizeof on), "a socket");
    must(setsockopt(inner[0], SOL_SOCKET, SO_PASSCRED, &on, sizeof on), "a socket");
    must(setns(container, CLONE_NEWPID), "the container's process numbers");
    pid_t made = must(fork(), "fork");
    if (!made) {
        if (group >= 0) { must(write(group, "0", 1), "the session's group"); close(group); }
        close(treefd);
        close(rootfd);
        close(procfd);
        close(container);
        // box-start's own ends: held here, its death would never be noticed.
        close(outer[0]);
        close(inner[0]);
        // Mounts of its own again: none of what is made below ever shows where the box's owner could look.
        must(unshare(CLONE_NEWNS), "the box's mounts");
        must(unshare(CLONE_NEWUSER | CLONE_NEWIPC | CLONE_NEWUTS | CLONE_NEWNET | CLONE_NEWPID), "the box");
        must(say(outer[1], -1), "the box's users");
        char byte;
        if (recv(outer[1], &byte, 1, 0) != 1) _exit(1);
        if (setgroups(0, NULL) || setresgid(0, 0, 0) || setresuid(0, 0, 0)) die("the box's users");
        if (must(fork(), "fork") == 0) first(outer[1], inner[1], name);
        _exit(0);
    }
    close(outer[1]);
    close(inner[1]);
    char path[128];
    speaker(outer[0]);
    join(path, sizeof path, "%d/uid_map", made);
    write_text(procfd, path, USERS);
    join(path, sizeof path, "%d/gid_map", made);
    write_text(procfd, path, GROUPS);
    must(say(outer[0], -1), "the box");
    pid_t one = speaker(outer[0]), two = speaker(inner[0]);

    // What is forked from here is outside the container again.
    int own = must(openat(procfd, "self/ns/pid", O_RDONLY | O_CLOEXEC), "its own process numbers");
    must(setns(own, CLONE_NEWPID), "its own process numbers");
    proc_of(one, "proc");
    proc_of(two, "run/box/second/proc");
    must(umount2("run/nothing", MNT_DETACH), "the covers");   // they keep it; one mount less in the box
    must(mount(NULL, ".", NULL, MS_REMOUNT | MS_BIND | MS_RDONLY | MS_NOSUID | MS_NODEV, NULL), "the tree read-only");
    must(mount(NULL, "dev", NULL, MS_REMOUNT | MS_BIND | MS_RDONLY | MS_NOSUID, NULL), "/dev read-only");
    // The container's root again for a moment, as pivot_root replaces the root it's called with.
    must(fchdir(rootfd), "the container's root");
    must(chroot("."), "the container's root");
    must(fchdir(treefd), "the tree");
    close(treefd);
    close(rootfd);
    must(syscall(SYS_pivot_root, ".", "."), "the tree as the root");
    must(umount2(".", MNT_DETACH), "the container's files");
    must(chdir("/"), "the tree");

    // A copy of these mounts that belongs to the box's users: the kernel locks each to its place and its settings.
    int done[2], ready[2];
    must(pipe2(done, O_CLOEXEC), "a pipe");
    must(pipe2(ready, O_CLOEXEC), "a pipe");
    pid_t keeper = must(fork(), "fork");
    char byte;
    if (!keeper) {
        close(done[1]);
        close(ready[0]);
        int box = must((int)syscall(SYS_pidfd_open, one, 0), "the box's process");
        must(setns(box, CLONE_NEWUSER), "the box's users");
        must(unshare(CLONE_NEWNS), "the box's files");
        must(write(ready[1], "", 1), "ready");
        if (read(done[0], &byte, 1) < 0) _exit(1);
        _exit(0);
    }
    close(ready[1]);
    if (read(ready[0], &byte, 1) != 1) { errno = ECHILD; die("the box's files"); }
    join(path, sizeof path, "%d/ns/mnt", keeper);
    int mounts = must(openat(procfd, path, O_RDONLY | O_CLOEXEC), "the box's files");
    must(say(outer[0], mounts), "the box's files");
    must(say(inner[0], mounts), "the box's files");
    speaker(outer[0]);
    speaker(inner[0]);
    kill(keeper, SIGKILL);
    waitpid(keeper, NULL, 0);
    waitpid(made, NULL, 0);

    int known[4];
    join(path, sizeof path, "%d", one);
    if (numbers(path, known, 4) < 2) { errno = ESRCH; die("the box's number"); }
    if (printf("box %d\n", known[1]) < 0 || fflush(stdout)) die("saying its number");
    // Only now does the box stay, whatever becomes of box-start.
    must(say(outer[0], -1), "the box");
    speaker(outer[0]);
    return 0;
}
