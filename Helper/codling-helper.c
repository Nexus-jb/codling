// SPDX-License-Identifier: Apache-2.0
//
// codling-helper: Codling's root helper.
//
// Codling starts the helper as root through a spawn persona, which takes an
// entitlement that only Codling holds. The helper is not setuid, so any other
// program that runs it gets no more rights than it already had. It does only
// the commands listed in main(), and takes no paths from its caller: it finds
// the jailbreak root from where it is installed.
//
//   codling-helper check   prints the identity it runs with and whether it
//                          can write the package database, as one JSON
//                          object. It changes nothing.
//   codling-helper audit   runs dpkg --audit and apt-get check, which only
//                          read, and prints their status and output as JSON.
//   codling-helper configure-pending
//                          runs dpkg --configure -a, which finishes setting
//                          up packages that were unpacked or left half
//                          configured, keeping changed configuration files,
//                          and prints its status and output as JSON.
//   codling-helper update-lists
//                          runs apt-get update, so that apt knows the
//                          packages Codling shows. Sources that are not
//                          signed are read too, as other package managers
//                          do; Codling warns about their packages before
//                          installing them. It is stopped after five
//                          minutes: a server that stalls must not keep
//                          apt's lock. Then it leaves the entries apt
//                          cannot read out of apt's lists (clean_lists),
//                          and says which lists it changed.
//   codling-helper pins
//                          runs apt-cache policy, which prints the priority
//                          apt gives each source and the packages pinned to
//                          a version, so that Codling offers as updates only
//                          the versions apt would install. It changes
//                          nothing and takes no arguments.
//   codling-helper simulate OPERATION...
//                          runs apt-get install -s, which works out what a
//                          change would do and changes nothing. An operation
//                          is +package (install or upgrade), -package
//                          (remove) or =package (install the version
//                          installed again, from apt's sources), or one of
//                          those add_operations describes.
//   codling-helper apply [--trust-unsigned] [--allow-removals] OPERATION...
//                          makes the change with apt-get install -y. Without
//                          --trust-unsigned, packages from sources that are
//                          not signed are refused; without --allow-removals,
//                          a change that would remove packages the operations
//                          do not name is refused. Essential packages are
//                          never removed.
//   codling-helper download [--trust-unsigned] [--allow-removals] OPERATION...
//                          downloads what apply would install, with
//                          apt-get install -y --download-only, and changes
//                          nothing else. apt checks signatures only here,
//                          not in a simulation: without --trust-unsigned it
//                          stops, before downloading, at packages from
//                          sources that are not signed, and names them.
//                          It is stopped after fifteen minutes; apply,
//                          which runs dpkg, never is.
//   codling-helper respring
//                          stops SpringBoard with SIGKILL, and launchd starts
//                          it again at once, so that tweaks load. Codling
//                          signals SpringBoard itself first; this is for when
//                          it cannot. sbreload is not used: it restarts the
//                          render server too, which closes every app.
//   codling-helper backup PACKAGE...
//                          rebuilds the .deb of each installed package from
//                          dpkg's database and the files on disk (repack.c),
//                          into JAILBREAK/var/lib/codling/backups, which only
//                          root can write, so that undo can put it back. The
//                          newest backups are kept; older ones are deleted.
//   codling-helper add-source URI
//                          adds a flat repository to JAILBREAK/etc/apt/
//                          sources.list.d/codling.sources, the only sources
//                          file Codling writes. URI is http:// or https://, a
//                          host in lower case and a path ending in "/", with
//                          nothing in it that apt or a shell could read
//                          another way.
//   codling-helper remove-source URI
//                          takes the repository at URI out of every sources
//                          file apt reads: a deb822 stanza, or the address in
//                          a stanza with several, and a one-line "deb" entry.
//                          Comments and the other sources stay. An emptied
//                          codling.sources is deleted; other files stay, as
//                          their package manager may own them.
//   codling-helper take-purchase PACKAGE VERSION
//                          takes the .deb Codling downloaded itself, after a
//                          purchase or when apt would not trust the
//                          certificate of the source's server, from its
//                          caches (PACKAGE_VERSION.deb in
//                          the inbox below, a name the helper makes itself,
//                          opened without following links), checks it
//                          against the SHA256 hash apt lists for that
//                          version, and keeps it in
//                          JAILBREAK/var/lib/codling/purchases, which only
//                          root can write. The download is deleted either
//                          way.
//   codling-helper take-file TOKEN
//                          takes a .deb the user opened in Codling from its
//                          caches (TOKEN.deb in the files inbox below, TOKEN
//                          being 32 hex digits Codling chose, opened without
//                          following links), keeps it in
//                          JAILBREAK/var/lib/codling/files, which only root
//                          can write, and prints its control fields as
//                          dpkg-deb reads them. No source vouches for such a
//                          file: the user chose it. The file in the caches is
//                          deleted either way.
//   codling-helper burrow-state
//                          runs Burrow's burrowctl json, which prints the
//                          tweak loader in use, the loader settings, every
//                          tweak and Safe Mode's events, and prints its status
//                          and output as JSON. It changes nothing.
//   codling-helper burrow-tweak on|off TWEAK [PROCESS]
//                          turns a tweak back on or off with burrowctl enable
//                          or disable, in the process PROCESS (a bundle
//                          identifier or an executable name), or everywhere
//                          with PROCESS "*". Without PROCESS, on means
//                          wherever it is off. TWEAK may be "*", every tweak.
//   codling-helper burrow-loader burrow|ellekit
//                          makes Burrow's or ElleKit's loader the one that
//                          loads tweaks into new processes, with burrowctl
//                          loader. Burrow's guard goes back to ElleKit's by
//                          itself when Burrow's loader crashes.
//   codling-helper burrow-clear-crashes
//                          empties Burrow's crash log with burrowctl
//                          clear-crashes, when the user asks. Safe Mode's
//                          settings and events stay.
//
// Operations name packages only: letters, digits, "+", "-" and ".", starting
// with a letter or digit and ending with a letter, a digit or "+". A third
// operation, @package=version, installs that version from its backup, a
// fourth, $package=version, installs a purchased package that take-purchase
// checked, and a fifth, %TOKEN, installs the file take-file kept; the
// version and the token are checked too, and the helper finds the file
// itself. A purchase reaches apt as package=version, never as a file: see
// stage_purchases. Nothing else from the caller reaches apt.

#include "repack.h"
#include "tool-path.h"
#include "sha256.h"

#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdint.h>
#ifdef __APPLE__
#include <mach-o/dyld.h>
#else
// Linux, where scripts/test-sources.sh tests parts of the helper; its driver
// provides this.
int _NSGetExecutablePath(char *buffer, uint32_t *size);
#endif
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <stdarg.h>
#include <sys/wait.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

extern char **environ;

// Where the helper sits below the jailbreak root.
static const char app_suffix[] = "/Applications/Codling.app/codling-helper";

// The jailbreak root this copy of Codling is installed in: the helper's own
// path with every link followed, less app_suffix. Rootless resolves /var/jb
// into /private/preboot; RootHide's root is a hidden directory.
static int jailbreak_root(char root[PATH_MAX]) {
    char path[PATH_MAX];
    uint32_t size = sizeof path;
    if (_NSGetExecutablePath(path, &size) != 0) {
        return -1;
    }
    char resolved[PATH_MAX];
    if (!realpath(path, resolved)) {
        return -1;
    }
    size_t length = strlen(resolved);
    size_t suffix = sizeof app_suffix - 1;
    if (length <= suffix || strcmp(resolved + length - suffix, app_suffix) != 0) {
        return -1;
    }
    memcpy(root, resolved, length - suffix);
    root[length - suffix] = '\0';
    return 0;
}

static int check(void) {
    char root[PATH_MAX];
    if (jailbreak_root(root) != 0) {
        puts("{\"error\":\"The helper is not inside Codling.app in a jailbreak root.\"}");
        return 70;
    }
    char dpkg[PATH_MAX];
    int length = snprintf(dpkg, sizeof dpkg, "%s/var/lib/dpkg", root);
    int writable = length > 0 && (size_t)length < sizeof dpkg && access(dpkg, W_OK) == 0;
    printf("{\"uid\":%u,\"euid\":%u,\"gid\":%u,\"egid\":%u,\"dpkgWritable\":%s}\n", (unsigned)getuid(),
           (unsigned)geteuid(), (unsigned)getgid(), (unsigned)getegid(), writable ? "true" : "false");
    return 0;
}

enum { output_limit = 1 << 20 };

// Prints a JSON string, escaping what JSON requires.
static void print_json_string(const char *text, size_t length) {
    putchar('"');
    for (size_t i = 0; i < length; i++) {
        unsigned char c = (unsigned char)text[i];
        switch (c) {
        case '"': fputs("\\\"", stdout); break;
        case '\\': fputs("\\\\", stdout); break;
        case '\n': fputs("\\n", stdout); break;
        case '\r': fputs("\\r", stdout); break;
        case '\t': fputs("\\t", stdout); break;
        default:
            if (c < 0x20) {
                printf("\\u%04x", c);
            } else {
                putchar(c);
            }
        }
    }
    putchar('"');
}

// The PATH the jailbreak's programs run with: the jailbreak's directories,
// then the system's, each written as those programs see it (tool-path.h).
static void tool_search_path(const char *root, char *out, size_t size) {
    static const char *const directories[] = { "/usr/sbin", "/usr/bin", "/sbin", "/bin" };
    size_t used = (size_t)snprintf(out, size, "PATH=");
    for (int pass = 0; pass < 2; pass++) {
        for (size_t i = 0; i < sizeof directories / sizeof *directories && used < size; i++) {
            char real[PATH_MAX];
            char seen[PATH_MAX];
            snprintf(real, sizeof real, "%s%s", pass == 0 ? root : "", directories[i]);
            if (codling_tool_path(root, real, seen, sizeof seen) != 0) {
                continue;
            }
            used += (size_t)snprintf(out + used, size - used, "%s%s", used > 5 ? ":" : "", seen);
        }
    }
}

// Seconds on a clock that changes to the date and time do not move.
static double monotonic_seconds(void) {
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    return (double)now.tv_sec + (double)now.tv_nsec / 1e9;
}

// The exit status of a program that run_collect_within stopped, as
// timeout(1) reports it.
enum { stopped_status = 124 };

// Runs a program from the jailbreak. Returns its exit status, or -1 when it
// did not start. What it prints goes to output_file when that is not -1,
// and otherwise to *output with its errors; *output holds its errors in any
// case, at most output_limit bytes, or why it did not start. The caller
// frees *output.
//
// With a time_limit in seconds, the program runs in a process group of its
// own, which holds what it starts, such as apt's download methods. When it
// has not finished in time, the group is stopped with SIGTERM, and five
// seconds later with SIGKILL; the status is stopped_status, and the output
// ends with a line that says so. Only what changes nothing is given a limit:
// stopping dpkg half way would leave packages broken.
static int run_within(const char *root, const char *program, const char *const *arguments, int time_limit,
                      int output_file, char **output, size_t *length) {
    *length = 0;
    *output = malloc(output_limit);
    if (!*output) {
        return -1;
    }
    char path[PATH_MAX];
    snprintf(path, sizeof path, "%s%s", root, program);
    char search[8 * PATH_MAX];
    tool_search_path(root, search, sizeof search);
#ifdef codling_test_environment
    // The tests' own apt configuration; never in the helper itself.
    char *const environment[] = { search, "DEBIAN_FRONTEND=noninteractive", "LANG=C", "LC_ALL=C",
                                  codling_test_environment, NULL };
#else
    char *const environment[] = { search, "DEBIAN_FRONTEND=noninteractive", "LANG=C", "LC_ALL=C", NULL };
#endif

    int pipe_ends[2];
    if (pipe(pipe_ends) != 0) {
        *length = (size_t)snprintf(*output, output_limit, "pipe failed");
        return -1;
    }
    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0);
    posix_spawn_file_actions_adddup2(&actions, output_file >= 0 ? output_file : pipe_ends[1], STDOUT_FILENO);
    posix_spawn_file_actions_adddup2(&actions, pipe_ends[1], STDERR_FILENO);
    posix_spawn_file_actions_addclose(&actions, pipe_ends[0]);
    posix_spawn_file_actions_addclose(&actions, pipe_ends[1]);
    posix_spawnattr_t attributes;
    posix_spawnattr_init(&attributes);
    if (time_limit > 0) {
        posix_spawnattr_setflags(&attributes, POSIX_SPAWN_SETPGROUP);
        posix_spawnattr_setpgroup(&attributes, 0);
    }
    pid_t pid;
    int spawned = posix_spawn(&pid, path, &actions, &attributes, (char *const *)arguments, environment);
    posix_spawn_file_actions_destroy(&actions);
    posix_spawnattr_destroy(&attributes);
    close(pipe_ends[1]);
    if (spawned != 0) {
        close(pipe_ends[0]);
        *length = (size_t)snprintf(*output, output_limit, "%s", strerror(spawned));
        return -1;
    }

    double deadline = monotonic_seconds() + time_limit;
    int sent = 0;
    for (;;) {
        if (time_limit > 0) {
            double left = deadline - monotonic_seconds();
            if (left <= 0) {
                if (sent == SIGKILL) {
                    // Something in the group holds the output open after
                    // SIGKILL; stop reading.
                    break;
                }
                sent = sent == 0 ? SIGTERM : SIGKILL;
                killpg(pid, sent);
                deadline = monotonic_seconds() + 5;
                continue;
            }
            struct pollfd watch = { .fd = pipe_ends[0], .events = POLLIN };
            int ready = poll(&watch, 1, (int)(left * 1000) + 1);
            if (ready < 0 && errno != EINTR) {
                break;
            }
            if (ready <= 0) {
                continue;
            }
        }
        char chunk[4096];
        ssize_t got = read(pipe_ends[0], chunk, sizeof chunk);
        if (got < 0 && errno == EINTR) {
            continue;
        }
        if (got <= 0) {
            break;
        }
        size_t keep = (size_t)got;
        if (*length + keep > output_limit) {
            keep = output_limit - *length;
        }
        memcpy(*output + *length, chunk, keep);
        *length += keep;
    }
    close(pipe_ends[0]);
    if (sent != 0) {
        // What it started may still hold on after it ended.
        killpg(pid, SIGKILL);
    }
    int raw = 0;
    while (waitpid(pid, &raw, 0) < 0 && errno == EINTR) {
    }
    if (sent != 0) {
        char note[160];
        int minutes = (time_limit + 59) / 60;
        int written = snprintf(note, sizeof note, "\ncodling-helper: stopped %s after %d minute%s, as it had not finished.\n",
                               arguments[0], minutes, minutes == 1 ? "" : "s");
        size_t size = written > 0 ? (size_t)written : 0;
        if (size > sizeof note - 1) {
            size = sizeof note - 1;
        }
        if (*length + size > output_limit) {
            *length = output_limit - size;
        }
        memcpy(*output + *length, note, size);
        *length += size;
        return stopped_status;
    }
    return WIFEXITED(raw) ? WEXITSTATUS(raw) : 128 + WTERMSIG(raw);
}

// Runs a program from the jailbreak with its output and errors together.
// Returns its exit status, or -1 when it did not start. *output holds what
// it printed, at most output_limit bytes, or why it did not start; the
// caller frees it. A time_limit stops it as run_within says.
static int run_collect_within(const char *root, const char *program, const char *const *arguments,
                              int time_limit, char **output, size_t *length) {
    return run_within(root, program, arguments, time_limit, -1, output, length);
}

static int run_collect(const char *root, const char *program, const char *const *arguments, char **output,
                       size_t *length) {
    return run_collect_within(root, program, arguments, 0, output, length);
}

// Runs a program from the jailbreak with its output and errors together,
// within time_limit seconds when it is not 0 (run_collect_within), and
// prints {"status":N,"output":"..."}.
static void run_and_report_within(const char *root, const char *program, const char *const *arguments,
                                  int time_limit) {
    char *output = NULL;
    size_t length = 0;
    int status = run_collect_within(root, program, arguments, time_limit, &output, &length);
    printf("{\"status\":%d,\"output\":", status);
    print_json_string(output ? output : "", length);
    putchar('}');
    free(output);
}

static void run_and_report(const char *root, const char *program, const char *const *arguments) {
    run_and_report_within(root, program, arguments, 0);
}

// How long apt-get may wait for a server that sends nothing, in seconds, and
// how long apt-get update and a download may take in all. A connection that
// stalls without closing has kept apt-get update waiting for an hour.
#define apt_timeout "30"
enum { update_time_limit = 5 * 60, download_time_limit = 15 * 60 };

// Exits with the error JSON when the helper is not where Codling installs it.
static void require_root(char root[PATH_MAX]) {
    if (jailbreak_root(root) != 0) {
        puts("{\"error\":\"The helper is not inside Codling.app in a jailbreak root.\"}");
        exit(70);
    }
}

static void usage_error(const char *message) {
    printf("{\"error\":");
    print_json_string(message, strlen(message));
    puts("}");
    fprintf(stderr, "%s\n", message);
    exit(64);
}

// Prints {"error":...} and the message, and exits with status 1: the
// command was understood but could not be done.
static void failure(const char *message) {
    printf("{\"error\":");
    print_json_string(message, strlen(message));
    puts("}");
    fprintf(stderr, "%s\n", message);
    exit(1);
}

enum { name_limit = 128, operation_limit = 200, backups_kept = 60 };

static const char backups_suffix[] = "/var/lib/codling/backups";

// A package name as dpkg accepts it, kept to what cannot be read as an
// option, a pattern or a path.
static int valid_package(const char *name) {
    size_t length = strlen(name);
    if (length < 2 || length > name_limit) {
        return 0;
    }
    for (size_t i = 0; i < length; i++) {
        char c = name[i];
        int alnum = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9');
        if (!alnum && c != '+' && c != '-' && c != '.') {
            return 0;
        }
        if (i == 0 && !alnum) {
            return 0;
        }
        if (i == length - 1 && !alnum && c != '+') {
            return 0;
        }
    }
    return 1;
}

// A Debian version: a digit first, then letters, digits and ".+~:-".
static int valid_version(const char *version) {
    size_t length = strlen(version);
    if (length < 1 || length > 128 || version[0] < '0' || version[0] > '9') {
        return 0;
    }
    for (size_t i = 0; i < length; i++) {
        char c = version[i];
        int alnum = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9');
        if (!alnum && !strchr(".+~:-", c)) {
            return 0;
        }
    }
    return 1;
}

enum { backup_path_size = PATH_MAX };

// Splits name=version into the package name, in package, and the version,
// checking both. 0 when they are valid.
static int split_versioned(const char *text, char package[name_limit + 1], const char **version) {
    const char *equals = strchr(text, '=');
    size_t name_length = equals ? (size_t)(equals - text) : 0;
    if (!equals || name_length > name_limit) {
        return -1;
    }
    memcpy(package, text, name_length);
    package[name_length] = '\0';
    if (!valid_package(package) || !valid_version(equals + 1)) {
        return -1;
    }
    *version = equals + 1;
    return 0;
}

static const char purchases_suffix[] = "/var/lib/codling/purchases";

// Where Codling, which runs as mobile, leaves a package for the helper:
// Library/Caches/com.nexusjb.codling/purchases in mobile's home for one it
// downloaded after a purchase, and .../files for a .deb the user opened in
// Codling. The helper takes them from here into purchases_suffix and
// files_suffix. Any program running as mobile can change these directories,
// so each is opened without following a link (open_inbox).
static const char mobile_home[] = "/private/var/mobile";
static const char *const inbox_parents[] = { "Library", "Caches", "com.nexusjb.codling" };
static const char purchases_inbox[] = "purchases";
static const char files_inbox[] = "files";
static const char files_suffix[] = "/var/lib/codling/files";

// Where apt keeps the archives it downloads, and an empty one for asking apt
// what it would download (stage_purchases).
static const char archives_suffix[] = "/var/cache/apt/archives";
static const char uris_suffix[] = "/var/lib/codling/uris";

enum { mobile_uid = 501, sha256_hex_size = 65, hashes_limit = 16 };

// A purchased package's file name: NAME_VERSION.deb, with ":" in the
// version escaped as in backups. 0 when it fits.
static int purchase_file_name(const char *name, const char *version, char *file, size_t size) {
    char escaped[512];
    codling_escape_version(version, escaped, sizeof escaped);
    int written = snprintf(file, size, "%s_%s.deb", name, escaped);
    return written > 0 && (size_t)written < size ? 0 : -1;
}

// The checked copy of a purchased package. 0 when it exists.
static int purchase_path(const char *root, const char *name, const char *version, char path[backup_path_size]) {
    char file[NAME_MAX + 1];
    struct stat info;
    if (purchase_file_name(name, version, file, sizeof file) != 0) {
        return -1;
    }
    int written = snprintf(path, backup_path_size, "%s%s/%s", root, purchases_suffix, file);
    if (written < 0 || written >= backup_path_size) {
        return -1;
    }
    return lstat(path, &info) == 0 && S_ISREG(info.st_mode) && info.st_uid == 0 ? 0 : -1;
}

// The SHA256 fields of the records apt-cache show printed, in lower case.
// Returns how many it found, at most limit.
static size_t listed_sha256(const char *text, size_t length, char hashes[][sha256_hex_size], size_t limit) {
    static const char field[] = "SHA256:";
    const size_t field_length = sizeof field - 1;
    size_t found = 0;
    size_t start = 0;
    while (start < length && found < limit) {
        size_t end = start;
        while (end < length && text[end] != '\n') {
            end++;
        }
        if (end - start > field_length && strncmp(text + start, field, field_length) == 0) {
            size_t first = start + field_length;
            size_t last = end;
            while (first < last && (text[first] == ' ' || text[first] == '\t')) {
                first++;
            }
            while (last > first && (text[last - 1] == ' ' || text[last - 1] == '\t' || text[last - 1] == '\r')) {
                last--;
            }
            int valid = last - first == 64;
            for (size_t i = 0; valid && i < 64; i++) {
                char c = (char)tolower((unsigned char)text[first + i]);
                valid = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f');
                hashes[found][i] = c;
            }
            if (valid) {
                hashes[found][64] = '\0';
                found++;
            }
        }
        start = end + 1;
    }
    return found;
}

// The backup of name at version: NAME_VERSION_ARCH.deb in the backups
// directory, found by listing it. 0 when it exists.
static int backup_path(const char *root, const char *name, const char *version, char path[backup_path_size]) {
    char directory[PATH_MAX];
    snprintf(directory, sizeof directory, "%s%s", root, backups_suffix);
    char escaped[512];
    codling_escape_version(version, escaped, sizeof escaped);
    char prefix[name_limit + 520];
    snprintf(prefix, sizeof prefix, "%s_%s_", name, escaped);
    DIR *listing = opendir(directory);
    if (!listing) {
        return -1;
    }
    int found = -1;
    struct dirent *entry;
    while ((entry = readdir(listing)) != NULL) {
        size_t length = strlen(entry->d_name);
        if (strncmp(entry->d_name, prefix, strlen(prefix)) == 0 && length > 4
            && strcmp(entry->d_name + length - 4, ".deb") == 0 && !strchr(entry->d_name + strlen(prefix), '_')) {
            snprintf(path, backup_path_size, "%s/%s", directory, entry->d_name);
            found = 0;
            break;
        }
    }
    closedir(listing);
    return found;
}

// The inbox directory under home, purchases_inbox or files_inbox, every
// directory on the way opened without following a link. Returns its
// descriptor, or -1.
static int open_inbox(const char *home, const char *inbox) {
    int directory = open(home, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    for (size_t i = 0; directory >= 0 && i <= sizeof inbox_parents / sizeof *inbox_parents; i++) {
        const char *name = i < sizeof inbox_parents / sizeof *inbox_parents ? inbox_parents[i] : inbox;
        int next = openat(directory, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        close(directory);
        directory = next;
    }
    return directory;
}

// Only the newest opened files are kept: one the user opened and never
// installed has no other use, and an installed one is in dpkg.
enum { file_token_length = 32, files_kept = 10 };

// A token Codling chose for an opened file: 32 lowercase hex digits, so the
// file's name, TOKEN.deb, has no "/" and does not start with ".".
static int valid_file_token(const char *token) {
    size_t length = strlen(token);
    if (length != file_token_length) {
        return 0;
    }
    for (size_t i = 0; i < length; i++) {
        char c = token[i];
        if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))) {
            return 0;
        }
    }
    return 1;
}

// The kept copy of an opened file. 0 when it exists, is a file and is
// root's.
static int file_copy_path(const char *root, const char *token, char path[backup_path_size]) {
    struct stat info;
    if (!valid_file_token(token)) {
        return -1;
    }
    int written = snprintf(path, backup_path_size, "%s%s/%s.deb", root, files_suffix, token);
    if (written < 0 || written >= backup_path_size) {
        return -1;
    }
    return lstat(path, &info) == 0 && S_ISREG(info.st_mode) && info.st_uid == 0 ? 0 : -1;
}

// The value of field in a control stanza as dpkg-deb --field prints it: the
// first line of "Field: value", case as in the stanza. 0 when it is there
// and fits in size bytes with its null.
static int control_field(const char *text, size_t length, const char *field, char *value, size_t size) {
    size_t field_length = strlen(field);
    size_t start = 0;
    while (start < length) {
        size_t end = start;
        while (end < length && text[end] != '\n') {
            end++;
        }
        if (end - start > field_length && strncasecmp(text + start, field, field_length) == 0
            && text[start + field_length] == ':') {
            size_t first = start + field_length + 1;
            size_t last = end;
            while (first < last && (text[first] == ' ' || text[first] == '\t')) {
                first++;
            }
            while (last > first && (text[last - 1] == ' ' || text[last - 1] == '\t' || text[last - 1] == '\r')) {
                last--;
            }
            if (last - first + 1 > size) {
                return -1;
            }
            memcpy(value, text + first, last - first);
            value[last - first] = '\0';
            return 0;
        }
        start = end + 1;
    }
    return -1;
}

// The file name apt gives its download of name at version, from what
// apt-get install --print-uris printed: one line per file, 'URI' FILE SIZE
// HASH, where FILE is NAME_VERSION_ARCHITECTURE.EXTENSION with ":" in the
// version written %3a. 0 when a line names that package and version with a
// plain file name.
static int archive_name_from_uris(const char *text, size_t length, const char *name, const char *version, char *file,
                                  size_t size) {
    char escaped[512];
    codling_escape_version(version, escaped, sizeof escaped);
    char prefix[name_limit + 520];
    int prefix_length = snprintf(prefix, sizeof prefix, "%s_%s_", name, escaped);
    if (prefix_length <= 0 || (size_t)prefix_length >= sizeof prefix) {
        return -1;
    }
    const char *end = text + length;
    for (const char *line = text; line < end;) {
        const char *next = memchr(line, '\n', (size_t)(end - line));
        const char *line_end = next ? next : end;
        const char *current = line;
        line = next ? next + 1 : end;
        // The URI is quoted; the file name follows it after a space.
        if (current >= line_end || *current != '\'') {
            continue;
        }
        const char *close = memchr(current + 1, '\'', (size_t)(line_end - current - 1));
        if (!close || close + 1 >= line_end || close[1] != ' ') {
            continue;
        }
        const char *token = close + 2;
        const char *token_end = memchr(token, ' ', (size_t)(line_end - token));
        if (!token_end) {
            token_end = line_end;
        }
        size_t token_length = (size_t)(token_end - token);
        if (token_length <= (size_t)prefix_length || token_length >= size || token_length > NAME_MAX
            || strncmp(token, prefix, (size_t)prefix_length) != 0) {
            continue;
        }
        int plain = token[0] != '.';
        for (size_t i = 0; plain && i < token_length; i++) {
            plain = isalnum((unsigned char)token[i]) || strchr("._+~%-", token[i]) != NULL;
        }
        if (plain) {
            memcpy(file, token, token_length);
            file[token_length] = '\0';
            return 0;
        }
    }
    return -1;
}

// Copies the file at source into directory as file, through file.part, so
// that apt never sees half a file. 0 when it is there.
static int place_archive(const char *source, const char *directory, const char *file) {
    char target[PATH_MAX];
    char partial[PATH_MAX];
    if (snprintf(target, sizeof target, "%s/%s", directory, file) >= (int)sizeof target
        || snprintf(partial, sizeof partial, "%s.part", target) >= (int)sizeof partial) {
        return -1;
    }
    int in = open(source, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    if (in < 0) {
        return -1;
    }
    unlink(partial);
    int out = open(partial, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0644);
    if (out < 0) {
        close(in);
        return -1;
    }
    static char chunk[1 << 16];
    int copied = 1;
    for (;;) {
        ssize_t got = read(in, chunk, sizeof chunk);
        if (got < 0 && errno == EINTR) {
            continue;
        }
        if (got <= 0) {
            copied = got == 0;
            break;
        }
        for (ssize_t done = 0; copied && done < got;) {
            ssize_t wrote = write(out, chunk + done, (size_t)(got - done));
            if (wrote < 0 && errno == EINTR) {
                continue;
            }
            if (wrote <= 0) {
                copied = 0;
            } else {
                done += wrote;
            }
        }
        if (!copied) {
            break;
        }
    }
    close(in);
    if (close(out) != 0 || !copied || rename(partial, target) != 0) {
        unlink(partial);
        return -1;
    }
    return 0;
}

// apt checks a package's signature only when it takes the package from a
// source: a .deb named on its command line is installed without that check.
// So a purchase is never handed to apt as a file. Its checked copy goes into
// apt's archive cache under the name apt gives that download, and apt
// installs package=version from there after the same check as any other
// package: it refuses one from a source that is not signed unless the user
// trusts it (--trust-unsigned). apt names its downloads with print-uris,
// asked with an empty cache so that it lists every file. When apt cannot
// work out the change, nothing is staged, and the change itself reports why.
static void stage_purchases(const char *root, int count, char **operations) {
    const char *arguments[operation_limit + 16];
    static char requests[operation_limit][name_limit + 140];
    static char copies[operation_limit][backup_path_size];
    static char packages[operation_limit][name_limit + 1];
    static const char *versions[operation_limit];
    size_t used = 0;
    int purchases = 0;
    char uris[PATH_MAX];
    char partial[PATH_MAX];
    char option[PATH_MAX + 32];
    snprintf(uris, sizeof uris, "%s%s", root, uris_suffix);
    snprintf(partial, sizeof partial, "%s/partial", uris);
    char seen[PATH_MAX];
    if (codling_tool_path(root, uris, seen, sizeof seen) != 0) {
        return;
    }
    snprintf(option, sizeof option, "Dir::Cache::Archives=%s/", seen);
    arguments[used++] = "apt-get";
    arguments[used++] = "install";
    arguments[used++] = "-qq";
    arguments[used++] = "-y";
    arguments[used++] = "--print-uris";
    arguments[used++] = "-o";
    arguments[used++] = option;
    for (int i = 0; i < count && i < operation_limit; i++) {
        if (operations[i][0] != '$' || split_versioned(operations[i] + 1, packages[purchases], &versions[purchases]) != 0
            || purchase_path(root, packages[purchases], versions[purchases], copies[purchases]) != 0) {
            continue;
        }
        snprintf(requests[purchases], sizeof requests[purchases], "%s=%s", packages[purchases], versions[purchases]);
        arguments[used++] = requests[purchases];
        purchases++;
    }
    if (purchases == 0) {
        return;
    }
    arguments[used] = NULL;
    codling_remove_tree(uris);
    if (mkdir(uris, 0755) != 0 || mkdir(partial, 0755) != 0) {
        return;
    }
    char *output = NULL;
    size_t length = 0;
    int status = run_collect(root, "/usr/bin/apt-get", arguments, &output, &length);
    char archives[PATH_MAX];
    snprintf(archives, sizeof archives, "%s%s", root, archives_suffix);
    for (int i = 0; status == 0 && output && i < purchases; i++) {
        char file[NAME_MAX + 1];
        if (archive_name_from_uris(output, length, packages[i], versions[i], file, sizeof file) == 0) {
            place_archive(copies[i], archives, file);
        }
    }
    free(output);
    codling_remove_tree(uris);
}

// What add_operations asks of apt-get install besides the packages: to
// allow a version older than the one installed, and to put in again the
// version installed.
enum { restore_downgrades = 1, restore_reinstalls = 2 };

// Turns operations into apt-get install arguments: +name installs name,
// -name removes it (name-), =name installs the version installed again
// from apt's sources, @name=version installs the backup's file, and
// $name=version installs that version of a purchased package, which
// stage_purchases put in apt's archive cache, and %TOKEN installs the file
// take-file kept. The strings stay owned by argv or the buffer. Adds to
// *restores restore_downgrades | restore_reinstalls when an operation
// restores a backup or installs a file, either of which may be older than
// the version installed or the same, and restore_reinstalls for =name.
static size_t add_operations(const char *root, int count, char **operations, const char **arguments, size_t used,
                             char buffer[][backup_path_size], int *restores) {
    if (count < 1) {
        usage_error("No operations were given.");
    }
    if (count > operation_limit) {
        usage_error("Too many operations at once.");
    }
    for (int i = 0; i < count; i++) {
        const char *operation = operations[i];
        char kind = operation[0];
        const char *name = operation + (kind ? 1 : 0);
        if (kind == '@') {
            char package[name_limit + 1];
            const char *version;
            if (split_versioned(name, package, &version) != 0) {
                usage_error("A restore is not @package=version with a valid package and version.");
            }
            char found[backup_path_size];
            if (backup_path(root, package, version, found) != 0) {
                usage_error("There is no backup of that version of the package.");
            }
            // apt opens the file itself, so it gets the path as it sees it.
            if (codling_tool_path(root, found, buffer[i], backup_path_size) != 0) {
                usage_error("The backup's path is too long.");
            }
            arguments[used++] = buffer[i];
            *restores |= restore_downgrades | restore_reinstalls;
            continue;
        }
        if (kind == '$') {
            char package[name_limit + 1];
            const char *version;
            if (split_versioned(name, package, &version) != 0) {
                usage_error("A purchase is not $package=version with a valid package and version.");
            }
            if (purchase_path(root, package, version, buffer[i]) != 0) {
                usage_error("Codling has no checked download of that version of the purchased package.");
            }
            snprintf(buffer[i], backup_path_size, "%s=%s", package, version);
            arguments[used++] = buffer[i];
            continue;
        }
        if (kind == '%') {
            if (!valid_file_token(name)) {
                usage_error("An opened file is not %TOKEN with a valid token.");
            }
            char kept[backup_path_size];
            if (file_copy_path(root, name, kept) != 0) {
                usage_error("Codling no longer has that opened file. Open the package again.");
            }
            // A path, which apt installs as a file: the one the user chose,
            // which they may also install older than the version installed.
            // apt opens the file itself, so it gets the path as it sees it.
            if (codling_tool_path(root, kept, buffer[i], backup_path_size) != 0) {
                usage_error("The opened file's path is too long.");
            }
            arguments[used++] = buffer[i];
            *restores |= restore_downgrades | restore_reinstalls;
            continue;
        }
        if ((kind != '+' && kind != '-' && kind != '=') || !valid_package(name)) {
            usage_error("An operation is not +package, -package, =package, @package=version, $package=version "
                        "or %TOKEN with valid names.");
        }
        if (kind == '+') {
            arguments[used++] = name;
        } else if (kind == '=') {
            arguments[used++] = name;
            *restores |= restore_reinstalls;
        } else {
            snprintf(buffer[i], backup_path_size, "%s-", name);
            arguments[used++] = buffer[i];
        }
    }
    return used;
}

// apt reads the package index of every source before it changes anything,
// and stops for every source at one entry it cannot read: "Encountered a
// section with no Package: header", then "Problem with MergeList". apt-get
// update stores an index as the server sends it, so after it the helper
// leaves such entries out of apt's lists, as Codling's own copy does
// (AptIndexCheck in Core). An entry ends at an empty line: a line feed, any
// carriage returns, then a line feed. A line that starts with a space or a
// tab continues the field before it; any other line is a field, a name and
// a colon on that line. An entry needs a Package field with a value.

// Whether the entry text[0..length) is one apt can read.
static int readable_entry(const char *text, size_t length) {
    int package = 0;
    size_t start = 0;
    while (start < length) {
        size_t end = start;
        while (end < length && text[end] != '\n') {
            end++;
        }
        size_t content = end;
        while (content > start && text[content - 1] == '\r') {
            content--;
        }
        if (content > start && text[start] != ' ' && text[start] != '\t') {
            const char *colon = memchr(text + start, ':', content - start);
            if (!colon) {
                return 0;
            }
            size_t name_end = (size_t)(colon - text);
            while (name_end > start && (text[name_end - 1] == ' ' || text[name_end - 1] == '\t')) {
                name_end--;
            }
            if (name_end == start) {
                return 0;
            }
            if (name_end - start == 7 && strncasecmp(text + start, "Package", 7) == 0) {
                for (size_t i = (size_t)(colon - text) + 1; i < content; i++) {
                    if (text[i] != ' ' && text[i] != '\t') {
                        package = 1;
                        break;
                    }
                }
            }
        }
        start = end + 1;
    }
    return package;
}

// Copies the entries of text[0..length) that apt can read to out, each
// followed by an empty line, and returns how many it left out. out holds at
// least length + 2 bytes: only the last entry may lack a line feed.
static size_t readable_index(const char *text, size_t length, char *out, size_t *out_length) {
    size_t dropped = 0;
    size_t used = 0;
    size_t position = 0;
    for (;;) {
        while (position < length && (text[position] == '\n' || text[position] == '\r')) {
            position++;
        }
        if (position >= length) {
            break;
        }
        size_t start = position;
        size_t end = length;
        size_t scan = start;
        while (scan < length) {
            const char *feed = memchr(text + scan, '\n', length - scan);
            if (!feed) {
                break;
            }
            size_t after = (size_t)(feed - text) + 1;
            while (after < length && text[after] == '\r') {
                after++;
            }
            if (after >= length || text[after] == '\n') {
                end = (size_t)(feed - text) + 1;
                break;
            }
            scan = after;
        }
        if (readable_entry(text + start, end - start)) {
            memcpy(out + used, text + start, end - start);
            used += end - start;
            if (text[end - 1] != '\n') {
                out[used++] = '\n';
            }
            out[used++] = '\n';
        } else {
            dropped++;
        }
        position = end;
    }
    *out_length = used;
    return dropped;
}

// The largest index the helper reads, as Codling's own limit.
enum { index_limit = 512 << 20 };

// Writes data[0..length) as the file name in the lists directory, in place
// of what is there, through a new file renamed over it, with the owner and
// mode in like. Returns 0 when it did.
static int write_list(int directory, const char *name, const char *data, size_t length, const struct stat *like) {
    char temporary[NAME_MAX + 1];
    int written = snprintf(temporary, sizeof temporary, ".%.200s.codling-%ld", name, (long)getpid());
    int copy = written > 0 && (size_t)written < sizeof temporary
                   ? openat(directory, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600)
                   : -1;
    int saved = copy >= 0;
    size_t put = 0;
    while (saved && put < length) {
        ssize_t part = write(copy, data + put, length - put);
        if (part < 0 && errno == EINTR) {
            continue;
        }
        if (part <= 0) {
            saved = 0;
            break;
        }
        put += (size_t)part;
    }
    saved = saved && fchown(copy, like->st_uid, like->st_gid) == 0 && fchmod(copy, like->st_mode & 07777) == 0 &&
            fsync(copy) == 0;
    if (copy >= 0) {
        close(copy);
    }
    if (saved && renameat(directory, temporary, directory, name) == 0) {
        return 0;
    }
    if (copy >= 0) {
        unlinkat(directory, temporary, 0);
    }
    return -1;
}

// Leaves the entries apt cannot read out of each uncompressed package index
// in the lists directory, keeping the file's owner and mode, and adds a line
// to note for each file it changed. It holds apt's lock on the lists while
// it does, and changes nothing when another apt holds it.
static void clean_lists(const char *lists, char *note, size_t note_size) {
    int directory = open(lists, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (directory < 0) {
        return;
    }
    int lock = openat(directory, "lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0640);
    struct flock region = { .l_type = F_WRLCK, .l_whence = SEEK_SET };
    if (lock < 0 || fcntl(lock, F_SETLK, &region) != 0) {
        if (lock >= 0) {
            close(lock);
        }
        close(directory);
        return;
    }
    int listing = dup(directory);
    DIR *entries = listing >= 0 ? fdopendir(listing) : NULL;
    if (!entries && listing >= 0) {
        close(listing);
    }
    struct dirent *entry;
    while (entries && (entry = readdir(entries)) != NULL) {
        const char *name = entry->d_name;
        size_t name_length = strlen(name);
        static const char suffix[] = "_Packages";
        if (name[0] == '.' || name_length <= sizeof suffix - 1 ||
            strcmp(name + name_length - (sizeof suffix - 1), suffix) != 0) {
            continue;
        }
        int file = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
        if (file < 0) {
            continue;
        }
        struct stat info;
        char *text = NULL;
        size_t length = 0;
        if (fstat(file, &info) == 0 && S_ISREG(info.st_mode) && info.st_size > 0 && info.st_size <= index_limit) {
            length = (size_t)info.st_size;
            text = malloc(length);
            size_t got = 0;
            while (text && got < length) {
                ssize_t part = read(file, text + got, length - got);
                if (part < 0 && errno == EINTR) {
                    continue;
                }
                if (part <= 0) {
                    break;
                }
                got += (size_t)part;
            }
            if (got != length) {
                free(text);
                text = NULL;
            }
        }
        close(file);
        if (!text) {
            continue;
        }
        char *kept = malloc(length + 2);
        size_t kept_length = 0;
        size_t dropped = kept ? readable_index(text, length, kept, &kept_length) : 0;
        free(text);
        if (dropped == 0) {
            free(kept);
            continue;
        }
        int saved = write_list(directory, name, kept, kept_length, &info) == 0;
        free(kept);
        if (saved) {
            size_t used = strlen(note);
            snprintf(note + used, note_size - used,
                     "codling-helper: apt cannot read %zu %s in %s, such as one with no Package field, so they were "
                     "left out of apt's list.\n",
                     dropped, dropped == 1 ? "entry" : "entries", name);
        }
    }
    if (entries) {
        closedir(entries);
    }
    close(lock);
    close(directory);
}

// apt-get update skips a package index when its source's Release file
// lists only compressed copies of it, such as Packages.bz2 and Packages.gz
// with no Packages: apt 1.1 and later look an index up in the Release file
// by its uncompressed name, and otherwise say "Skipping acquire of
// configured file 'Packages' ... does not seem to provide it". Sileo and
// Zebra download indexes themselves, so such sources work there, and some
// repositories made for them never list the uncompressed name. Codling would
// show their packages, and apt would not know them.
//
// So after apt-get update the helper fills in each index apt skipped: it
// takes a compressed copy's SHA256 hash from the Release file apt kept, has
// apt-helper download that copy and check it against the hash, checks it
// again itself, has apt-helper decompress it, leaves out the entries apt
// cannot read, and writes it where apt would have.

// The name apt gives a path in its lists directory: some characters
// percent-encoded and every "/" made "_" (URItoFileName in apt, AptNaming in
// Core). Returns 0 when it fits in out.
static int apt_list_name(const char *path, char *out, size_t size) {
    static const char quoted[] = "\\|{}[]<>\"^~_=!@#$%&*";
    size_t used = 0;
    out[0] = 0;
    for (const unsigned char *c = (const unsigned char *)path; *c; c++) {
        int written;
        if (*c <= 0x20 || *c >= 0x7f || strchr(quoted, *c)) {
            written = snprintf(out + used, size - used, "%%%02x", *c);
        } else {
            written = snprintf(out + used, size - used, "%c", *c == '/' ? '_' : *c);
        }
        if (written < 0 || (size_t)written >= size - used) {
            return -1;
        }
        used += (size_t)written;
    }
    return used > 0 ? 0 : -1;
}

// The compressions apt-helper undoes, in the order apt prefers them.
static const char *const index_compressions[] = { "xz", "bz2", "lzma", "gz", "zst", "lz4" };
enum { index_compression_count = sizeof index_compressions / sizeof *index_compressions };

// Finds, in the SHA256 list of a Release or InRelease file, a compressed copy
// of the index key: the one apt prefers. Sets *compression to its place in
// index_compressions, hash to its hash in lower case and *size to its size.
// Returns 0 when there is one.
static int compressed_index(const char *release, size_t length, const char *key, int *compression,
                            char hash[65], unsigned long long *size) {
    size_t key_length = strlen(key);
    int in_sha256 = 0;
    int best = index_compression_count;
    size_t start = 0;
    while (start < length) {
        size_t end = start;
        while (end < length && release[end] != '\n') {
            end++;
        }
        size_t content = end;
        while (content > start && (release[content - 1] == '\r' || release[content - 1] == ' ' ||
                                   release[content - 1] == '\t')) {
            content--;
        }
        const char *line = release + start;
        size_t line_length = content - start;
        start = end + 1;
        static const char signature[] = "-----BEGIN PGP SIGNATURE-----";
        if (line_length >= sizeof signature - 1 && memcmp(line, signature, sizeof signature - 1) == 0) {
            break;
        }
        if (line_length == 0) {
            continue;
        }
        if (line[0] != ' ' && line[0] != '\t') {
            in_sha256 = line_length >= 7 && strncasecmp(line, "SHA256:", 7) == 0;
            continue;
        }
        if (!in_sha256) {
            continue;
        }
        // " HASH SIZE NAME"
        size_t i = 0;
        while (i < line_length && (line[i] == ' ' || line[i] == '\t')) {
            i++;
        }
        size_t hash_start = i;
        while (i < line_length && isxdigit((unsigned char)line[i])) {
            i++;
        }
        if (i - hash_start != 64 || i >= line_length || (line[i] != ' ' && line[i] != '\t')) {
            continue;
        }
        while (i < line_length && (line[i] == ' ' || line[i] == '\t')) {
            i++;
        }
        unsigned long long value = 0;
        size_t digits = 0;
        while (i < line_length && isdigit((unsigned char)line[i]) && digits < 19) {
            value = value * 10 + (unsigned long long)(line[i] - '0');
            i++;
            digits++;
        }
        if (digits == 0 || i >= line_length || (line[i] != ' ' && line[i] != '\t')) {
            continue;
        }
        while (i < line_length && (line[i] == ' ' || line[i] == '\t')) {
            i++;
        }
        const char *name = line + i;
        size_t name_length = line_length - i;
        if (name_length <= key_length + 1 || memcmp(name, key, key_length) != 0 || name[key_length] != '.') {
            continue;
        }
        for (int c = 0; c < best; c++) {
            size_t extension_length = strlen(index_compressions[c]);
            if (name_length == key_length + 1 + extension_length &&
                memcmp(name + key_length + 1, index_compressions[c], extension_length) == 0) {
                best = c;
                for (size_t h = 0; h < 64; h++) {
                    hash[h] = (char)tolower((unsigned char)line[hash_start + h]);
                }
                hash[64] = 0;
                *size = value;
                break;
            }
        }
    }
    if (best == index_compression_count) {
        return -1;
    }
    *compression = best;
    return 0;
}

// Reads a whole regular file of at most limit bytes, without following a
// link. Returns a buffer to free, or NULL.
static char *read_whole_file(int directory, const char *name, size_t limit, size_t *length, struct stat *info) {
    int file = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    if (file < 0) {
        return NULL;
    }
    char *data = NULL;
    if (fstat(file, info) == 0 && S_ISREG(info->st_mode) && (unsigned long long)info->st_size <= limit) {
        *length = (size_t)info->st_size;
        data = malloc(*length + 1);
        size_t got = 0;
        while (data && got < *length) {
            ssize_t part = read(file, data + got, *length - got);
            if (part < 0 && errno == EINTR) {
                continue;
            }
            if (part <= 0) {
                break;
            }
            got += (size_t)part;
        }
        if (data && got != *length) {
            free(data);
            data = NULL;
        }
    }
    close(file);
    return data;
}

// The largest Release or InRelease file the helper reads.
enum { release_limit = 16 << 20 };

// Adds a line to note.
static void add_note(char *note, size_t note_size, const char *format, ...) __attribute__((format(printf, 3, 4)));
static void add_note(char *note, size_t note_size, const char *format, ...) {
    size_t used = strlen(note);
    if (used + 1 >= note_size) {
        return;
    }
    va_list arguments;
    va_start(arguments, format);
    vsnprintf(note + used, note_size - used, format, arguments);
    va_end(arguments);
}

// Gets the compressed copy of one index apt skipped and writes it, as the
// comment above fill_lists says. name: the index's file in lists; key: its
// name in the Release file; uri: its address, uncompressed.
static void fill_list(const char *root, const char *lists, int directory, const char *name, const char *key,
                      const char *uri, char *note, size_t note_size) {
    char suffix[NAME_MAX + 1];
    size_t name_length = strlen(name);
    if (apt_list_name(key, suffix, sizeof suffix) != 0 || strlen(suffix) >= name_length ||
        strcmp(name + name_length - strlen(suffix), suffix) != 0) {
        return;
    }
    // The source's Release file, as apt kept it beside the index.
    size_t prefix = name_length - strlen(suffix);
    char release_name[NAME_MAX + 1];
    char *release = NULL;
    size_t release_length = 0;
    struct stat release_info;
    static const char *const release_files[] = { "InRelease", "Release" };
    for (size_t i = 0; i < 2 && !release; i++) {
        int written = snprintf(release_name, sizeof release_name, "%.*s%s", (int)prefix, name, release_files[i]);
        if (written > 0 && (size_t)written < sizeof release_name) {
            release = read_whole_file(directory, release_name, release_limit, &release_length, &release_info);
        }
    }
    if (!release) {
        return;
    }
    int compression;
    char hash[65];
    unsigned long long size;
    int found = compressed_index(release, release_length, key, &compression, hash, &size);
    free(release);
    if (found != 0) {
        return;
    }
    const char *extension = index_compressions[compression];
    const char *problem = NULL;

    char helper[PATH_MAX];
    snprintf(helper, sizeof helper, "%s/usr/libexec/apt/apt-helper", root);
    const char *helper_path = "/usr/libexec/apt/apt-helper";
    if (access(helper, X_OK) != 0) {
        helper_path = "/usr/lib/apt/apt-helper";
    }
    char work[PATH_MAX];
    char compressed[PATH_MAX], compressed_seen[PATH_MAX];
    char download[PATH_MAX * 2], expected[80];
    int made = snprintf(work, sizeof work, "%s/partial/codling-XXXXXX", lists) < (int)sizeof work &&
               mkdtemp(work) != NULL;
    int work_directory = made ? open(work, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) : -1;
    if (work_directory < 0 ||
        snprintf(compressed, sizeof compressed, "%s/index.%s", work, extension) >= (int)sizeof compressed ||
        codling_tool_path(root, compressed, compressed_seen, sizeof compressed_seen) != 0 ||
        snprintf(download, sizeof download, "%s.%s", uri, extension) >= (int)sizeof download) {
        problem = "it had nowhere to put it";
    }

    // apt-helper downloads it as apt would, and checks it against the hash.
    if (!problem) {
        snprintf(expected, sizeof expected, "SHA256:%s", hash);
        const char *const fetch[] = { "apt-helper", "-o", "Acquire::http::Timeout=" apt_timeout,
                                      "-o", "Acquire::https::Timeout=" apt_timeout, "download-file",
                                      download, compressed_seen, expected, NULL };
        char *output = NULL;
        size_t output_length = 0;
        if (run_collect_within(root, helper_path, fetch, update_time_limit, &output, &output_length) != 0) {
            problem = "the download failed or did not match the hash in the Release file";
        }
        free(output);
    }
    // And the helper checks it again, as it reads it.
    char *data = NULL;
    size_t length = 0;
    struct stat info;
    if (!problem) {
        char compressed_name[NAME_MAX + 1];
        snprintf(compressed_name, sizeof compressed_name, "index.%s", extension);
        data = read_whole_file(work_directory, compressed_name, index_limit, &length, &info);
        char got[65] = "";
        if (data) {
            codling_sha256 sum;
            codling_sha256_init(&sum);
            codling_sha256_update(&sum, data, length);
            codling_sha256_hex(&sum, got);
        }
        if (!data || (unsigned long long)length != size || strcmp(got, hash) != 0) {
            problem = "the download did not match the hash in the Release file";
        }
        free(data);
        data = NULL;
    }
    // apt-helper decompresses it as apt would.
    if (!problem) {
        int index = openat(work_directory, "index", O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
        const char *const decompress[] = { "apt-helper", "cat-file", compressed_seen, NULL };
        char *output = NULL;
        size_t output_length = 0;
        if (index < 0 ||
            run_within(root, helper_path, decompress, update_time_limit, index, &output, &output_length) != 0) {
            problem = "it could not be decompressed";
        }
        free(output);
        if (index >= 0) {
            close(index);
        }
        if (!problem) {
            data = read_whole_file(work_directory, "index", index_limit, &length, &info);
            if (!data || length == 0) {
                problem = "it could not be decompressed";
            }
        }
    }
    char *kept = NULL;
    size_t kept_length = 0;
    size_t dropped = 0;
    if (!problem) {
        kept = malloc(length + 2);
        if (!kept) {
            problem = "it had no memory for it";
        } else {
            dropped = readable_index(data, length, kept, &kept_length);
        }
    }
    free(data);
    if (work_directory >= 0) {
        char compressed_name[NAME_MAX + 1];
        snprintf(compressed_name, sizeof compressed_name, "index.%s", extension);
        unlinkat(work_directory, compressed_name, 0);
        unlinkat(work_directory, "index", 0);
        close(work_directory);
    }
    if (made) {
        rmdir(work);
    }

    // apt's lock on the lists, while the helper writes, and only where apt
    // still has nothing.
    if (!problem) {
        int lock = openat(directory, "lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0640);
        struct flock region = { .l_type = F_WRLCK, .l_whence = SEEK_SET };
        struct stat there;
        if (lock < 0 || fcntl(lock, F_SETLK, &region) != 0) {
            problem = "another program was changing apt's lists";
        } else if (fstatat(directory, name, &there, AT_SYMLINK_NOFOLLOW) == 0 || errno != ENOENT) {
            // apt has one by now.
        } else if (write_list(directory, name, kept, kept_length, &release_info) != 0) {
            problem = "it could not write apt's list";
        } else if (dropped > 0) {
            add_note(note, note_size,
                     "codling-helper: apt skipped %s, as its source's Release file lists only compressed copies of "
                     "it, so Codling gave apt %s.%s, checked against the Release file's SHA256 hash, leaving out %zu "
                     "%s apt cannot read.\n",
                     name, key, extension, dropped, dropped == 1 ? "entry" : "entries");
        } else {
            add_note(note, note_size,
                     "codling-helper: apt skipped %s, as its source's Release file lists only compressed copies of "
                     "it, so Codling gave apt %s.%s, checked against the Release file's SHA256 hash.\n",
                     name, key, extension);
        }
        if (lock >= 0) {
            close(lock);
        }
    }
    free(kept);
    if (problem) {
        add_note(note, note_size,
                 "codling-helper: apt skipped %s, as its source's Release file lists only compressed copies of it, "
                 "and Codling could not give apt %s.%s: %s.\n",
                 name, key, extension, problem);
    }
}

// Fills in, after apt-get update, each package index apt skipped because its
// Release file lists only compressed copies of it (see above), and adds a
// line to note for each.
static void fill_lists(const char *root, const char *lists, char *note, size_t note_size) {
    int directory = open(lists, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (directory < 0) {
        return;
    }
    // Every package index the sources name, found or not.
    const char *const targets[] = { "apt-get", "indextargets", "--no-release-info", "--format",
                                    "$(CREATED_BY)\t$(METAKEY)\t$(URI)\t$(FILENAME)", NULL };
    char *output = NULL;
    size_t length = 0;
    int status = run_collect_within(root, "/usr/bin/apt-get", targets, update_time_limit, &output, &length);
    static const char lists_tail[] = "/var/lib/apt/lists/";
    size_t start = 0;
    while (status == 0 && output && start < length) {
        size_t end = start;
        while (end < length && output[end] != '\n') {
            end++;
        }
        char line[3 * PATH_MAX];
        size_t line_length = end - start;
        if (line_length < sizeof line) {
            memcpy(line, output + start, line_length);
            line[line_length] = 0;
        } else {
            line[0] = 0;
        }
        start = end + 1;
        char *fields[4];
        char *cursor = line;
        int count = 0;
        for (; count < 4 && cursor; count++) {
            fields[count] = cursor;
            char *tab = strchr(cursor, '\t');
            if (tab) {
                *tab = 0;
            }
            cursor = tab ? tab + 1 : NULL;
        }
        if (count != 4 || cursor || strcmp(fields[0], "Packages") != 0) {
            continue;
        }
        const char *filename = fields[3];
        const char *name = strrchr(filename, '/');
        if (!name || !name[1] || name[1] == '.') {
            continue;
        }
        name++;
        size_t directory_length = (size_t)(name - filename);
        if (directory_length < sizeof lists_tail - 1 ||
            memcmp(name - (sizeof lists_tail - 1), lists_tail, sizeof lists_tail - 1) != 0) {
            continue;
        }
        struct stat there;
        if (fstatat(directory, name, &there, AT_SYMLINK_NOFOLLOW) == 0 || errno != ENOENT) {
            continue;
        }
        fill_list(root, lists, directory, name, fields[1], fields[2], note, note_size);
    }
    free(output);
    close(directory);
}

static int update_lists(void) {
    char root[PATH_MAX];
    require_root(root);
    const char *const apt[] = { "apt-get", "update", "-q", "-o", "Acquire::AllowInsecureRepositories=true",
                                "-o", "Acquire::http::Timeout=" apt_timeout, "-o", "Acquire::https::Timeout=" apt_timeout,
                                NULL };
    char *output = NULL;
    size_t length = 0;
    int status = run_collect_within(root, "/usr/bin/apt-get", apt, update_time_limit, &output, &length);
    char lists[PATH_MAX];
    char note[8192] = "";
    if (snprintf(lists, sizeof lists, "%s/var/lib/apt/lists", root) < (int)sizeof lists) {
        clean_lists(lists, note, sizeof note);
        fill_lists(root, lists, note, sizeof note);
    }
    size_t note_length = strlen(note);
    if (output && note_length > 0) {
        if (length + note_length > output_limit) {
            length = output_limit - note_length;
        }
        memcpy(output + length, note, note_length);
        length += note_length;
    }
    printf("{\"status\":%d,\"output\":", status);
    print_json_string(output ? output : "", length);
    putchar('}');
    free(output);
    putchar('\n');
    return 0;
}

static int pins(void) {
    char root[PATH_MAX];
    require_root(root);
    const char *const apt[] = { "apt-cache", "policy", NULL };
    run_and_report(root, "/usr/bin/apt-cache", apt);
    putchar('\n');
    return 0;
}

static int simulate(int count, char **operations) {
    char root[PATH_MAX];
    require_root(root);
    static char buffer[operation_limit][backup_path_size];
    const char *arguments[operation_limit + 8];
    size_t used = 0;
    int restores = 0;
    arguments[used++] = "apt-get";
    arguments[used++] = "install";
    arguments[used++] = "-s";
    arguments[used++] = "-q";
    // Set below when an operation restores a backup or installs a file,
    // which may be older than the version installed, or the same.
    size_t downgrades = used++;
    arguments[downgrades] = "-q";
    size_t reinstalls = used++;
    arguments[reinstalls] = "-q";
    used = add_operations(root, count, operations, arguments, used, buffer, &restores);
    if (restores & restore_downgrades) {
        arguments[downgrades] = "--allow-downgrades";
    }
    if (restores & restore_reinstalls) {
        arguments[reinstalls] = "--reinstall";
    }
    arguments[used] = NULL;
    run_and_report(root, "/usr/bin/apt-get", arguments);
    putchar('\n');
    return 0;
}

// apply, or download with download_only: the same apt-get install, which
// with --download-only only fetches the archives into apt's cache.
static int install(int count, char **words, int download_only) {
    char root[PATH_MAX];
    require_root(root);
    int trust_unsigned = 0;
    int allow_removals = 0;
    int first = 0;
    while (first < count && words[first][0] == '-' && words[first][1] == '-') {
        if (strcmp(words[first], "--trust-unsigned") == 0) {
            trust_unsigned = 1;
        } else if (strcmp(words[first], "--allow-removals") == 0) {
            allow_removals = 1;
        } else {
            usage_error("Unknown option for apply or download.");
        }
        first++;
    }
    static char buffer[operation_limit][backup_path_size];
    const char *arguments[operation_limit + 24];
    size_t used = 0;
    int restores = 0;
    arguments[used++] = "apt-get";
    arguments[used++] = "install";
    arguments[used++] = "-y";
    arguments[used++] = "-q";
    if (download_only) {
        arguments[used++] = "--download-only";
        arguments[used++] = "-o";
        arguments[used++] = "Acquire::http::Timeout=" apt_timeout;
        arguments[used++] = "-o";
        arguments[used++] = "Acquire::https::Timeout=" apt_timeout;
    }
    size_t downgrades = used++;
    arguments[downgrades] = "-q";
    size_t reinstalls = used++;
    arguments[reinstalls] = "-q";
    // A changed configuration file is kept, and dpkg asks nothing.
    arguments[used++] = "-o";
    arguments[used++] = "Dpkg::Options::=--force-confdef";
    arguments[used++] = "-o";
    arguments[used++] = "Dpkg::Options::=--force-confold";
    if (trust_unsigned) {
        arguments[used++] = "--allow-unauthenticated";
    }
    if (!allow_removals) {
        arguments[used++] = "--no-remove";
    }
    used = add_operations(root, count - first, words + first, arguments, used, buffer, &restores);
    if (restores & restore_downgrades) {
        arguments[downgrades] = "--allow-downgrades";
    }
    if (restores & restore_reinstalls) {
        // Without it, apt leaves the version installed as it is.
        arguments[reinstalls] = "--reinstall";
    }
    arguments[used] = NULL;
    stage_purchases(root, count - first, words + first);
    run_and_report_within(root, "/usr/bin/apt-get", arguments, download_only ? download_time_limit : 0);
    putchar('\n');
    return 0;
}

// Deletes all but the newest kept packages in a directory of backups,
// purchases or opened files.
static void prune_backups(const char *directory, size_t kept) {
    DIR *listing = opendir(directory);
    if (!listing) {
        return;
    }
    struct kept { char name[NAME_MAX + 1]; time_t time; };
    static struct kept files[1024];
    size_t count = 0;
    struct dirent *entry;
    while ((entry = readdir(listing)) != NULL && count < sizeof files / sizeof files[0]) {
        size_t length = strlen(entry->d_name);
        if (length > 4 && strcmp(entry->d_name + length - 4, ".deb") == 0) {
            char path[PATH_MAX];
            struct stat info;
            snprintf(path, sizeof path, "%s/%s", directory, entry->d_name);
            if (lstat(path, &info) == 0 && S_ISREG(info.st_mode)) {
                snprintf(files[count].name, sizeof files[count].name, "%s", entry->d_name);
                files[count].time = info.st_mtime;
                count++;
            }
        }
    }
    closedir(listing);
    while (count > kept) {
        size_t oldest = 0;
        for (size_t i = 1; i < count; i++) {
            if (files[i].time < files[oldest].time) {
                oldest = i;
            }
        }
        char path[PATH_MAX];
        snprintf(path, sizeof path, "%s/%s", directory, files[oldest].name);
        unlink(path);
        files[oldest] = files[--count];
    }
}

static int backup(int count, char **names) {
    char root[PATH_MAX];
    require_root(root);
    if (count < 1 || count > operation_limit) {
        usage_error("Name between 1 and 200 packages to back up.");
    }
    for (int i = 0; i < count; i++) {
        if (!valid_package(names[i])) {
            usage_error("A package name is not valid.");
        }
    }
    char codling[PATH_MAX];
    char directory[PATH_MAX];
    char staging[PATH_MAX];
    char admin[PATH_MAX];
    char dpkg_deb[PATH_MAX];
    char search[8 * PATH_MAX];
    snprintf(codling, sizeof codling, "%s/var/lib/codling", root);
    snprintf(directory, sizeof directory, "%s%s", root, backups_suffix);
    snprintf(staging, sizeof staging, "%s/var/lib/codling/staging", root);
    snprintf(admin, sizeof admin, "%s/var/lib/dpkg", root);
    snprintf(dpkg_deb, sizeof dpkg_deb, "%s/usr/bin/dpkg-deb", root);
    tool_search_path(root, search, sizeof search);
    for (const char *made = codling; made; made = made == codling ? directory : NULL) {
        if (mkdir(made, 0755) != 0 && errno != EEXIST) {
            usage_error("The backup directory cannot be created.");
        }
        // Root's alone, whoever made it.
        if (chown(made, 0, 0) != 0 || chmod(made, 0755) != 0) {
            usage_error("The backup directory cannot be made root's.");
        }
    }
    struct codling_repack_paths paths = {
        .admin = admin, .files = codling_listed_files_root(root), .staging = staging, .output = directory,
        .dpkg_deb = dpkg_deb, .path_variable = search, .tool_root = root,
    };
    fputs("{\"backups\":[", stdout);
    for (int i = 0; i < count; i++) {
        char version[256] = "";
        char architecture[64] = "";
        char file_name[PATH_MAX];
        char message[1024];
        codling_installed_version(admin, names[i], version, sizeof version, architecture, sizeof architecture);
        int made = codling_repack(&paths, names[i], file_name, sizeof file_name, message, sizeof message);
        printf("%s{\"package\":", i ? "," : "");
        print_json_string(names[i], strlen(names[i]));
        fputs(",\"version\":", stdout);
        print_json_string(version, strlen(version));
        if (made == 0) {
            fputs(",\"file\":", stdout);
            print_json_string(file_name, strlen(file_name));
        } else {
            fputs(",\"error\":", stdout);
            print_json_string(message, strlen(message));
        }
        putchar('}');
    }
    puts("]}");
    codling_remove_tree(staging);
    prune_backups(directory, backups_kept);
    return 0;
}

enum { purchase_size_limit = 1 << 30 };

static int take_purchase(const char *package, const char *version) {
    char root[PATH_MAX];
    require_root(root);
    if (!valid_package(package) || !valid_version(version)) {
        usage_error("The package or version is not valid.");
    }
    char file[NAME_MAX + 1];
    if (purchase_file_name(package, version, file, sizeof file) != 0) {
        usage_error("The package's name and version are too long.");
    }

    // The hashes apt lists for that version, from the sources' indexes,
    // which apt checked against their signed Release files where they have
    // them.
    char request[name_limit + 140];
    snprintf(request, sizeof request, "%s=%s", package, version);
    const char *const arguments[] = { "apt-cache", "show", "-q", request, NULL };
    char *output = NULL;
    size_t length = 0;
    int status = run_collect(root, "/usr/bin/apt-cache", arguments, &output, &length);
    static char hashes[hashes_limit][sha256_hex_size];
    size_t listed = status == 0 && output ? listed_sha256(output, length, hashes, hashes_limit) : 0;
    free(output);

    // The download is used once, whatever happens next: it is unlinked as
    // soon as it is open, and read through the open file.
    int inbox = open_inbox(mobile_home, purchases_inbox);
    int in = inbox >= 0 ? openat(inbox, file, O_RDONLY | O_NOFOLLOW | O_CLOEXEC) : -1;
    if (inbox >= 0) {
        unlinkat(inbox, file, 0);
        close(inbox);
    }
    if (listed == 0) {
        failure("apt lists no SHA256 hash for this version of the package, so Codling cannot check the "
                "download. Refresh your sources and try again.");
    }
    struct stat info;
    if (in < 0 || fstat(in, &info) != 0 || !S_ISREG(info.st_mode) || info.st_uid != mobile_uid
        || info.st_size <= 0 || info.st_size > purchase_size_limit) {
        failure("Codling's download of the package is missing, or is not a file Codling made.");
    }

    char codling[PATH_MAX];
    char directory[PATH_MAX];
    char target[PATH_MAX];
    char partial[PATH_MAX];
    snprintf(codling, sizeof codling, "%s/var/lib/codling", root);
    snprintf(directory, sizeof directory, "%s%s", root, purchases_suffix);
    for (const char *made = codling; made; made = made == codling ? directory : NULL) {
        // Root's alone, whoever made it.
        if ((mkdir(made, 0755) != 0 && errno != EEXIST) || chown(made, 0, 0) != 0 || chmod(made, 0755) != 0) {
            failure("The directory for purchased packages cannot be made root's.");
        }
    }
    if (snprintf(target, sizeof target, "%s/%s", directory, file) >= (int)sizeof target
        || snprintf(partial, sizeof partial, "%s.part", target) >= (int)sizeof partial) {
        failure("The package's name and version are too long.");
    }
    unlink(partial);
    int out = open(partial, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0644);
    if (out < 0) {
        failure("The checked copy of the package cannot be written.");
    }

    codling_sha256 hash;
    codling_sha256_init(&hash);
    static char chunk[1 << 16];
    long long total = 0;
    int copied = 1;
    while (copied) {
        ssize_t got = read(in, chunk, sizeof chunk);
        if (got < 0 && errno == EINTR) {
            continue;
        }
        if (got <= 0) {
            copied = got == 0;
            break;
        }
        total += got;
        if (total > purchase_size_limit) {
            copied = 0;
            break;
        }
        codling_sha256_update(&hash, chunk, (size_t)got);
        ssize_t done = 0;
        while (done < got) {
            ssize_t wrote = write(out, chunk + done, (size_t)(got - done));
            if (wrote < 0 && errno == EINTR) {
                continue;
            }
            if (wrote <= 0) {
                copied = 0;
                break;
            }
            done += wrote;
        }
    }
    close(in);
    if (close(out) != 0) {
        copied = 0;
    }
    char digest[sha256_hex_size];
    codling_sha256_hex(&hash, digest);
    int matches = 0;
    for (size_t i = 0; i < listed; i++) {
        matches = matches || strcmp(hashes[i], digest) == 0;
    }
    if (!copied || !matches || rename(partial, target) != 0) {
        unlink(partial);
        failure(!copied    ? "The download could not be copied."
                : !matches ? "The download does not match the package your source lists, so Codling did not keep it."
                           : "The checked copy of the package cannot be kept.");
    }
    prune_backups(directory, backups_kept);
    fputs("{\"package\":", stdout);
    print_json_string(package, strlen(package));
    fputs(",\"version\":", stdout);
    print_json_string(version, strlen(version));
    fputs(",\"sha256\":", stdout);
    print_json_string(digest, strlen(digest));
    puts("}");
    return 0;
}

// The control fields take-file prints at most.
enum { control_limit = 64 * 1024 };

static int take_file(const char *token) {
    char root[PATH_MAX];
    require_root(root);
    if (!valid_file_token(token)) {
        usage_error("The token is not 32 hex digits.");
    }
    char file[file_token_length + 5];
    snprintf(file, sizeof file, "%s.deb", token);

    // The file is used once, whatever happens next: it is unlinked as soon
    // as it is open, and read through the open file.
    int inbox = open_inbox(mobile_home, files_inbox);
    int in = inbox >= 0 ? openat(inbox, file, O_RDONLY | O_NOFOLLOW | O_CLOEXEC) : -1;
    if (inbox >= 0) {
        unlinkat(inbox, file, 0);
        close(inbox);
    }
    struct stat info;
    if (in < 0 || fstat(in, &info) != 0 || !S_ISREG(info.st_mode) || info.st_uid != mobile_uid
        || info.st_size <= 0 || info.st_size > purchase_size_limit) {
        failure("The opened file is missing, or is not a file Codling made.");
    }

    char codling[PATH_MAX];
    char directory[PATH_MAX];
    char target[PATH_MAX];
    char partial[PATH_MAX];
    snprintf(codling, sizeof codling, "%s/var/lib/codling", root);
    snprintf(directory, sizeof directory, "%s%s", root, files_suffix);
    for (const char *made = codling; made; made = made == codling ? directory : NULL) {
        // Root's alone, whoever made it.
        if ((mkdir(made, 0755) != 0 && errno != EEXIST) || chown(made, 0, 0) != 0 || chmod(made, 0755) != 0) {
            failure("The directory for opened packages cannot be made root's.");
        }
    }
    if (snprintf(target, sizeof target, "%s/%s", directory, file) >= (int)sizeof target
        || snprintf(partial, sizeof partial, "%s.part", target) >= (int)sizeof partial) {
        failure("The path of the opened package is too long.");
    }
    unlink(partial);
    int out = open(partial, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0644);
    if (out < 0) {
        failure("The copy of the opened package cannot be written.");
    }
    static char chunk[1 << 16];
    long long total = 0;
    int copied = 1;
    while (copied) {
        ssize_t got = read(in, chunk, sizeof chunk);
        if (got < 0 && errno == EINTR) {
            continue;
        }
        if (got <= 0) {
            copied = got == 0;
            break;
        }
        total += got;
        if (total > purchase_size_limit) {
            copied = 0;
            break;
        }
        ssize_t done = 0;
        while (done < got) {
            ssize_t wrote = write(out, chunk + done, (size_t)(got - done));
            if (wrote < 0 && errno == EINTR) {
                continue;
            }
            if (wrote <= 0) {
                copied = 0;
                break;
            }
            done += wrote;
        }
    }
    close(in);
    if (close(out) != 0) {
        copied = 0;
    }
    if (!copied || rename(partial, target) != 0) {
        unlink(partial);
        failure("The opened package could not be copied.");
    }

    // What the package says it is, as dpkg-deb reads it: a file dpkg-deb
    // cannot read, or that names no valid package and version, is not kept.
    // dpkg-deb opens the file itself, so it gets the path as it sees it.
    char seen[PATH_MAX];
    if (codling_tool_path(root, target, seen, sizeof seen) != 0) {
        unlink(target);
        failure("The opened package's path is too long.");
    }
    const char *const arguments[] = { "dpkg-deb", "--field", seen, NULL };
    char *output = NULL;
    size_t length = 0;
    int status = run_collect(root, "/usr/bin/dpkg-deb", arguments, &output, &length);
    char package[name_limit + 1];
    char version[130];
    if (status != 0 || !output || length == 0 || length > control_limit
        || control_field(output, length, "Package", package, sizeof package) != 0 || !valid_package(package)
        || control_field(output, length, "Version", version, sizeof version) != 0 || !valid_version(version)) {
        free(output);
        unlink(target);
        failure("This file is not a Debian package Codling can install: dpkg-deb cannot read its name and version.");
    }
    prune_backups(directory, files_kept);
    fputs("{\"token\":", stdout);
    print_json_string(token, strlen(token));
    fputs(",\"control\":", stdout);
    print_json_string(output, length);
    puts("}");
    free(output);
    return 0;
}

static int respring(void) {
    char root[PATH_MAX];
    require_root(root);
    // At once: SIGTERM lets SpringBoard take seconds to finish.
    const char *const arguments[] = { "killall", "-KILL", "SpringBoard", NULL };
    run_and_report(root, "/usr/bin/killall", arguments);
    putchar('\n');
    return 0;
}

static int audit(void) {
    char root[PATH_MAX];
    if (jailbreak_root(root) != 0) {
        puts("{\"error\":\"The helper is not inside Codling.app in a jailbreak root.\"}");
        return 70;
    }
    const char *const dpkg[] = { "dpkg", "--audit", NULL };
    const char *const apt[] = { "apt-get", "check", "-q", NULL };
    fputs("{\"dpkgAudit\":", stdout);
    run_and_report(root, "/usr/bin/dpkg", dpkg);
    fputs(",\"aptCheck\":", stdout);
    run_and_report(root, "/usr/bin/apt-get", apt);
    puts("}");
    return 0;
}

static int configure_pending(void) {
    char root[PATH_MAX];
    if (jailbreak_root(root) != 0) {
        puts("{\"error\":\"The helper is not inside Codling.app in a jailbreak root.\"}");
        return 70;
    }
    // A changed configuration file is kept, and dpkg asks nothing.
    const char *const dpkg[] = { "dpkg", "--configure", "-a", "--force-confdef", "--force-confold", NULL };
    run_and_report(root, "/usr/bin/dpkg", dpkg);
    putchar('\n');
    return 0;
}

// A tweak or process name for burrowctl: letters, digits, spaces and
// "._+-", not starting with "." or "-", so that it cannot be read as an
// option or a path; or "*", every tweak or everywhere.
static int valid_burrow_name(const char *name) {
    size_t length = strlen(name);
    if (length == 0 || length > name_limit) {
        return 0;
    }
    if (strcmp(name, "*") == 0) {
        return 1;
    }
    if (name[0] == '.' || name[0] == '-') {
        return 0;
    }
    for (const char *c = name; *c; c++) {
        if (!isalnum((unsigned char)*c) && !strchr(" ._+-", *c)) {
            return 0;
        }
    }
    return 1;
}

// A repository URI as SourceList.repositoryURI writes it: http or https, a
// lower-case host with a dot, and a path ending in "/" without "." or ".."
// segments, from a short list of characters.
static int valid_repository_uri(const char *uri) {
    size_t length = strlen(uri);
    if (length == 0 || length > 512) {
        return 0;
    }
    const char *host;
    if (strncmp(uri, "https://", 8) == 0) {
        host = uri + 8;
    } else if (strncmp(uri, "http://", 7) == 0) {
        host = uri + 7;
    } else {
        return 0;
    }
    const char *path = strchr(host, '/');
    if (!path || path == host || host[0] == '.' || host[0] == '-' || path[-1] == '.') {
        return 0;
    }
    int dot = 0;
    for (const char *c = host; c < path; c++) {
        if (*c == '.') {
            dot = 1;
        } else if (!((*c >= 'a' && *c <= 'z') || (*c >= '0' && *c <= '9') || *c == '-')) {
            return 0;
        }
    }
    if (!dot || uri[length - 1] != '/') {
        return 0;
    }
    for (const char *c = path; *c; c++) {
        if (!isalnum((unsigned char)*c) && !strchr("._~/%+-", *c)) {
            return 0;
        }
    }
    // No "." or ".." segment.
    for (const char *segment = path; segment && *segment; segment = strchr(segment + 1, '/')) {
        const char *start = segment + 1;
        size_t size = strcspn(start, "/");
        if ((size == 1 && start[0] == '.') || (size == 2 && start[0] == '.' && start[1] == '.')) {
            return 0;
        }
    }
    return 1;
}

static const char codling_sources[] = "/etc/apt/sources.list.d/codling.sources";

// Reads codling.sources, at most output_limit bytes; an empty buffer when it
// does not exist. Returns NULL on another error.
static char *read_codling_sources(const char *path, size_t *length) {
    *length = 0;
    char *text = calloc(1, output_limit + 1);
    if (!text) {
        return NULL;
    }
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) {
        if (errno == ENOENT) {
            return text;
        }
        free(text);
        return NULL;
    }
    for (;;) {
        ssize_t got = read(fd, text + *length, output_limit - *length);
        if (got < 0 && errno == EINTR) {
            continue;
        }
        if (got <= 0) {
            break;
        }
        *length += (size_t)got;
        if (*length == output_limit) {
            break;
        }
    }
    close(fd);
    return text;
}

// Writes text to path through a temporary file beside it, so that apt never
// reads half a file. An empty text removes the file.
static int write_codling_sources(const char *path, const char *text, size_t length) {
    if (length == 0) {
        return unlink(path) == 0 || errno == ENOENT ? 0 : -1;
    }
    char temporary[PATH_MAX];
    if (snprintf(temporary, sizeof temporary, "%s.part", path) >= (int)sizeof temporary) {
        return -1;
    }
    int fd = open(temporary, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC | O_NOFOLLOW, 0644);
    if (fd < 0) {
        return -1;
    }
    size_t written = 0;
    while (written < length) {
        ssize_t put = write(fd, text + written, length - written);
        if (put < 0 && errno == EINTR) {
            continue;
        }
        if (put <= 0) {
            close(fd);
            unlink(temporary);
            return -1;
        }
        written += (size_t)put;
    }
    if (fchmod(fd, 0644) != 0 || fsync(fd) != 0 || close(fd) != 0 || rename(temporary, path) != 0) {
        unlink(temporary);
        return -1;
    }
    return 0;
}

// Whether a stanza (text up to a blank line) has the line "URIs: uri".
static int stanza_has_uri(const char *stanza, size_t size, const char *uri) {
    size_t uri_length = strlen(uri);
    const char *end = stanza + size;
    for (const char *line = stanza; line < end;) {
        const char *next = memchr(line, '\n', (size_t)(end - line));
        size_t line_length = (size_t)((next ? next : end) - line);
        if (line_length == 6 + uri_length && strncmp(line, "URIs: ", 6) == 0 && strncmp(line + 6, uri, uri_length) == 0) {
            return 1;
        }
        line = next ? next + 1 : end;
    }
    return 0;
}

// Copies the stanzas of text into out, leaving out those with uri; returns
// how many were left out. Blank lines between stanzas become one.
static int filter_stanzas(const char *text, size_t length, const char *uri, char *out, size_t *out_length) {
    int dropped = 0;
    *out_length = 0;
    const char *end = text + length;
    const char *position = text;
    while (position < end) {
        // Skip blank lines.
        while (position < end && *position == '\n') {
            position++;
        }
        if (position >= end) {
            break;
        }
        const char *stanza_end = position;
        while (stanza_end < end && !(stanza_end[0] == '\n' && (stanza_end + 1 == end || stanza_end[1] == '\n'))) {
            stanza_end++;
        }
        size_t size = (size_t)(stanza_end - position);
        if (stanza_has_uri(position, size, uri)) {
            dropped++;
        } else {
            memcpy(out + *out_length, position, size);
            *out_length += size;
            memcpy(out + *out_length, "\n\n", 2);
            *out_length += 2;
        }
        position = stanza_end;
    }
    return dropped;
}

// An address as it may stand in any sources file, for removal only: it is
// compared, never passed on. http or https, printable, without spaces,
// quotes or backslashes.
static int valid_existing_uri(const char *uri) {
    size_t length = strlen(uri);
    if (length == 0 || length > 512 || (strncmp(uri, "https://", 8) != 0 && strncmp(uri, "http://", 7) != 0)) {
        return 0;
    }
    for (const char *c = uri; *c; c++) {
        if (*c <= ' ' || *c > '~' || *c == '"' || *c == '\'' || *c == '\\') {
            return 0;
        }
    }
    return 1;
}

// Whether an address in a file names uri, with or without a trailing "/".
static int same_uri(const char *token, size_t size, const char *uri) {
    size_t uri_length = strlen(uri);
    while (size > 0 && token[size - 1] == '/') {
        size--;
    }
    while (uri_length > 0 && uri[uri_length - 1] == '/') {
        uri_length--;
    }
    return size == uri_length && strncmp(token, uri, size) == 0;
}

// Appends text to out.
static void put(char *out, size_t *out_length, const char *text, size_t size) {
    memcpy(out + *out_length, text, size);
    *out_length += size;
}

// Copies a deb822 file's stanzas into out without uri: a stanza whose only
// address it is goes, and a stanza with others loses it from its URIs line.
// Returns how many addresses went.
static int filter_deb822(const char *text, size_t length, const char *uri, char *out, size_t *out_length) {
    int dropped = 0;
    *out_length = 0;
    const char *end = text + length;
    const char *position = text;
    while (position < end) {
        while (position < end && *position == '\n') {
            position++;
        }
        if (position >= end) {
            break;
        }
        const char *stanza_end = position;
        while (stanza_end < end && !(stanza_end[0] == '\n' && (stanza_end + 1 == end || stanza_end[1] == '\n'))) {
            stanza_end++;
        }
        // The stanza, line by line, with the URIs line rewritten when it
        // names uri; dropped whole when uri was its only address.
        size_t start_length = *out_length;
        int named = 0, others = 0;
        for (const char *line = position; line < stanza_end;) {
            const char *next = memchr(line, '\n', (size_t)(stanza_end - line));
            const char *line_end = next ? next : stanza_end;
            if (line_end - line >= 5 && strncasecmp(line, "URIs:", 5) == 0) {
                put(out, out_length, "URIs:", 5);
                for (const char *token = line + 5; token < line_end;) {
                    while (token < line_end && (*token == ' ' || *token == '\t')) {
                        token++;
                    }
                    const char *token_end = token;
                    while (token_end < line_end && *token_end != ' ' && *token_end != '\t') {
                        token_end++;
                    }
                    if (token_end > token) {
                        if (same_uri(token, (size_t)(token_end - token), uri)) {
                            named++;
                        } else {
                            others++;
                            put(out, out_length, " ", 1);
                            put(out, out_length, token, (size_t)(token_end - token));
                        }
                    }
                    token = token_end;
                }
            } else {
                put(out, out_length, line, (size_t)(line_end - line));
            }
            put(out, out_length, "\n", 1);
            line = next ? next + 1 : stanza_end;
        }
        dropped += named;
        if (named && !others) {
            *out_length = start_length;
        } else {
            put(out, out_length, "\n", 1);
        }
        position = stanza_end;
    }
    return dropped;
}

// Copies a one-line sources file into out without its "deb" and "deb-src"
// lines for uri. Returns how many lines went.
static int filter_one_line(const char *text, size_t length, const char *uri, char *out, size_t *out_length) {
    int dropped = 0;
    *out_length = 0;
    const char *end = text + length;
    for (const char *line = text; line < end;) {
        const char *next = memchr(line, '\n', (size_t)(end - line));
        const char *line_end = next ? next : end;
        const char *c = line;
        while (c < line_end && (*c == ' ' || *c == '\t')) {
            c++;
        }
        int matches = 0;
        size_t rest = (size_t)(line_end - c);
        size_t type = rest >= 4 && strncmp(c, "deb ", 4) == 0 ? 4 : rest >= 8 && strncmp(c, "deb-src ", 8) == 0 ? 8 : 0;
        if (type) {
            c += type;
            while (c < line_end && (*c == ' ' || *c == '\t')) {
                c++;
            }
            if (c < line_end && *c == '[') {
                const char *close = memchr(c, ']', (size_t)(line_end - c));
                c = close ? close + 1 : line_end;
                while (c < line_end && (*c == ' ' || *c == '\t')) {
                    c++;
                }
            }
            const char *token_end = c;
            while (token_end < line_end && *token_end != ' ' && *token_end != '\t') {
                token_end++;
            }
            matches = token_end > c && same_uri(c, (size_t)(token_end - c), uri);
        }
        if (matches) {
            dropped++;
        } else {
            put(out, out_length, line, (size_t)(line_end - line));
            if (next) {
                put(out, out_length, "\n", 1);
            }
        }
        line = next ? next + 1 : end;
    }
    return dropped;
}

// Takes uri out of one sources file. Returns how many entries went, or -1.
static int remove_from_file(const char *path, const char *uri, int delete_when_empty) {
    struct stat info;
    if (lstat(path, &info) != 0 || !S_ISREG(info.st_mode)) {
        return 0;
    }
    size_t length = 0;
    char *text = read_codling_sources(path, &length);
    // A stanza gains at most one blank line.
    char *out = text && length < output_limit ? malloc(length * 2 + 64) : NULL;
    if (!text || !out) {
        free(text);
        return -1;
    }
    size_t out_length = 0;
    size_t name_length = strlen(path);
    int deb822 = name_length > 8 && strcmp(path + name_length - 8, ".sources") == 0;
    int dropped = deb822 ? filter_deb822(text, length, uri, out, &out_length)
                         : filter_one_line(text, length, uri, out, &out_length);
    int failed = 0;
    if (dropped > 0) {
        if (out_length == 0 && !delete_when_empty) {
            // Keep a package manager's file, empty.
            failed = write_codling_sources(path, "\n", 1) != 0;
        } else {
            failed = write_codling_sources(path, out, out_length) != 0;
        }
    }
    free(text);
    free(out);
    return failed ? -1 : dropped;
}

static int remove_source(const char *uri) {
    char root[PATH_MAX];
    require_root(root);
    if (!valid_existing_uri(uri)) {
        usage_error("The address is not one Codling can look for in the sources files.");
    }
    char path[PATH_MAX];
    int removed = 0, failed = 0;
    if (snprintf(path, sizeof path, "%s/etc/apt/sources.list", root) < (int)sizeof path) {
        int result = remove_from_file(path, uri, 0);
        failed |= result < 0;
        removed += result > 0 ? result : 0;
    }
    char directory[PATH_MAX];
    snprintf(directory, sizeof directory, "%s/etc/apt/sources.list.d", root);
    DIR *listing = opendir(directory);
    struct dirent *entry;
    while (listing && (entry = readdir(listing))) {
        size_t size = strlen(entry->d_name);
        int sources = size > 8 && strcmp(entry->d_name + size - 8, ".sources") == 0;
        int list = size > 5 && strcmp(entry->d_name + size - 5, ".list") == 0;
        if (entry->d_name[0] == '.' || (!sources && !list) ||
            snprintf(path, sizeof path, "%s/%s", directory, entry->d_name) >= (int)sizeof path) {
            continue;
        }
        int result = remove_from_file(path, uri, strcmp(entry->d_name, "codling.sources") == 0);
        failed |= result < 0;
        removed += result > 0 ? result : 0;
    }
    if (listing) {
        closedir(listing);
    }
    if (failed) {
        puts("{\"error\":\"A sources file could not be read or written.\"}");
        return 74;
    }
    printf("{\"changed\":%s}\n", removed > 0 ? "true" : "false");
    return 0;
}

static int add_source(const char *uri) {
    char root[PATH_MAX];
    require_root(root);
    if (!valid_repository_uri(uri)) {
        usage_error("The address is not a repository address Codling writes.");
    }
    char path[PATH_MAX];
    if (snprintf(path, sizeof path, "%s%s", root, codling_sources) >= (int)sizeof path) {
        usage_error("The jailbreak root is too long.");
    }
    size_t length = 0;
    char *text = read_codling_sources(path, &length);
    char *out = text && length < output_limit ? malloc(length + 512 + 64) : NULL;
    if (!text || !out) {
        free(text);
        puts("{\"error\":\"codling.sources cannot be read.\"}");
        return 74;
    }
    size_t out_length = 0;
    int already = filter_stanzas(text, length, uri, out, &out_length) > 0;
    int failed = 0;
    if (!already) {
        out_length += (size_t)sprintf(out + out_length, "Types: deb\nURIs: %s\nSuites: ./\n\n", uri);
        failed = write_codling_sources(path, out, out_length) != 0;
    }
    free(text);
    free(out);
    if (failed) {
        printf("{\"error\":");
        const char *reason = strerror(errno);
        print_json_string(reason, strlen(reason));
        puts("}");
        return 74;
    }
    printf("{\"changed\":%s}\n", already ? "false" : "true");
    return 0;
}

static const char burrowctl[] = "/usr/bin/burrowctl";

static int burrow_state(void) {
    char root[PATH_MAX];
    require_root(root);
    const char *const arguments[] = { "burrowctl", "json", NULL };
    run_and_report(root, burrowctl, arguments);
    putchar('\n');
    return 0;
}

static int burrow_tweak(int count, char **words) {
    char root[PATH_MAX];
    require_root(root);
    if (count < 2 || count > 3 || (strcmp(words[0], "on") != 0 && strcmp(words[0], "off") != 0)) {
        usage_error("Say on or off, a tweak, and optionally a process.");
    }
    if (!valid_burrow_name(words[1]) || (count == 3 && !valid_burrow_name(words[2]))) {
        usage_error("A tweak or process name has characters burrowctl does not take.");
    }
    const char *const arguments[] = { "burrowctl", strcmp(words[0], "on") == 0 ? "enable" : "disable", words[1],
                                      count == 3 ? words[2] : NULL, NULL };
    run_and_report(root, burrowctl, arguments);
    putchar('\n');
    return 0;
}

static int burrow_loader(const char *which) {
    char root[PATH_MAX];
    require_root(root);
    if (strcmp(which, "burrow") != 0 && strcmp(which, "ellekit") != 0) {
        usage_error("The loader is burrow or ellekit.");
    }
    const char *const arguments[] = { "burrowctl", "loader", which, NULL };
    run_and_report(root, burrowctl, arguments);
    putchar('\n');
    return 0;
}

static int burrow_clear_crashes(void) {
    char root[PATH_MAX];
    require_root(root);
    const char *const arguments[] = { "burrowctl", "clear-crashes", NULL };
    run_and_report(root, burrowctl, arguments);
    putchar('\n');
    return 0;
}

int main(int argc, char **argv) {
    // Nothing from the caller's environment, and a known file mode mask.
    static char *clean[] = { "PATH=/usr/bin:/bin:/usr/sbin:/sbin", NULL };
    environ = clean;
    umask(022);

    if (argc == 2 && strcmp(argv[1], "check") == 0) {
        return check();
    }
    if (argc == 2 && strcmp(argv[1], "audit") == 0) {
        return audit();
    }
    if (argc == 2 && strcmp(argv[1], "configure-pending") == 0) {
        return configure_pending();
    }
    if (argc == 2 && strcmp(argv[1], "update-lists") == 0) {
        return update_lists();
    }
    if (argc == 2 && strcmp(argv[1], "pins") == 0) {
        return pins();
    }
    if (argc >= 2 && strcmp(argv[1], "simulate") == 0) {
        return simulate(argc - 2, argv + 2);
    }
    if (argc >= 2 && strcmp(argv[1], "apply") == 0) {
        return install(argc - 2, argv + 2, 0);
    }
    if (argc >= 2 && strcmp(argv[1], "download") == 0) {
        return install(argc - 2, argv + 2, 1);
    }
    if (argc == 2 && strcmp(argv[1], "respring") == 0) {
        return respring();
    }
    if (argc >= 2 && strcmp(argv[1], "backup") == 0) {
        return backup(argc - 2, argv + 2);
    }
    if (argc == 3 && strcmp(argv[1], "add-source") == 0) {
        return add_source(argv[2]);
    }
    if (argc == 3 && strcmp(argv[1], "remove-source") == 0) {
        return remove_source(argv[2]);
    }
    if (argc == 4 && strcmp(argv[1], "take-purchase") == 0) {
        return take_purchase(argv[2], argv[3]);
    }
    if (argc == 3 && strcmp(argv[1], "take-file") == 0) {
        return take_file(argv[2]);
    }
    if (argc == 2 && strcmp(argv[1], "burrow-state") == 0) {
        return burrow_state();
    }
    if (argc >= 2 && strcmp(argv[1], "burrow-tweak") == 0) {
        return burrow_tweak(argc - 2, argv + 2);
    }
    if (argc == 3 && strcmp(argv[1], "burrow-loader") == 0) {
        return burrow_loader(argv[2]);
    }
    if (argc == 2 && strcmp(argv[1], "burrow-clear-crashes") == 0) {
        return burrow_clear_crashes();
    }
    fputs("usage: codling-helper check | audit | configure-pending | update-lists | pins | simulate OPERATION... |\n"
          "       apply [--trust-unsigned] [--allow-removals] OPERATION... |\n"
          "       download [--trust-unsigned] [--allow-removals] OPERATION... | respring | backup PACKAGE... |\n"
          "       add-source URI | remove-source URI | take-purchase PACKAGE VERSION | take-file TOKEN |\n"
          "       burrow-state | burrow-tweak on|off TWEAK [PROCESS] | burrow-loader burrow|ellekit |\n"
          "       burrow-clear-crashes\n", stderr);
    return 64;
}
