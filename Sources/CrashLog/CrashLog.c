// In C, because a crashed program may not allocate memory or take locks, and Swift does both unseen.
#include "CrashLog.h"
#include <dlfcn.h>
#include <fcntl.h>
#include <mach-o/dyld.h>
#include <mach-o/getsect.h>
#include <mach-o/loader.h>
#include <os/lock.h>
#include <pthread.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ucontext.h>
#include <time.h>
#include <unistd.h>

enum { STEPS = 200, FRAMES = 128, MESSAGES = 32 };

typedef struct {
    double first, last;
    uint32_t times;
    char step[96], detail[160];
} Step;

static Step steps[STEPS];
static _Atomic uint64_t made;
static os_unfair_lock adding = OS_UNFAIR_LOCK_INIT;
static char file[1024], top[1024];
static uint64_t began;
static uintptr_t base, end;
static atomic_flag crashed = ATOMIC_FLAG_INIT;

/// Where the system's libraries leave the reason just before they stop a program.
typedef struct {
    uint64_t version, message, signature, backtrace, message2;
} Reason;
static struct {
    const char *library;
    const Reason *reason;
} reasons[MESSAGES];
static _Atomic int reasonCount;

/// The exception that is about to end Pluto, and where it was thrown. macOS has left that place by the time it crashes.
static char thrown[2048];
static uintptr_t thrownStack[FRAMES];
static _Atomic int thrownCount;

static double now(void) { return (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began) / 1e9; }

static const char *name(const char *path) {
    const char *slash = strrchr(path, '/');
    return slash ? slash + 1 : path;
}

// MARK: Writing without stdio

static void text(int f, const char *s) {
    size_t n = strlen(s);
    while (n > 0) {
        ssize_t w = write(f, s, n);
        if (w <= 0) return;
        s += w;
        n -= (size_t)w;
    }
}
static void number(int f, uint64_t n, unsigned radix, int width) {
    char b[32];
    int i = sizeof b - 1;
    b[i] = 0;
    do {
        b[--i] = "0123456789abcdef"[n % radix];
        n /= radix;
        width--;
    } while (n > 0 || width > 0);
    text(f, b + i);
}
static void address(int f, uintptr_t a) {
    text(f, "0x");
    number(f, a, 16, 1);
}
static void seconds(int f, double s) {
    uint64_t ms = s > 0 ? (uint64_t)(s * 1000) : 0;
    number(f, ms / 1000, 10, 1);
    text(f, ".");
    number(f, ms % 1000, 10, 3);
}

static void writeSteps(int f) {
    text(f, "\nWhat led up to it, in seconds since Pluto opened:\n");
    uint64_t n = atomic_load(&made);
    for (uint64_t i = n > STEPS ? n - STEPS : 0; i < n; i++) {
        const Step *s = &steps[i % STEPS];
        text(f, "  ");
        seconds(f, s->first);
        text(f, "  ");
        text(f, s->step);
        if (s->detail[0]) {
            text(f, "  ");
            text(f, s->detail);
        }
        if (s->times > 1) {
            text(f, "  (");
            number(f, s->times, 10, 1);
            text(f, " times, until ");
            seconds(f, s->last);
            text(f, ")");
        }
        text(f, "\n");
    }
}

/// Pluto's own addresses are written as they are in its symbols, for scripts/crash.sh.
static void writeStack(int f, const uintptr_t *stack, int count, int names) {
    for (int i = 0; i < count; i++) {
        uintptr_t a = stack[i];
        text(f, "  ");
        if (a >= base && a < end) {
            text(f, "Pluto ");
            address(f, a - base + 0x100000000);
        } else {
            Dl_info d;
            if (names && dladdr((void *)a, &d) && d.dli_fname) {
                text(f, name(d.dli_fname));
                text(f, " ");
                if (d.dli_sname) {
                    text(f, d.dli_sname);
                    text(f, " + ");
                    number(f, a - (uintptr_t)d.dli_saddr, 10, 1);
                } else {
                    address(f, a - (uintptr_t)d.dli_fbase);
                }
            } else {
                address(f, a);
            }
        }
        text(f, "\n");
    }
}

static int openLog(void) {
    int fresh = access(file, F_OK) != 0;
    int f = open(file, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0600);
    if (f >= 0 && fresh) text(f, top);
    return f;
}

// MARK: The crash

static int walk(const ucontext_t *context, uintptr_t *stack) {
    // Return addresses of the system's libraries are signed in their upper bits.
    const uintptr_t plain = 0x7fffffffffff;
    int n = 0;
#if defined(__arm64__)
    uintptr_t fp = (uintptr_t)__darwin_arm_thread_state64_get_fp(context->uc_mcontext->__ss) & plain;
    stack[n++] = (uintptr_t)__darwin_arm_thread_state64_get_pc(context->uc_mcontext->__ss) & plain;
    stack[n++] = (uintptr_t)__darwin_arm_thread_state64_get_lr(context->uc_mcontext->__ss) & plain;
#else
    uintptr_t fp = context->uc_mcontext->__ss.__rbp;
    stack[n++] = context->uc_mcontext->__ss.__rip;
#endif
    uintptr_t high = (uintptr_t)pthread_get_stackaddr_np(pthread_self());
    uintptr_t low = high - pthread_get_stacksize_np(pthread_self());
    while (n < FRAMES && fp >= low && fp + 16 <= high && fp % 8 == 0) {
        const uintptr_t *frame = (const uintptr_t *)fp;
        uintptr_t back = frame[1] & plain, next = frame[0] & plain;
        if (back == 0) break;
        // The link register often still holds the first of them.
        if (n != 2 || back != stack[1]) stack[n++] = back;
        if (next <= fp) break;
        fp = next;
    }
    return n;
}

static const char *title(int s) {
    switch (s) {
    case SIGTRAP: return "SIGTRAP, a failed check in Swift";
    case SIGILL: return "SIGILL, a failed check";
    case SIGSEGV: return "SIGSEGV, memory that is not there";
    case SIGBUS: return "SIGBUS, memory that is not there";
    case SIGFPE: return "SIGFPE, impossible arithmetic";
    default: return "SIGABRT, given up on purpose";
    }
}

static const int signals[] = {SIGTRAP, SIGILL, SIGSEGV, SIGBUS, SIGFPE, SIGABRT};

/// Returning runs the instruction that failed again, now without this handler, so that macOS makes its own report too.
static void crash(int s, siginfo_t *info, void *context) {
    for (size_t i = 0; i < sizeof signals / sizeof *signals; i++) signal(signals[i], SIG_DFL);
    if (atomic_flag_test_and_set(&crashed)) return;
    // Better no log than a Pluto that hangs.
    signal(SIGALRM, SIG_DFL);
    alarm(5);
    int f = openLog();
    if (f < 0) return;
    text(f, "\nCrashed after ");
    seconds(f, now());
    text(f, " seconds: ");
    text(f, title(s));
    if (s == SIGSEGV || s == SIGBUS) {
        text(f, " at ");
        address(f, (uintptr_t)info->si_addr);
    }
    text(f, pthread_main_np() ? "\nOn the main thread\n" : "\nOn a background thread\n");
    for (int i = 0; i < atomic_load(&reasonCount); i++) {
        const char *message[] = {(const char *)reasons[i].reason->message, (const char *)reasons[i].reason->message2};
        for (int k = 0; k < 2; k++) {
            if (!message[k] || !message[k][0]) continue;
            text(f, reasons[i].library);
            text(f, ": ");
            text(f, message[k]);
            text(f, "\n");
        }
    }
    int count = atomic_load(&thrownCount);
    if (count > 0) {
        text(f, thrown);
        text(f, "\n");
    }
    writeSteps(f);
    if (count > 0) {
        text(f, "\nWhere the exception was thrown, the innermost first:\n");
        writeStack(f, thrownStack, count, 0);
    }
    uintptr_t stack[FRAMES];
    int n = walk(context, stack);
    text(f, "\nWhere it was, the innermost first:\n");
    writeStack(f, stack, n, 0);
    fsync(f);
    // Finding names takes a lock that the crash may have left closed, so everything else is written by now.
    text(f, "\nThe same with the names of the system's functions:\n");
    writeStack(f, stack, n, 1);
    if (count > 0) {
        text(f, "\nThe same for the exception:\n");
        writeStack(f, thrownStack, count, 1);
    }
    close(f);
    alarm(0);
}

// MARK: Before it

static void findReasons(void) {
    static const char *const libraries[] = {
        "libswiftCore.dylib", "libsystem_c.dylib", "libsystem_malloc.dylib", "libdispatch.dylib", "libobjc.A.dylib",
        "CoreFoundation", "libc++abi.dylib", "libsystem_platform.dylib", "libswift_Concurrency.dylib",
    };
    static const char *const segments[] = {"__DATA", "__DATA_DIRTY", "__AUTH"};
    int found = 0;
    for (uint32_t i = 0; i < _dyld_image_count() && found < MESSAGES; i++) {
        const char *path = _dyld_get_image_name(i);
        if (!path) continue;
        for (size_t l = 0; l < sizeof libraries / sizeof *libraries; l++) {
            if (strcmp(name(path), libraries[l]) != 0) continue;
            for (size_t s = 0; s < sizeof segments / sizeof *segments; s++) {
                unsigned long size = 0;
                const void *d = getsectiondata(
                    (const struct mach_header_64 *)_dyld_get_image_header(i), segments[s], "__crash_info", &size);
                if (!d || size < sizeof(Reason)) continue;
                reasons[found].library = libraries[l];
                reasons[found++].reason = d;
                break;
            }
        }
    }
    atomic_store(&reasonCount, found);
}

void crash_log_start(const char *path, const char *about) {
    began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    strlcpy(file, path, sizeof file);
    const struct mach_header_64 *header = (const struct mach_header_64 *)_dyld_get_image_header(0);
    base = (uintptr_t)header;
    unsigned long size = 0;
    const uint8_t *code = getsegmentdata(header, "__TEXT", &size);
    end = code ? (uintptr_t)code + size : base;
    char uuid[40] = "unknown";
    const struct load_command *c = (const struct load_command *)(header + 1);
    for (uint32_t i = 0; i < header->ncmds; i++, c = (const struct load_command *)((const char *)c + c->cmdsize)) {
        if (c->cmd != LC_UUID) continue;
        const uint8_t *u = ((const struct uuid_command *)c)->uuid;
        snprintf(
            uuid, sizeof uuid, "%02X%02X%02X%02X-%02X%02X-%02X%02X-%02X%02X-%02X%02X%02X%02X%02X%02X", u[0], u[1], u[2],
            u[3], u[4], u[5], u[6], u[7], u[8], u[9], u[10], u[11], u[12], u[13], u[14], u[15]);
    }
    snprintf(top, sizeof top, "%s\nBuild: %s\n", about, uuid);

    // Its own stack, because running out of the usual one is a crash too.
    stack_t own = {.ss_sp = malloc(SIGSTKSZ), .ss_size = SIGSTKSZ};
    if (own.ss_sp) sigaltstack(&own, NULL);
    struct sigaction a = {.sa_sigaction = crash, .sa_flags = SA_SIGINFO | SA_ONSTACK};
    sigemptyset(&a.sa_mask);
    for (size_t i = 0; i < sizeof signals / sizeof *signals; i++) sigaction(signals[i], &a, NULL);
    findReasons();
}

void crash_log_step(const char *step, const char *detail) {
    double t = now();
    os_unfair_lock_lock(&adding);
    uint64_t n = atomic_load(&made);
    Step *last = n > 0 ? &steps[(n - 1) % STEPS] : NULL;
    if (last && strncmp(last->step, step, sizeof last->step - 1) == 0) {
        last->times++;
        last->last = t;
        strlcpy(last->detail, detail ? detail : "", sizeof last->detail);
    } else {
        Step *s = &steps[n % STEPS];
        s->first = s->last = t;
        s->times = 1;
        strlcpy(s->step, step, sizeof s->step);
        strlcpy(s->detail, detail ? detail : "", sizeof s->detail);
        atomic_store(&made, n + 1);
    }
    os_unfair_lock_unlock(&adding);
}

void crash_log_exception(const char *what, const uintptr_t *stack, int count) {
    if (count <= 0 || atomic_load(&thrownCount) > 0) return;
    if (count > FRAMES) count = FRAMES;
    strlcpy(thrown, what, sizeof thrown);
    memcpy(thrownStack, stack, (size_t)count * sizeof *stack);
    atomic_store(&thrownCount, count);
}

void crash_log_problem(const char *what, const uintptr_t *stack, int count) {
    // One that comes back with every redraw would fill the disk.
    static _Atomic int problems;
    if (!file[0] || atomic_fetch_add(&problems, 1) >= 20) return;
    int f = openLog();
    if (f < 0) return;
    text(f, "\nWent on after ");
    seconds(f, now());
    text(f, " seconds: ");
    text(f, what);
    text(f, "\n");
    os_unfair_lock_lock(&adding);
    writeSteps(f);
    os_unfair_lock_unlock(&adding);
    text(f, "\nWhere it was, the innermost first:\n");
    writeStack(f, stack, count, 1);
    close(f);
}
