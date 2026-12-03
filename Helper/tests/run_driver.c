// SPDX-License-Identifier: Apache-2.0
//
// Tests run_collect_within: a program that finishes in time keeps its status
// and output, and one that does not is stopped with all it started, even
// when it ignores SIGTERM. It includes the helper with its main renamed, so
// that the static functions are in reach.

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

struct run {
    int status;
    double seconds;
    char *output;
};

// Runs sh -c SCRIPT with the time limit, from the root "", as the helper
// runs a program from the jailbreak.
static struct run run_script(const char *script, int time_limit) {
    const char *const arguments[] = { "sh", "-c", script, NULL };
    struct run run = { 0, 0, NULL };
    size_t length = 0;
    double start = monotonic_seconds();
    run.status = run_collect_within("", "/bin/sh", arguments, time_limit, &run.output, &length);
    run.seconds = monotonic_seconds() - start;
    char *text = malloc(length + 1);
    memcpy(text, run.output, length);
    text[length] = '\0';
    free(run.output);
    run.output = text;
    return run;
}

int main(void) {
    struct run done = run_script("echo hello; exit 3", 10);
    expect(done.status == 3, "a program that finishes in time keeps its exit status");
    expect(strcmp(done.output, "hello\n") == 0, "and its output, with nothing added");
    expect(done.seconds < 5, "and is not waited for after it ends");
    free(done.output);

    struct run unlimited = run_script("echo plain", 0);
    expect(unlimited.status == 0 && strcmp(unlimited.output, "plain\n") == 0, "a time limit of 0 is no limit");
    free(unlimited.output);

    // The background sleep holds the output open, as apt's methods do.
    struct run hung = run_script("echo started; sleep 60 & sleep 60", 1);
    expect(hung.status == stopped_status, "a program still running at its limit is stopped");
    expect(strncmp(hung.output, "started\n", 8) == 0, "what it printed before is kept");
    expect(strstr(hung.output, "codling-helper: stopped sh after 1 minute, as it had not finished.") != NULL,
           "the output says that it was stopped");
    expect(hung.seconds < 4, "SIGTERM stops what it started too");
    free(hung.output);

    struct run stubborn = run_script("trap '' TERM; echo stubborn; sleep 60", 1);
    expect(stubborn.status == stopped_status, "a program that ignores SIGTERM is stopped too");
    expect(stubborn.seconds >= 5 && stubborn.seconds < 9, "with SIGKILL, five seconds after SIGTERM");
    free(stubborn.output);

    printf("%d of %d checks passed\n", checks - failures, checks);
    return failures == 0 ? 0 : 1;
}
