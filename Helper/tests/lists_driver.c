// SPDX-License-Identifier: Apache-2.0
//
// Tests the helper's cleaning of apt's lists: readable_index and
// clean_lists. It includes the helper with its main renamed, so that the
// static functions are in reach.
//
//   lists_driver DIRECTORY     the tests, with DIRECTORY to write in
//   lists_driver clean LISTS   cleans the lists directory LISTS as
//                              update-lists does, and prints the note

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
    if (argc != 2) {
        fprintf(stderr, "usage: %s DIRECTORY | clean LISTS\n", argv[0]);
        return 2;
    }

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
