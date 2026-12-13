// SPDX-License-Identifier: Apache-2.0
//
// Tests the helper's repairs of apt's lists: readable_index and clean_lists,
// and the parts of fill_lists that need no apt. It includes the helper with
// its main renamed, so that the static functions are in reach.
//
//   lists_driver DIRECTORY     the tests, with DIRECTORY to write in
//   lists_driver clean LISTS   cleans the lists directory LISTS as
//                              update-lists does, and prints the note
//   lists_driver fill LISTS    fills in the indexes apt skipped in LISTS as
//                              update-lists does, with the jailbreak at "/"
//                              and apt reading the configuration in
//                              APT_CONFIG, and prints the note

#include <limits.h>

// apt reads the tests' configuration: the helper itself passes apt no
// environment of its caller.
static char test_apt_config[PATH_MAX + 16] = "APT_CONFIG=/dev/null";
#define codling_test_environment test_apt_config

#define main codling_helper_main
#include "../codling-helper.c"
#undef main

int _NSGetExecutablePath(char *buffer, uint32_t *size) {
    (void)buffer;
    (void)size;
    return -1;
}

static int failures, checks;

static void expect(int condition, const char *what) {
    checks++;
    if (!condition) {
        failures++;
        fprintf(stderr, "not ok: %s\n", what);
    }
}

// Cleans text and checks what is kept and how many entries were left out.
static void expect_index(const char *text, const char *kept, size_t dropped, const char *what) {
    size_t length = strlen(text);
    char *out = malloc(length + 2);
    size_t out_length = 0;
    size_t left_out = readable_index(text, length, out, &out_length);
    int same = out_length == strlen(kept) && memcmp(out, kept, out_length) == 0;
    expect(same && left_out == dropped, what);
    if (!same || left_out != dropped) {
        fprintf(stderr, "  expected %zu left out: [%s]\n  got %zu:             [%.*s]\n", dropped, kept, left_out,
                (int)out_length, out);
    }
    free(out);
}

static void write_file(const char *path, const char *text, mode_t mode) {
    FILE *file = fopen(path, "w");
    fputs(text, file);
    fclose(file);
    chmod(path, mode);
}

static char *read_file(const char *path) {
    static char buffer[4096];
    FILE *file = fopen(path, "r");
    if (!file) {
        return NULL;
    }
    size_t got = fread(buffer, 1, sizeof buffer - 1, file);
    fclose(file);
    buffer[got] = 0;
    return buffer;
}

int main(int argc, char **argv) {
    if (argc == 3 && strcmp(argv[1], "clean") == 0) {
        char note[4096] = "";
        clean_lists(argv[2], note, sizeof note);
        fputs(note, stdout);
        return 0;
    }
    if (argc == 3 && strcmp(argv[1], "fill") == 0) {
        const char *configuration = getenv("APT_CONFIG");
        if (configuration) {
            snprintf(test_apt_config, sizeof test_apt_config, "APT_CONFIG=%s", configuration);
        }
        char note[8192] = "";
        fill_lists("", argv[2], note, sizeof note);
        fputs(note, stdout);
        return 0;
    }
    if (argc != 2) {
        fprintf(stderr, "usage: %s DIRECTORY | clean LISTS | fill LISTS\n", argv[0]);
        return 2;
    }

    // The names apt gives index files in its lists.
    char name[NAME_MAX + 1];
    expect(apt_list_name("Packages", name, sizeof name) == 0 && strcmp(name, "Packages") == 0, "a flat index's name");
    expect(apt_list_name("main/binary-iphoneos-arm64/Packages", name, sizeof name) == 0 &&
               strcmp(name, "main_binary-iphoneos-arm64_Packages") == 0,
           "a component's index");
    expect(apt_list_name("a_b~c d\x7f", name, sizeof name) == 0 && strcmp(name, "a%5fb%7ec%20d%7f") == 0,
           "characters apt encodes");
    expect(apt_list_name("", name, sizeof name) != 0, "no name");
    expect(apt_list_name("Packages", name, 8) != 0, "a name too long for the space");

    // The compressed copy of an index in a Release file, in apt's order.
    int compression = -1;
    char hash[65] = "";
    unsigned long long size = 0;
    static const char release[] =
        "Origin: ichitaso repository\nLabel: ichitaso\nArchitectures: iphoneos-arm iphoneos-arm64\n"
        "MD5Sum:\n d78f13bba9abc9819cbcdb70968ba737 42299 Packages.gz\n 53f1488626fdd14b9c95472f03849bae 36964 "
        "Packages.xz\nSHA256:\n 802c352c55e52c76c6ae366042258718de520dcc626bd9239c42e47cb39df423 42299 Packages.gz\n"
        " 533CC5C34F49312DF2E1CBC685B0D355A79B322AFD744ECEB92CE0794D92AE14 36964 Packages.bz2\n";
    expect(compressed_index(release, strlen(release), "Packages", &compression, hash, &size) == 0 &&
               strcmp(index_compressions[compression], "bz2") == 0 &&
               strcmp(hash, "533cc5c34f49312df2e1cbc685b0d355a79b322afd744eceb92ce0794d92ae14") == 0 && size == 36964,
           "the copy apt prefers, from the SHA256 list only, its hash in lower case");
    static const char only_md5[] = "MD5Sum:\n d78f13bba9abc9819cbcdb70968ba737 42299 Packages.gz\n";
    expect(compressed_index(only_md5, strlen(only_md5), "Packages", &compression, hash, &size) != 0,
           "a copy with no SHA256 hash is not used");
    static const char others[] =
        "SHA256:\n"
        " 802c352c55e52c76c6ae366042258718de520dcc626bd9239c42e47cb39df423 1 Packages.diff/Index\n"
        " 802c352c55e52c76c6ae366042258718de520dcc626bd9239c42e47cb39df423 1 XPackages.gz\n"
        " 802c352c55e52c76c6ae366042258718de520dcc626bd9239c42e47cb39df423 1 Packages.gzip\n"
        " 802c352c55e52c76c6ae366042258718de520dcc626bd9239c42e47cb39df42 1 Packages.gz\n"
        " 802c352c55e52c76c6ae366042258718de520dcc626bd9239c42e47cb39df423 Packages.xz\n";
    expect(compressed_index(others, strlen(others), "Packages", &compression, hash, &size) != 0,
           "other files, a short hash and a missing size are not used");
    static const char components[] =
        "Suite: stable\r\nSHA256:\r\n"
        " 802c352c55e52c76c6ae366042258718de520dcc626bd9239c42e47cb39df423 77 main/binary-iphoneos-arm64/Packages.gz\r\n"
        " 533cc5c34f49312df2e1cbc685b0d355a79b322afd744eceb92ce0794d92ae14 66 main/binary-iphoneos-arm64/Packages.xz \r\n";
    expect(compressed_index(components, strlen(components), "main/binary-iphoneos-arm64/Packages", &compression, hash,
                            &size) == 0 &&
               strcmp(index_compressions[compression], "xz") == 0 && size == 66,
           "a component's index, with carriage returns and a trailing space");
    static const char signed_release[] =
        "-----BEGIN PGP SIGNED MESSAGE-----\nHash: SHA512\n\nSHA256:\n"
        " 802c352c55e52c76c6ae366042258718de520dcc626bd9239c42e47cb39df423 42299 Packages.gz\n"
        "-----BEGIN PGP SIGNATURE-----\n\n"
        " 533cc5c34f49312df2e1cbc685b0d355a79b322afd744eceb92ce0794d92ae14 36964 Packages.xz\n"
        "-----END PGP SIGNATURE-----\n";
    expect(compressed_index(signed_release, strlen(signed_release), "Packages", &compression, hash, &size) == 0 &&
               strcmp(index_compressions[compression], "gz") == 0 && size == 42299,
           "nothing after an InRelease file's signature counts");

    // Readable indexes, whatever their line ends and empty lines, are
    // kept as they are, each entry followed by one empty line.
    expect_index("Package: a\nVersion: 1\n\nPackage: b\nVersion: 2\n", "Package: a\nVersion: 1\n\nPackage: b\nVersion: 2\n\n",
                 0, "a readable index");
    expect_index("package: a\nDescription: x\n more\n .\n end\n\n\n", "package: a\nDescription: x\n more\n .\n end\n\n", 0,
                 "a field name in lower case, and continuation lines");
    expect_index("Package: a\r\nVersion: 1\r\n\r\nPackage: b\r\n", "Package: a\r\nVersion: 1\r\n\nPackage: b\r\n\n", 0,
                 "carriage returns");
    expect_index("\n\nPackage: a", "Package: a\n\n", 0, "empty lines first, and no line feed last");
    expect_index("", "", 0, "an empty index");

    // The entry that stopped apt on the iPhone 14 Pro Max: an empty line in
    // the middle of a package.
    expect_index("Package: a\nVersion: 1\nDescription: First\n\nDepiction: https://example.com/a\nName: A\n\n"
                 "Package: b\nVersion: 2\n",
                 "Package: a\nVersion: 1\nDescription: First\n\nPackage: b\nVersion: 2\n\n", 1,
                 "an entry with no Package field");
    expect_index("Package:\nVersion: 1\n\nPackage: b\n", "Package: b\n\n", 1, "a Package field with no value");
    expect_index("Package: a\nbroken line\n", "", 1, "a line with no colon");
    expect_index("# made by hand\nPackage: a\n", "", 1, "a comment");
    expect_index("Package: a\n: 1\n", "", 1, "a colon with no name");
    expect_index("<!DOCTYPE html>\n<html>\n</html>\n", "", 1, "a web page");

    // A lists directory: only uncompressed indexes are read, links are not
    // followed, and a cleaned file keeps its mode.
    char lists[PATH_MAX], path[PATH_MAX], other[PATH_MAX];
    snprintf(lists, sizeof lists, "%s/lists", argv[1]);
    mkdir(lists, 0755);
    snprintf(path, sizeof path, "%s/broken.example_._Packages", lists);
    write_file(path, "Package: a\nVersion: 1\n\nName: rest of a\n", 0644);
    snprintf(path, sizeof path, "%s/good.example_._Packages", lists);
    write_file(path, "Package: b\nVersion: 2\n", 0600);
    snprintf(path, sizeof path, "%s/compressed.example_._Packages.lz4", lists);
    write_file(path, "Name: not read\n", 0644);
    snprintf(other, sizeof other, "%s/elsewhere", argv[1]);
    write_file(other, "Name: not through a link\n", 0644);
    snprintf(path, sizeof path, "%s/linked.example_._Packages", lists);
    expect(symlink(other, path) == 0, "a link is made");

    char note[4096] = "";
    clean_lists(lists, note, sizeof note);
    expect(strcmp(note, "codling-helper: apt cannot read 1 entry in broken.example_._Packages, such as one with no "
                        "Package field, so they were left out of apt's list.\n") == 0,
           "the note names the cleaned file");
    snprintf(path, sizeof path, "%s/broken.example_._Packages", lists);
    char *text = read_file(path);
    expect(text && strcmp(text, "Package: a\nVersion: 1\n\n") == 0, "the broken index is cleaned");
    struct stat info;
    expect(stat(path, &info) == 0 && (info.st_mode & 07777) == 0644, "the cleaned index keeps its mode");
    snprintf(path, sizeof path, "%s/good.example_._Packages", lists);
    text = read_file(path);
    expect(text && strcmp(text, "Package: b\nVersion: 2\n") == 0, "a readable index is left alone");
    expect(stat(path, &info) == 0 && (info.st_mode & 07777) == 0600, "and keeps its mode");
    snprintf(path, sizeof path, "%s/compressed.example_._Packages.lz4", lists);
    text = read_file(path);
    expect(text && strcmp(text, "Name: not read\n") == 0, "a compressed index is not read");
    text = read_file(other);
    expect(text && strcmp(text, "Name: not through a link\n") == 0, "a link is not followed");

    // Nothing is left behind, and a second run changes nothing.
    DIR *listing = opendir(lists);
    struct dirent *entry;
    int leftovers = 0;
    while (listing && (entry = readdir(listing)) != NULL) {
        leftovers += strstr(entry->d_name, ".codling-") != NULL;
    }
    if (listing) {
        closedir(listing);
    }
    expect(leftovers == 0, "no temporary file is left");
    note[0] = 0;
    clean_lists(lists, note, sizeof note);
    expect(note[0] == 0, "a second run changes nothing");

    // Another apt holding the lists' lock: nothing is changed.
    snprintf(path, sizeof path, "%s/broken.example_._Packages", lists);
    write_file(path, "Name: no package\n", 0644);
    snprintf(other, sizeof other, "%s/lock", lists);
    pid_t holder = fork();
    if (holder == 0) {
        int lock = open(other, O_RDWR | O_CREAT, 0640);
        struct flock region = { .l_type = F_WRLCK, .l_whence = SEEK_SET };
        fcntl(lock, F_SETLKW, &region);
        sleep(3);
        _exit(0);
    }
    usleep(500000);
    note[0] = 0;
    clean_lists(lists, note, sizeof note);
    text = read_file(path);
    expect(note[0] == 0 && text && strcmp(text, "Name: no package\n") == 0, "lists locked by another apt are left alone");
    kill(holder, SIGKILL);
    waitpid(holder, NULL, 0);

    if (failures) {
        fprintf(stderr, "%d of %d checks failed\n", failures, checks);
        return 1;
    }
    printf("%d checks passed\n", checks);
    return 0;
}
