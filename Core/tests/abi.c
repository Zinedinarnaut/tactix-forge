// Run with ./script/check_abi.sh. Exercise the public C ABI as a real client.
#include "IdeCore.h"
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#define CHECK(condition) do { \
    if (!(condition)) { \
        fprintf(stderr, "%s:%d: %s failed (core error %u)\n", \
                __FILE__, __LINE__, #condition, ide_last_error()); \
        exit(EXIT_FAILURE); \
    } \
} while (0)

_Static_assert(sizeof(IdeSpan) == 24 && offsetof(IdeSpan, start) == 0 &&
               offsetof(IdeSpan, end) == 8 && offsetof(IdeSpan, kind) == 16,
               "unexpected IdeSpan ABI");
_Static_assert(sizeof(IdeEdit) == 32 && offsetof(IdeEdit, start) == 0 &&
               offsetof(IdeEdit, end) == 8 && offsetof(IdeEdit, offset) == 16 &&
               offsetof(IdeEdit, bytes) == 24, "unexpected IdeEdit ABI");

static void batch_and_occurrences(void) {
    const char source[] = "🌐x\r\nx\0";
    IdeDocument *doc = ide_new(NULL, source, sizeof(source) - 1);
    CHECK(doc && ide_line_end(doc, 0) == 3 && ide_line_end(doc, 1) == 7);
    CHECK(ide_line_offset(doc, 0, 1) == 0 && ide_line_offset(doc, 0, SIZE_MAX) == 3);
    const IdeEdit bad[] = {{1, 2, 0, 2}, {5, 6, 0, 2}};
    const IdeEdit edits[] = {{2, 3, 0, 2}, {5, 6, 0, 2}};
    uint8_t payload[] = { 'a', 0 };
    CHECK(!ide_replace_many(doc, bad, 2, payload, sizeof(payload)));
    CHECK(ide_last_error() == IDE_INVALID_RANGE && ide_revision(doc) == 1);
    CHECK(ide_replace_many(doc, edits, 2, payload, sizeof(payload)));
    CHECK(ide_revision(doc) == 2);
    payload[0] = 'b'; // Borrowed for the duration of the edit only.
    size_t count = SIZE_MAX;
    size_t *matches = ide_occurrences(doc, "a\0", 2, SIZE_MAX, NULL, &count);
    ide_free(doc);
    CHECK(matches && count == 2 && matches[0] == 2 && matches[1] == 6);
    ide_offsets_free(matches, count);
    CHECK(ide_last_error() == IDE_OK);
}

static void invalid_inputs(void) {
    size_t count = SIZE_MAX;
    CHECK(!ide_snapshot(NULL));
    CHECK(!ide_length(NULL) && !ide_line_count(NULL) && !ide_revision(NULL));
    CHECK(!ide_replace(NULL, 0, 0, NULL, 0));
    CHECK(!ide_text(NULL, 0, 0, &count) && count == 0);
    count = SIZE_MAX;
    CHECK(!ide_highlights(NULL, 0, 0, &count) && count == 0);
    CHECK(ide_last_error() == IDE_INVALID_ARGUMENT);
    CHECK(!ide_new(NULL, NULL, 1));
    CHECK(!ide_new(NULL, "\xff", 1) && ide_last_error() == IDE_INVALID_UTF8);
    CHECK(!ide_index(NULL) && !ide_search(".", NULL, 1, NULL));
    CHECK(!ide_symbols(".", "", "{}", NULL) && ide_last_error() == IDE_INVALID_ARGUMENT);
    ide_free(NULL);
    ide_string_free(NULL);
    ide_spans_free(NULL, 0);
    CHECK(ide_last_error() == IDE_OK);

    IdeDocument *doc = ide_new(NULL, NULL, 0);
    CHECK(doc && ide_length(doc) == 0 && ide_line_count(doc) == 1);
    CHECK(!ide_highlights(doc, 0, 0, NULL) && ide_last_error() == IDE_INVALID_ARGUMENT);
    CHECK(!ide_replace(doc, 0, SIZE_MAX, NULL, 0));
    CHECK(ide_last_error() == IDE_INVALID_RANGE);
    CHECK(!ide_replace(doc, 0, 0, "\xc0\x80", 2));
    CHECK(ide_last_error() == IDE_INVALID_UTF8 && ide_revision(doc) == 1);
    char *empty = ide_text(doc, 0, 0, &count);
    ide_free(doc);
    CHECK(empty && count == 0 && empty[0] == '\0');
    ide_string_free(empty);
}

static void syntax_and_workspace(void) {
    const char source[] = "let value = 17\n";
    IdeDocument *doc = ide_new("main.swift", source, sizeof(source) - 1);
    CHECK(doc && ide_replace(doc, 12, 14, "42", 2));
    const uint64_t revision = ide_revision(doc);
    for (int i = 0; ide_parsed_revision(doc) != revision; ++i) {
        CHECK(i < 5000);
        nanosleep(&(struct timespec){ .tv_nsec = 1000000 }, NULL);
    }
    size_t count = 0;
    IdeSpan *spans = ide_highlights(doc, 0, ide_length(doc), &count);
    ide_free(doc);
    CHECK(spans && count && spans[0].start == 0 && spans[0].end == 3 && spans[0].kind == 1);
    for (size_t i = 1; i < count; ++i) {
        CHECK(spans[i - 1].end <= spans[i].start && spans[i].end <= sizeof(source) - 1);
    }
    ide_spans_free(spans, count);

    // Read only the checked-in test directory. The search matches this file.
    char *files = ide_index("Core/tests");
    CHECK(files && strstr(files, "\"abi.c\""));
    ide_string_free(files);
    char *hits = ide_search("Core/tests", "ide_abi_version", 10, NULL);
    CHECK(hits && strstr(hits, "\"abi.c\""));
    ide_string_free(hits);
    char *symbols = ide_symbols("Core/tests", "adjacent_and_tied", "[]", NULL);
    CHECK(symbols && strstr(symbols, "\"batch.rs\"") && strstr(symbols, "adjacent_and_tied"));
    ide_string_free(symbols);
}

// Each record has 8 UTF-16 code units including the embedded NUL and CRLF.
static const char record[] = "A🧭\0\r\nβ\n";
enum { RECORDS = 2048, READERS = 4, ITERATIONS = 1000 };
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t gate = PTHREAD_COND_INITIALIZER;
static int ready;
static bool begin;

static void *exercise_snapshot(void *context) {
    IdeDocument *snapshot = context;
    CHECK(ide_last_error() == IDE_OK);
    CHECK(ide_length(NULL) == 0);
    CHECK(pthread_mutex_lock(&lock) == 0);
    ++ready;
    CHECK(pthread_cond_broadcast(&gate) == 0);
    while (!begin) CHECK(pthread_cond_wait(&gate, &lock) == 0);
    CHECK(pthread_mutex_unlock(&lock) == 0);
    // The original document was edited and freed successfully on the main
    // thread while this thread held an independent error and snapshot.
    CHECK(ide_last_error() == IDE_INVALID_ARGUMENT);
    CHECK(ide_length(snapshot) == RECORDS * 8);
    CHECK(ide_line_count(snapshot) == RECORDS * 2 + 1);
    for (size_t i = 0; i < ITERATIONS; ++i) {
        size_t row = (i * 37) % RECORDS;
        size_t start = row * 8;
        CHECK(ide_line_start(snapshot, 2 * row + 1) == start + 6);
        CHECK(ide_line_for_offset(snapshot, start + 5) == 2 * row);

        IdeDocument *edit = ide_snapshot(snapshot);
        CHECK(edit && !ide_replace(edit, start + 2, start + 3, NULL, 0));
        CHECK(ide_last_error() == IDE_INVALID_RANGE);
        CHECK(ide_revision(edit) == 1);
        CHECK(ide_replace(edit, start + 1, start + 3, "xy", 2));
        CHECK(ide_revision(edit) == 2);
        size_t bytes = 0;
        char *changed = ide_text(edit, start, start + 8, &bytes);
        ide_free(edit);
        const char expected[] = "Axy\0\r\nβ\n";
        CHECK(changed && bytes == sizeof(expected) - 1);
        CHECK(memcmp(changed, expected, sizeof(expected)) == 0);
        ide_string_free(changed);

        char *unchanged = ide_text(snapshot, start, start + 8, &bytes);
        CHECK(unchanged && bytes == sizeof(record) - 1);
        CHECK(memcmp(unchanged, record, sizeof(record)) == 0);
        ide_string_free(unchanged);
    }
    ide_free(snapshot);
    return NULL;
}

static void parallel_lifetimes(void) {
    char input[RECORDS * (sizeof(record) - 1)];
    for (size_t i = 0; i < sizeof(input); i += sizeof(record) - 1) {
        memcpy(input + i, record, sizeof(record) - 1);
    }
    IdeDocument *original = ide_new(NULL, input, sizeof(input));
    CHECK(original);
    memset(input, 0, sizeof(input)); // Input was borrowed for ide_new only.
    pthread_t readers[READERS];
    for (int i = 0; i < READERS; ++i) {
        IdeDocument *snapshot = ide_snapshot(original);
        CHECK(snapshot && pthread_create(&readers[i], NULL, exercise_snapshot, snapshot) == 0);
    }
    CHECK(!ide_text(original, 1, 2, NULL)); // Inside a surrogate pair.
    CHECK(pthread_mutex_lock(&lock) == 0);
    while (ready != READERS) CHECK(pthread_cond_wait(&gate, &lock) == 0);
    CHECK(ide_last_error() == IDE_INVALID_RANGE);
    CHECK(ide_replace(original, 0, ide_length(original), NULL, 0));
    ide_free(original);
    CHECK(ide_last_error() == IDE_OK);
    begin = true;
    CHECK(pthread_cond_broadcast(&gate) == 0);
    CHECK(pthread_mutex_unlock(&lock) == 0);
    for (int i = 0; i < READERS; ++i) CHECK(pthread_join(readers[i], NULL) == 0);
    CHECK(pthread_cond_destroy(&gate) == 0);
    CHECK(pthread_mutex_destroy(&lock) == 0);
}

int main(void) {
    CHECK(ide_abi_version() == IDE_CORE_ABI_VERSION);
    invalid_inputs();
    batch_and_occurrences();
    syntax_and_workspace();
    parallel_lifetimes();
    printf("C ABI v%u passed, %d snapshot edit cycles on %d threads.\n",
           ide_abi_version(), ITERATIONS * READERS, READERS);
    return EXIT_SUCCESS;
}
