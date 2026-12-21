#define _POSIX_C_SOURCE 200809L

#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <signal.h>
#include <stddef.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

/* AArch64 ABI of the stock libgnsshal.so. The first 96 callback bytes
 * match the legacy AOSP interface, followed by three MediaTek slots.
 */
struct gps_callbacks {
    size_t size;
    void (*location)(void *location);
    void (*status)(void *status);
    void (*sv_status)(void *status);
    void (*nmea)(int64_t time_ms, const char *data, int length);
    void (*capabilities)(uint32_t capabilities);
    void (*acquire_wakelock)(void);
    void (*release_wakelock)(void);
    pthread_t (*create_thread)(const char *name, void (*start)(void *), void *argument);
    void (*request_utc_time)(void);
    void (*system_info)(const void *info);
    void (*gnss_sv_status)(void *status);
    void (*vendor_info)(const char *text, int length);
    void (*vendor_flags)(uint8_t first, uint8_t second);
    void (*vendor_report)(void *report);
};

struct gps_interface {
    size_t size;
    int (*init)(struct gps_callbacks *callbacks);
    int (*start)(void);
    int (*stop)(void);
    void (*cleanup)(void);
    int (*inject_time)(int64_t time_ms, int64_t reference_ms, int uncertainty);
    int (*inject_location)(double latitude, double longitude, float accuracy);
    void (*delete_aiding_data)(uint16_t flags);
    int (*set_position_mode)(uint32_t mode, uint32_t recurrence, uint32_t interval_ms,
                             uint32_t accuracy, uint32_t preferred_time);
    const void *(*get_extension)(const char *name);
    void (*vendor_extension)(void);
};

_Static_assert(sizeof(struct gps_interface) == 88, "Unexpected GNSS interface size");
_Static_assert(offsetof(struct gps_interface, cleanup) == 32, "Unexpected cleanup offset");
_Static_assert(sizeof(struct gps_callbacks) == 120, "Unexpected GNSS callbacks size");
_Static_assert(offsetof(struct gps_callbacks, nmea) == 32, "Unexpected NMEA callback offset");
_Static_assert(offsetof(struct gps_callbacks, create_thread) == 64, "Unexpected thread callback offset");
_Static_assert(offsetof(struct gps_callbacks, vendor_info) == 96, "Unexpected vendor callback offset");

struct thread_start {
    void (*function)(void *);
    void *argument;
};

enum { NMEA_BYTES = 1024, NMEA_SENTENCES = 128, NMEA_WINDOW = 3 };

struct nmea_sentence {
    time_t received;
    size_t length;
    char text[NMEA_BYTES];
};

static atomic_int stopping;
static pthread_mutex_t ring_lock = PTHREAD_MUTEX_INITIALIZER;
static struct nmea_sentence ring[NMEA_SENTENCES];
static uint64_t received_sentences;

static int should_stop(void)
{
    return atomic_load_explicit(&stopping, memory_order_relaxed);
}

static void *run_thread(void *opaque)
{
    struct thread_start start = *(struct thread_start *)opaque;
    free(opaque);
    start.function(start.argument);
    return NULL;
}

static pthread_t create_thread(const char *name, void (*start)(void *), void *argument)
{
    struct thread_start *work;
    pthread_t thread;
    (void)name;

    work = malloc(sizeof(*work));
    if (!work)
        return (pthread_t)0;
    *work = (struct thread_start){ start, argument };
    if (pthread_create(&thread, NULL, run_thread, work)) {
        free(work);
        return (pthread_t)0;
    }
    return thread;
}

static size_t copy_sentence(char *line, const char *data, int length)
{
    size_t size;

    if (should_stop() || !data || length < 2 || length >= NMEA_BYTES || data[0] != '$')
        return 0;
    size = (size_t)length;
    while (size > 1 && (data[size - 1] == '\r' || data[size - 1] == '\n' || data[size - 1] == '\0'))
        --size;
    for (size_t i = 0; i < size; ++i) {
        if ((unsigned char)data[i] < 32 || (unsigned char)data[i] > 126)
            return 0;
    }
    memcpy(line, data, size);
    line[size] = '\n';
    return size + 1;
}

static void nmea_output(int64_t time_ms, const char *data, int length)
{
    char line[NMEA_BYTES];
    size_t size = copy_sentence(line, data, length);
    ssize_t written;
    (void)time_ms;

    if (!size)
        return;
    do {
        written = write(STDOUT_FILENO, line, size);
    } while (written < 0 && errno == EINTR);
    if (written < 0 && errno != EAGAIN && errno != EWOULDBLOCK)
        (void)kill(getpid(), SIGTERM);
}

static void nmea_record(int64_t time_ms, const char *data, int length)
{
    struct nmea_sentence sentence;
    struct timespec now;
    (void)time_ms;

    sentence.length = copy_sentence(sentence.text, data, length);
    if (!sentence.length || clock_gettime(CLOCK_MONOTONIC, &now))
        return;
    sentence.received = now.tv_sec;
    pthread_mutex_lock(&ring_lock);
    struct nmea_sentence *slot = &ring[received_sentences++ % NMEA_SENTENCES];
    slot->length = sentence.length;
    slot->received = sentence.received;
    memcpy(slot->text, sentence.text, sentence.length);
    pthread_mutex_unlock(&ring_lock);
}

static int write_snapshot(const char *path, char *temporary, const char *data, size_t length)
{
    int fd;
    FILE *file;
    int failed;

    sprintf(temporary, "%s.XXXXXX", path);
    fd = mkstemp(temporary);
    if (fd < 0)
        return -1;
    file = fdopen(fd, "wb");
    if (!file) {
        close(fd);
        unlink(temporary);
        return -1;
    }
    failed = fwrite(data, 1, length, file) != length;
    if (fclose(file))
        failed = 1;
    if (failed || rename(temporary, path)) {
        unlink(temporary);
        return -1;
    }
    return 0;
}

static int publish_snapshot(const char *path, char *temporary, uint64_t *published)
{
    char output[NMEA_SENTENCES * NMEA_BYTES];
    struct timespec now;
    size_t length = 0;
    uint64_t current;

    if (clock_gettime(CLOCK_MONOTONIC, &now))
        return -1;
    pthread_mutex_lock(&ring_lock);
    current = received_sentences;
    if (current != *published) {
        uint64_t oldest = current > NMEA_SENTENCES ? current - NMEA_SENTENCES : 0;
        for (uint64_t i = oldest; i < current; ++i) {
            const struct nmea_sentence *sentence = &ring[i % NMEA_SENTENCES];
            if (now.tv_sec - sentence->received <= NMEA_WINDOW) {
                memcpy(output + length, sentence->text, sentence->length);
                length += sentence->length;
            }
        }
    }
    pthread_mutex_unlock(&ring_lock);
    if (length && write_snapshot(path, temporary, output, length))
        return -1;
    *published = current;
    return 0;
}

static void ignore_pointer(void *value) { (void)value; }
static void ignore_const_pointer(const void *value) { (void)value; }
static void ignore_capabilities(uint32_t value) { (void)value; }
static void ignore_void(void) {}
static void ignore_vendor_info(const char *text, int length) { (void)text; (void)length; }
static void ignore_vendor_flags(uint8_t first, uint8_t second) { (void)first; (void)second; }

static struct gps_callbacks callbacks = {
    .size = sizeof(callbacks),
    .location = ignore_pointer,
    .status = ignore_pointer,
    .sv_status = ignore_pointer,
    .nmea = nmea_output,
    .capabilities = ignore_capabilities,
    .acquire_wakelock = ignore_void,
    .release_wakelock = ignore_void,
    .create_thread = create_thread,
    .request_utc_time = ignore_void,
    .system_info = ignore_const_pointer,
    .gnss_sv_status = ignore_pointer,
    .vendor_info = ignore_vendor_info,
    .vendor_flags = ignore_vendor_flags,
    .vendor_report = ignore_pointer
};

static const struct gps_interface *load_hal(void)
{
    typedef const struct gps_interface *(*get_interface)(void *);
    get_interface get;
    const struct gps_interface *interface;
    void *library = dlopen("/opt/fg360-gnss/lib/libgnsshal.so", RTLD_NOW | RTLD_LOCAL);
    void *symbol;

    if (!library) {
        fprintf(stderr, "Cannot load stock GNSS HAL\n");
        return NULL;
    }
    symbol = dlsym(library, "gps_device__get_gps_interface");
    _Static_assert(sizeof(get) == sizeof(symbol), "Unexpected function pointer size");
    memcpy(&get, &symbol, sizeof(get));
    interface = get ? get(NULL) : NULL;
    if (!interface || interface->size != sizeof(*interface) || !interface->init
        || !interface->start || !interface->stop || !interface->cleanup) {
        fprintf(stderr, "Unsupported stock GNSS HAL interface\n");
        return NULL;
    }
    return interface;
}

static int wait_for_session(const sigset_t *signals, unsigned seconds, const char *snapshot)
{
    struct timespec timeout = { .tv_sec = snapshot ? 1 : seconds };
    char *temporary = snapshot ? malloc(strlen(snapshot) + sizeof(".XXXXXX")) : NULL;
    uint64_t published = 0;
    int result;

    if (snapshot && !temporary)
        return 1;
    for (;;) {
        if (snapshot && publish_snapshot(snapshot, temporary, &published)) {
            fprintf(stderr, "Cannot publish NMEA snapshot\n");
            result = 1;
            break;
        }
        result = sigtimedwait(signals, NULL, &timeout);
        if (result >= 0 || (errno == EAGAIN && !snapshot)) {
            result = 0;
            break;
        }
        if (errno != EAGAIN && errno != EINTR) {
            result = 1;
            break;
        }
    }
    free(temporary);
    return result;
}

static int run_session(const struct gps_interface *interface, unsigned seconds, const char *snapshot)
{
    struct sigaction ignore = { .sa_handler = SIG_IGN };
    struct timespec now = { 0 };
    sigset_t signals;
    int flags = -1;
    int result;
    int status = 1;

    /* Workers inherit the mask so the main thread owns session termination. */
    sigemptyset(&signals);
    sigaddset(&signals, SIGINT);
    sigaddset(&signals, SIGTERM);
    sigaddset(&signals, SIGHUP);
    sigemptyset(&ignore.sa_mask);
    if (pthread_sigmask(SIG_BLOCK, &signals, NULL) || sigaction(SIGPIPE, &ignore, NULL))
        return 1;
    if (snapshot) {
        callbacks.nmea = nmea_record;
    } else {
        flags = fcntl(STDOUT_FILENO, F_GETFL);
        if (flags < 0 || fcntl(STDOUT_FILENO, F_SETFL, flags | O_NONBLOCK) < 0)
            return 1;
    }

    /* A wedged stock HAL call must not keep the caller waiting indefinitely. */
    alarm(8);
    result = interface->init(&callbacks);
    alarm(0);
    if (result) {
        fprintf(stderr, "GNSS HAL init failed\n");
        goto restore;
    }
    if (sigtimedwait(&signals, NULL, &now) >= 0) {
        status = 0;
    } else {
        alarm(8);
        result = interface->start();
        alarm(0);
        if (result) {
            fprintf(stderr, "GNSS HAL start failed\n");
        } else {
            status = wait_for_session(&signals, seconds, snapshot);
            atomic_store_explicit(&stopping, 1, memory_order_relaxed);
            alarm(8);
            interface->stop();
            alarm(0);
        }
    }
    alarm(8);
    interface->cleanup();
    alarm(0);
restore:
    if (flags >= 0)
        (void)fcntl(STDOUT_FILENO, F_SETFL, flags);
    return status;
}

int main(int argc, char **argv)
{
    const struct gps_interface *interface;
    unsigned long seconds = 0;
    int probe = argc == 2 && strcmp(argv[1], "--probe") == 0;
    const char *snapshot = NULL;

    if (argc == 3 && strcmp(argv[1], "--serve") == 0 && argv[2][0]) {
        snapshot = argv[2];
    } else if (!probe) {
        char *end;
        if (argc != 3 || strcmp(argv[1], "--stream") != 0 || argv[2][0] < '0' || argv[2][0] > '9')
            goto usage;
        errno = 0;
        seconds = strtoul(argv[2], &end, 10);
        if (errno || *end || seconds < 1 || seconds > 300)
            goto usage;
    }
    interface = load_hal();
    if (!interface)
        return 1;
    if (probe) {
        puts("available");
        return 0;
    }
    return run_session(interface, (unsigned)seconds, snapshot);

usage:
    fprintf(stderr, "Usage: %s --probe | --stream <seconds 1-300> | --serve <snapshot-path>\n", argv[0]);
    return 2;
}
