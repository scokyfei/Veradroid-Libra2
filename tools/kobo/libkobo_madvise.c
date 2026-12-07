// SPDX-License-Identifier: GPL-3.0-or-later
/*
 * libkobo_madvise.so — Bionic LD_PRELOAD shim for Kobo Libra 2 (Linux 4.1.15).
 *
 * Kobo's stock 4.1.15 kernel is compiled without CONFIG_ADVISE_SYSCALLS, so
 * madvise(2) returns -1/ENOSYS, causing ART (RosAlloc) to abort during
 * zygote/patchoat startup. When madvise(2) returns ENOSYS, this shim forwards
 * MADV_DONTNEED and sequential/random hints to /dev/kobo_madvise (provided by
 * kobo_madvise.ko). Root processes, including zygote, use transient descriptors.
 */
#include <stdint.h>
#include <stddef.h>
#include <stdarg.h>
#ifdef __ARM_NEON
#include <arm_neon.h>
#endif

extern long syscall(long, ...);
extern int open(const char *, int, ...);
extern int close(int);
extern int mprotect(void *, size_t, int);
extern long read(int, void *, size_t);
extern long readlink(const char *, char *, size_t);
extern int ioctl(int, unsigned long, ...);
extern int *__errno(void);
extern void *dlopen(const char *, int);
extern void *dlsym(void *, const char *);
#ifdef __arm__
extern int pthread_once(int *, void (*)(void));
extern int pthread_key_create(int *, void (*)(void *));
extern void *pthread_getspecific(int);
extern int pthread_setspecific(int, const void *);
extern void *malloc(size_t);
extern void free(void *);
#endif
extern int getpid(void);
extern unsigned int getuid(void);
extern int usleep(unsigned int);
extern int setpriority(int, unsigned int, int);
extern int pthread_create(long *, const void *, void *(*)(void *), void *);
extern int pthread_detach(long);
extern void *opendir(const char *);
extern void *readdir(void *);
extern int closedir(void *);
struct prop_info;
extern const struct prop_info *__system_property_find(const char *);
extern int __system_property_read(const struct prop_info *, char *, char *);

#define RTLD_LAZY       1
#ifdef __arm__
#define RTLD_NEXT       ((void *)-2L)  /* Historical 32-bit Bionic ABI. */
#else
#define RTLD_NEXT       ((void *)-1L)
#endif
#define PRIO_PROCESS    0
#define ARM_NR_MADVISE  220L
#define ERR_EBADF       9
#define ERR_EINVAL      22
#define ERR_ENOTTY      25
#define ERR_ENOSYS      38
#define O_RDWR          2
#define O_CLOEXEC       02000000

/* ARM32 Linux open(2) ABI constants (arch/arm + asm-generic fcntl.h). The shim
   has no <fcntl.h> so it can stay header-free and interpose raw syscalls. */
#define ARM_NR_OPENAT   322L
#define AT_FDCWD        (-100)
#define ARM_O_ACCMODE   3
#define ARM_O_WRONLY    1
#define ARM_O_CREAT     0100
#define ARM_O_TRUNC     01000
#define ARM_O_APPEND    02000
#define ARM_O_NONBLOCK  04000
#define ARM_O_DIRECTORY 040000
#define ARM_O_LARGEFILE 0400000
#define ARM_O_CLOEXEC   02000000
#define ARM_O_TMPFILE   020040000

/* Bionic's PROT_READ/PROT_WRITE; used to open RELRO vtables for patching. */
#define KOBO_PROT_READ  1
#define KOBO_PROT_WRITE 2
#define KOBO_PAGE_SIZE  4096  /* Kobo Libra 2 (ARMv7) uses 4 KB pages. */

#define MADV_NORMAL      0
#define MADV_RANDOM      1
#define MADV_SEQUENTIAL  2
#define MADV_WILLNEED    3
#define MADV_DONTNEED    4
#define MADV_FREE        8
#define MADV_MERGEABLE   12
#define MADV_UNMERGEABLE 13

#define KOBO_IOCTL_DISCARD 0x40084b41UL  /* _IOW('K', 0x41, {u32 start, u32 len}) */
#define KOBO_IOCTL_HINT    0x400c4b42UL  /* _IOW('K', 0x42, {u32 start, u32 len, u32 advice}) */

struct kobo_madv_req {
    uint32_t start;
    uint32_t length;
    uint32_t advice;
};

static void maybe_init_weread_opt(void);
static int is_weread_proc(void);
static int is_weread_seg_proc(void);

/* Bypass our own open/openat interposers: returning through the PLT here would
   recurse into this shim before the next_* pointers are resolved. */
static int raw_openat(int dirfd, const char *path, int flags, unsigned int mode)
{
#ifdef __arm__
    return (int)syscall(ARM_NR_OPENAT, dirfd, path, flags | ARM_O_LARGEFILE, mode);
#else
    (void)dirfd;
    return open(path, flags, mode);
#endif
}

static int raw_open(const char *path, int flags, unsigned int mode)
{
    return raw_openat(AT_FDCWD, path, flags, mode);
}

static int madv_nosys;
static int madv_fd = -1;
static int madv_fd_pid;
static int madv_lock;
/* Set only after RGB_565 glyph vtables are patched and self-verified. Read by
   load_weread_opt_jar() on host builds too, so keep it outside __ARM_NEON. */
static volatile int neon_blit16_installed = 0;
/* Set only after the 32-bit A8 glyph blitter is patched and self-verified.
   Published to KoboWeReadOpt.neonBlitReady so status survives log rotation. */
static volatile int neon_blit_installed = 0;

static int kobo_madvise(unsigned long cmd, struct kobo_madv_req *req)
{
    int pid = getpid();
    int lock_owner = __atomic_load_n(&madv_lock, __ATOMIC_RELAXED);
    /* Serialize cached ioctl and invalidation. A child may inherit the lock
       held by a parent thread that no longer exists in the child. */
    int cache = getuid() > 0 && lock_owner != pid &&
        __atomic_compare_exchange_n(&madv_lock, &lock_owner, pid, 0,
                                    __ATOMIC_ACQUIRE, __ATOMIC_RELAXED);
    if (cache && __atomic_load_n(&madv_fd_pid, __ATOMIC_RELAXED) != pid) {
        __atomic_store_n(&madv_fd, -1, __ATOMIC_RELAXED);
        __atomic_store_n(&madv_fd_pid, pid, __ATOMIC_RELAXED);
    }

    int rc = -1, err = ERR_EBADF;
    for (int attempt = 0; attempt < 2; attempt++) {
        int fd = cache ? __atomic_load_n(&madv_fd, __ATOMIC_RELAXED) : -1;
        if (fd < 0) {
            fd = raw_open("/dev/kobo_madvise", O_RDWR | O_CLOEXEC, 0);
            if (fd < 0) { err = *__errno(); break; }
            if (cache) __atomic_store_n(&madv_fd, fd, __ATOMIC_RELAXED);
        }
        rc = ioctl(fd, cmd, req);
        err = *__errno();
        if (rc < 0 && (err == ERR_EBADF || err == ERR_ENOTTY)) {
            /* The number may now belong to the app. Do not close it. */
            if (cache) __atomic_store_n(&madv_fd, -1, __ATOMIC_RELAXED);
            continue;
        }
        if (!cache) close(fd);
        break;
    }
    if (cache) __atomic_store_n(&madv_lock, 0, __ATOMIC_RELEASE);
    *__errno() = err;
    return rc;
}

int madvise(void *addr, size_t length, int advice)
{
    maybe_init_weread_opt();
    int saved_errno = *__errno();
    if (!__atomic_load_n(&madv_nosys, __ATOMIC_RELAXED)) {
        int rc = (int)syscall(ARM_NR_MADVISE, addr, length, advice);
        if (rc == 0 || *__errno() != ERR_ENOSYS) return rc;
        __atomic_store_n(&madv_nosys, 1, __ATOMIC_RELAXED);
    }

    switch (advice) {
    case MADV_NORMAL:
    case MADV_RANDOM:
    case MADV_SEQUENTIAL:
    case MADV_DONTNEED: {
        struct kobo_madv_req req = { (uint32_t)(uintptr_t)addr, (uint32_t)length, (uint32_t)advice };
        unsigned long cmd = advice == MADV_DONTNEED ? KOBO_IOCTL_DISCARD : KOBO_IOCTL_HINT;
        int rc = kobo_madvise(cmd, &req);
        if (rc == 0) *__errno() = saved_errno;
        return rc;
    }
    case MADV_WILLNEED:
    case MADV_FREE:
    case MADV_MERGEABLE:
    case MADV_UNMERGEABLE:
        *__errno() = saved_errno;
        return 0;
    default:
        *__errno() = ERR_EINVAL;
        return -1;
    }
}

/*
 * Intercept SSL_write to neutralize WeRead's mandatory self-update check
 * (GET https://weread.qq.com/test-flight/query?...) without modifying WeRead's
 * APK or disrupting HTTP/1.1 / HTTP/2 TLS connection pooling.
 *
 * In both plain ASCII ("/test-flight/quer" -> "/test-flight/quel") and RFC 7541
 * HPACK Huffman (96-bit "/test-flight/quer" ending in 0x6b ['r', 6 bits] ->
 * 0x68 ['l', 6 bits]), replacing 'r' with 'l' preserves exact byte & bit length
 * while causing weread.qq.com to reply 404 Not Found.
 */
typedef int (*ssl_write_fn)(void *, const void *, int);
static ssl_write_fn real_ssl_write;
#define SSL_BUF_SIZE 4096

#ifdef __arm__
/* The Kobo shim links against Android 7.1 Bionic, which has no ELF TLS loader. */
static int ssl_buf_once, ssl_buf_key, ssl_buf_ready;

static void ssl_buf_init(void)
{
    ssl_buf_ready = pthread_key_create(&ssl_buf_key, free) == 0;
}

static unsigned char *ssl_thread_buf(void)
{
    if (pthread_once(&ssl_buf_once, ssl_buf_init) != 0 || !ssl_buf_ready) return NULL;
    unsigned char *buf = pthread_getspecific(ssl_buf_key);
    if (!buf) {
        buf = malloc(SSL_BUF_SIZE);
        if (buf && pthread_setspecific(ssl_buf_key, buf) != 0) {
            free(buf);
            return NULL;
        }
    }
    return buf;
}
#else
static __thread unsigned char tls_buf[SSL_BUF_SIZE];

static unsigned char *ssl_thread_buf(void)
{
    return tls_buf;
}
#endif


static int match_bytes(const unsigned char *hay, int hlen,
                       const unsigned char *needle, int nlen)
{
    int i, j;
    for (i = 0; i <= hlen - nlen; i++) {
        for (j = 0; j < nlen; j++) {
            if (hay[i + j] != needle[j])
                break;
        }
        if (j == nlen)
            return i;
    }
    return -1;
}

int SSL_write(void *ssl, const void *buf, int num)
{
    static const unsigned char ascii_pat[17] = {
        '/', 't', 'e', 's', 't', '-', 'f', 'l', 'i', 'g', 'h', 't',
        '/', 'q', 'u', 'e', 'r'
    };
    static const unsigned char hpack_pat[12] = {
        0x61, 0x25, 0x42, 0x56, 0x96, 0x83, 0x4d, 0x3a, 0x58, 0xed, 0x69, 0x6c
    };

    ssl_write_fn write_ssl = __atomic_load_n(&real_ssl_write, __ATOMIC_ACQUIRE);
    if (!write_ssl) {
        void *fn = dlsym(RTLD_NEXT, "SSL_write");
        if (!fn) {
            void *h = dlopen("/system/lib/libssl.so", RTLD_LAZY);
            if (!h) h = dlopen("libssl.so", RTLD_LAZY);
            if (h) fn = dlsym(h, "SSL_write");
        }
        if (!fn || fn == (void *)SSL_write) return -1;
        write_ssl = (ssl_write_fn)fn;
        __atomic_store_n(&real_ssl_write, write_ssl, __ATOMIC_RELEASE);
    }

    if (buf && num >= 12 && num <= SSL_BUF_SIZE && is_weread_proc()) {
        const unsigned char *p = (const unsigned char *)buf;
        int pos = match_bytes(p, num, hpack_pat, 12);
        int apos = (pos < 0 && num >= 17) ? match_bytes(p, num, ascii_pat, 17) : -1;
        /* Fallback for OSS telemetry if HTTPDNS ever connects to oss.weread.qq.com by IP */
        static const unsigned char oss_pat[17] = {
            '/', 'w', 'r', 'b', 'u', 's', '/', 'r', 'e', 'p', 'o', 'r', 't', '/', 'o', 's', 's'
        };
        int opos = (pos < 0 && apos < 0 && num >= 17)
                 ? match_bytes(p, num, oss_pat, 17) : -1;
        if (pos >= 0 || apos >= 0 || opos >= 0) {
            unsigned char *tmp = ssl_thread_buf();
            if (!tmp) return write_ssl(ssl, buf, num);
            int i;
            for (i = 0; i < num; i++)
                tmp[i] = p[i];
            if (pos >= 0)
                tmp[pos + 11] = 0x68;
            if (apos >= 0)
                tmp[apos + 16] = 'l';
            if (opos >= 0)
                tmp[opos + 16] = 'x';
            return write_ssl(ssl, tmp, num);
        }
    }

    return write_ssl(ssl, buf, num);
}

/*
 * Zero-DNS / Zero-TLS telemetry blocker strictly scoped to WeRead processes
 * (com.tencent.weread.eink and :seg). Blocks verified pure analytics, crash
 * upload, and APM telemetry hosts before any DNS query, TCP SYN, TLS handshake,
 * or Wi-Fi LPS wakeup occurs. Core WeRead APIs (i.weread.qq.com, s.weread.qq.com,
 * res.weread.qq.com, download.weread.qq.com, cdn.*, weread.qq.com, weixin login)
 * are never touched.
 */
#define BIONIC_EAI_NONAME 8

typedef int (*gai_fn)(const char *, const char *, const void *, void **);
typedef int (*gai_net_fn)(const char *, const char *, const void *, unsigned int, unsigned int, void **);
typedef int (*gai_ctx_fn)(const char *, const char *, const void *, const void *, void **);
typedef int (*log_print_fn)(int, const char *, const char *, ...);

static gai_fn     real_getaddrinfo;
static gai_net_fn real_android_getaddrinfofornet;
static gai_ctx_fn real_android_getaddrinfofornetcontext;
static log_print_fn dns_log_fn;
static volatile unsigned int dns_block_cnt;

static int str_ieq(const char *a, const char *b)
{
    while (*a && *b) {
        unsigned char ca = (unsigned char)*a++;
        unsigned char cb = (unsigned char)*b++;
        if (ca >= 'A' && ca <= 'Z') ca += ('a' - 'A');
        if (cb >= 'A' && cb <= 'Z') cb += ('a' - 'A');
        if (ca != cb) return 0;
    }
    return *a == 0 && *b == 0;
}

static int is_blocked_telemetry_host(const char *host)
{
    static const char *const kHosts[] = {
        "android.bugly.qq.com",
        "bugly.qq.com",
        "astat.bugly.qcloud.com",
        "android.rqd.qq.com",
        "rmonitor.qq.com",
        "otheve.beacon.qq.com",
        "othstr.beacon.qq.com",
        "oth.eve.mdt.qq.com",
        "oth.str.mdt.qq.com",
        "h.trace.qq.com",
        "pingmid.qq.com",
        "oss.weread.qq.com",
        "oss.mail.qq.com",
    };
    if (!host || !*host)
        return 0;
    for (size_t i = 0; i < sizeof(kHosts) / sizeof(kHosts[0]); i++) {
        if (str_ieq(host, kHosts[i]))
            return 1;
    }
    return 0;
}

static void log_dns_block(const char *host)
{
    unsigned int n = __sync_add_and_fetch(&dns_block_cnt, 1);
    if (n <= 12 || (n % 50) == 0) {
        if (!dns_log_fn) {
            void *lh = dlopen("/system/lib/liblog.so", RTLD_LAZY);
            if (!lh) lh = dlopen("liblog.so", RTLD_LAZY);
            if (lh) dns_log_fn = (log_print_fn)dlsym(lh, "__android_log_print");
        }
        if (dns_log_fn)
            dns_log_fn(4, "KoboWeRead", "DNS_BLOCK host=%s count=%u", host, n);
    }
}

static void *resolve_libc_sym(const char *name, void *self)
{
    void *h = dlopen("/system/lib/libc.so", RTLD_LAZY);
    if (!h) h = dlopen("libc.so", RTLD_LAZY);
    if (!h) return NULL;
    void *fn = dlsym(h, name);
    return (fn && fn != self) ? fn : NULL;
}

int getaddrinfo(const char *node, const char *service, const void *hints, void **res)
{
    if (node && is_weread_proc() && is_blocked_telemetry_host(node)) {
        log_dns_block(node);
        if (res) *res = NULL;
        return BIONIC_EAI_NONAME;
    }
    if (!real_getaddrinfo)
        real_getaddrinfo = (gai_fn)resolve_libc_sym("getaddrinfo", (void *)getaddrinfo);
    if (!real_getaddrinfo)
        return BIONIC_EAI_NONAME;
    return real_getaddrinfo(node, service, hints, res);
}

int android_getaddrinfofornet(const char *hostname, const char *servname,
                              const void *hints, unsigned int netid,
                              unsigned int mark, void **res)
{
    if (hostname && is_weread_proc() && is_blocked_telemetry_host(hostname)) {
        log_dns_block(hostname);
        if (res) *res = NULL;
        return BIONIC_EAI_NONAME;
    }
    if (!real_android_getaddrinfofornet)
        real_android_getaddrinfofornet = (gai_net_fn)resolve_libc_sym(
            "android_getaddrinfofornet", (void *)android_getaddrinfofornet);
    if (!real_android_getaddrinfofornet)
        return BIONIC_EAI_NONAME;
    return real_android_getaddrinfofornet(hostname, servname, hints, netid, mark, res);
}

int android_getaddrinfofornetcontext(const char *hostname, const char *servname,
                                     const void *hints, const void *netcontext,
                                     void **res)
{
    if (hostname && is_weread_proc() && is_blocked_telemetry_host(hostname)) {
        log_dns_block(hostname);
        if (res) *res = NULL;
        return BIONIC_EAI_NONAME;
    }
    if (!real_android_getaddrinfofornetcontext)
        real_android_getaddrinfofornetcontext = (gai_ctx_fn)resolve_libc_sym(
            "android_getaddrinfofornetcontext", (void *)android_getaddrinfofornetcontext);
    if (!real_android_getaddrinfofornetcontext)
        return BIONIC_EAI_NONAME;
    return real_android_getaddrinfofornetcontext(hostname, servname, hints, netcontext, res);
}

/*
 * WeRead 1.9.7 runtime optimizations (inspired by Koboweread, zero APK edits):
 *  1. Raise Skia software glyph cache to 16 MB / 16384 glyphs so CJK text is
 *     not constantly evicted and re-rasterized on page turns.
 *  2. Defer WRWebViewPool.preInit (sets isInited=true via JNI before home
 *     activity) to avoid loading ~27 MB libwebviewchromium on startup.
 *  3. Keep WeRead background pools (autoflush/Bugly/WRTimeReport at 19, glide at
 *     14, network/DB/Rx pools at 12) below WRCommonPool (6) and TypeSetting (1),
 *     so UI (nice 0) wins page draws on the single Cortex-A9 while typesetting
 *     still outranks every background pool during chapter jumps.
 *  4. Call VMRuntime.trimHeap() via the Java MemoryTrim helper when memory is
 *     tight, keeping long reading sessions snappy on 512 MB RAM.
 */
struct kobo_dirent {
    uint64_t d_ino;
    int64_t  d_off;
    uint16_t d_reclen;
    uint8_t  d_type;
    char     d_name[256];
};

static int str_eq(const char *a, const char *b)
{
    while (*a && *a == *b) { a++; b++; }
    return *a == 0 && *b == 0;
}

static int str_starts(const char *s, const char *pfx)
{
    while (*pfx) {
        if (*s++ != *pfx++) return 0;
    }
    return 1;
}

/* ---- WeRead write-only log -> /dev/null redirect policy ----
 * WeRead's autoflush writer appends to wr.log / BusReport / Bugly sys_log files
 * forever. Redirecting only their O_WRONLY opens (never SQLite/LevelDB: those use
 * O_RDWR or extra flags) removes eMMC write amplification on the single-core
 * Cortex-A9 without touching durability. Both predicates are pure C so the host
 * regression test can compile them without Bionic. */

static int kobo_span_eq(const char *a, const char *b, int n)
{
    int i;
    for (i = 0; i < n; i++) {
        if (a[i] != b[i]) return 0;
    }
    return 1;
}

static int kobo_span_len(const char *s)
{
    int n = 0;
    while (s[n]) n++;
    return n;
}

/* The wildcard <leaf> must be a single path component and must never name a
   SQLite sidecar/database. */
static int kobo_log_leaf_ok(const char *leaf, int n)
{
    int i;
    if (n <= 0) return 0;
    for (i = 0; i < n; i++) {
        if (leaf[i] == '/') return 0;
        if (leaf[i] == '.' && i + 1 < n && leaf[i + 1] == '.') return 0;
    }
    if (n >= 4 && kobo_span_eq(leaf + n - 4, "-wal", 4)) return 0;
    if (n >= 4 && kobo_span_eq(leaf + n - 4, "-shm", 4)) return 0;
    if (n >= 8 && kobo_span_eq(leaf + n - 8, "-journal", 8)) return 0;
    if (n >= 3 && kobo_span_eq(leaf + n - 3, ".db", 3)) return 0;
    return 1;
}

static const char *kobo_after_prefix(const char *s, const char *pfx)
{
    while (*pfx) {
        if (*s++ != *pfx++) return NULL;
    }
    return s;
}

/* Exact allow-list: /data/data/... or /data/user/0/... followed by one of
   files/log/wr.log[.<leaf>], files/log/wr-<leaf>.log,
   files/BusReport/wr-BusReport.log[.<leaf>], app_bugly/sys_log_<leaf>.txt. */
static int is_weread_blocked_log_path(const char *path)
{
    static const char *const roots[] = {
        "/data/data/com.tencent.weread.eink/",
        "/data/user/0/com.tencent.weread.eink/",
    };
    int r;
    if (!path) return 0;
    for (r = 0; r < 2; r++) {
        const char *rel = kobo_after_prefix(path, roots[r]);
        const char *p;
        int n;
        if (!rel) continue;
        p = kobo_after_prefix(rel, "files/log/wr.log");
        if (p) {
            if (*p == 0) return 1;
            if (*p == '.') return kobo_log_leaf_ok(p + 1, kobo_span_len(p + 1));
            continue;
        }
        p = kobo_after_prefix(rel, "files/log/wr-");
        if (p) {
            n = kobo_span_len(p);
            if (n > 4 && kobo_span_eq(p + n - 4, ".log", 4) &&
                kobo_log_leaf_ok(p, n - 4))
                return 1;
            continue;
        }
        p = kobo_after_prefix(rel, "files/BusReport/wr-BusReport.log");
        if (p) {
            if (*p == 0) return 1;
            if (*p == '.') return kobo_log_leaf_ok(p + 1, kobo_span_len(p + 1));
            continue;
        }
        p = kobo_after_prefix(rel, "app_bugly/sys_log_");
        if (p) {
            n = kobo_span_len(p);
            if (n > 4 && kobo_span_eq(p + n - 4, ".txt", 4) &&
                kobo_log_leaf_ok(p, n - 4))
                return 1;
            continue;
        }
    }
    return 0;
}

/* Only a plain write-only open: O_RDONLY/O_RDWR, O_EXCL, O_NOFOLLOW,
   O_DIRECTORY, O_TMPFILE, O_SYNC and any unknown flag must fall through. */
static int is_weread_log_redirect_flags(int flags)
{
    const int allowed = ARM_O_ACCMODE | ARM_O_CREAT | ARM_O_TRUNC |
        ARM_O_APPEND | ARM_O_CLOEXEC | ARM_O_LARGEFILE | ARM_O_NONBLOCK;
    return (flags & ARM_O_ACCMODE) == ARM_O_WRONLY && (flags & ~allowed) == 0;
}

#ifdef __arm__
int open(const char *path, int flags, ...);
int open64(const char *path, int flags, ...);
int openat(int dirfd, const char *path, int flags, ...);
int openat64(int dirfd, const char *path, int flags, ...);
int __open_2(const char *path, int flags);
int __openat_2(int dirfd, const char *path, int flags);

typedef int (*kobo_open_fn)(const char *, int, ...);
typedef int (*kobo_openat_fn)(int, const char *, int, ...);
typedef int (*kobo_open_2_fn)(const char *, int);
typedef int (*kobo_openat_2_fn)(int, const char *, int);

static kobo_open_fn next_open;
static kobo_open_fn next_open64;
static kobo_openat_fn next_openat;
static kobo_openat_fn next_openat64;
static kobo_open_2_fn next___open_2;
static kobo_openat_2_fn next___openat_2;

/* Resolve every next_* exactly once, before any app code runs. Calling dlsym
   lazily inside open* would recurse through the dynamic linker (which opens
   files) and can deadlock on Bionic's loader lock. */
__attribute__((constructor)) static void kobo_resolve_open_symbols(void)
{
    void *fn;
    fn = dlsym(RTLD_NEXT, "open");
    if (fn && fn != (void *)open)
        __atomic_store_n(&next_open, (kobo_open_fn)fn, __ATOMIC_RELEASE);
    fn = dlsym(RTLD_NEXT, "open64");
    if (fn && fn != (void *)open64)
        __atomic_store_n(&next_open64, (kobo_open_fn)fn, __ATOMIC_RELEASE);
    fn = dlsym(RTLD_NEXT, "openat");
    if (fn && fn != (void *)openat)
        __atomic_store_n(&next_openat, (kobo_openat_fn)fn, __ATOMIC_RELEASE);
    fn = dlsym(RTLD_NEXT, "openat64");
    if (fn && fn != (void *)openat64)
        __atomic_store_n(&next_openat64, (kobo_openat_fn)fn, __ATOMIC_RELEASE);
    fn = dlsym(RTLD_NEXT, "__open_2");
    if (fn && fn != (void *)__open_2)
        __atomic_store_n(&next___open_2, (kobo_open_2_fn)fn, __ATOMIC_RELEASE);
    fn = dlsym(RTLD_NEXT, "__openat_2");
    if (fn && fn != (void *)__openat_2)
        __atomic_store_n(&next___openat_2, (kobo_openat_2_fn)fn, __ATOMIC_RELEASE);
}

/* O_TMPFILE embeds O_DIRECTORY, so test the full mask instead of the bit. */
static int needs_mode(int flags)
{
    return (flags & ARM_O_CREAT) != 0 ||
           (flags & ARM_O_TMPFILE) == ARM_O_TMPFILE;
}

static int kobo_redirect_log_open(const char *path, int flags)
{
    /* Cheap pure checks first: other processes never pay the is_weread_proc()
       cmdline read for a path that is not one of WeRead's log files. */
    return path && path[0] == '/' && is_weread_log_redirect_flags(flags) &&
           is_weread_blocked_log_path(path) && is_weread_proc();
}

static int kobo_redirect_log_fd(int flags)
{
    return raw_open("/dev/null", ARM_O_WRONLY | (flags & ARM_O_CLOEXEC), 0);
}

int open(const char *path, int flags, ...)
{
    va_list ap;
    unsigned int mode;
    kobo_open_fn fn;
    if (needs_mode(flags)) {
        va_start(ap, flags);
        mode = va_arg(ap, unsigned int);
        va_end(ap);
    } else {
        mode = 0;
    }
    if (kobo_redirect_log_open(path, flags)) {
        int r = kobo_redirect_log_fd(flags);
        if (r >= 0) return r;
    }
    fn = __atomic_load_n(&next_open, __ATOMIC_ACQUIRE);
    if (fn) return fn(path, flags, mode);
    return raw_openat(AT_FDCWD, path, flags, mode);
}

int open64(const char *path, int flags, ...)
{
    va_list ap;
    unsigned int mode;
    kobo_open_fn fn;
    if (needs_mode(flags)) {
        va_start(ap, flags);
        mode = va_arg(ap, unsigned int);
        va_end(ap);
    } else {
        mode = 0;
    }
    if (kobo_redirect_log_open(path, flags)) {
        int r = kobo_redirect_log_fd(flags);
        if (r >= 0) return r;
    }
    fn = __atomic_load_n(&next_open64, __ATOMIC_ACQUIRE);
    if (fn) return fn(path, flags, mode);
    return raw_openat(AT_FDCWD, path, flags, mode);
}

int openat(int dirfd, const char *path, int flags, ...)
{
    va_list ap;
    unsigned int mode;
    kobo_openat_fn fn;
    if (needs_mode(flags)) {
        va_start(ap, flags);
        mode = va_arg(ap, unsigned int);
        va_end(ap);
    } else {
        mode = 0;
    }
    if (kobo_redirect_log_open(path, flags)) {
        int r = kobo_redirect_log_fd(flags);
        if (r >= 0) return r;
    }
    fn = __atomic_load_n(&next_openat, __ATOMIC_ACQUIRE);
    if (fn) return fn(dirfd, path, flags, mode);
    return raw_openat(dirfd, path, flags, mode);
}

int openat64(int dirfd, const char *path, int flags, ...)
{
    va_list ap;
    unsigned int mode;
    kobo_openat_fn fn;
    if (needs_mode(flags)) {
        va_start(ap, flags);
        mode = va_arg(ap, unsigned int);
        va_end(ap);
    } else {
        mode = 0;
    }
    if (kobo_redirect_log_open(path, flags)) {
        int r = kobo_redirect_log_fd(flags);
        if (r >= 0) return r;
    }
    fn = __atomic_load_n(&next_openat64, __ATOMIC_ACQUIRE);
    if (fn) return fn(dirfd, path, flags, mode);
    return raw_openat(dirfd, path, flags, mode);
}

/* Fixed-arity FORTIFY entry points: only calls that need a mode (O_CREAT or
   O_TMPFILE) bypass redirection and forward, so Bionic's FORTIFY abort for a
   missing mode is preserved exactly. Mode-less calls may be redirected. */
int __open_2(const char *path, int flags)
{
    kobo_open_2_fn fn = __atomic_load_n(&next___open_2, __ATOMIC_ACQUIRE);
    if (needs_mode(flags)) {
        if (fn) return fn(path, flags);
        __builtin_trap();
    }
    if (kobo_redirect_log_open(path, flags)) {
        int r = kobo_redirect_log_fd(flags);
        if (r >= 0) return r;
    }
    if (fn) return fn(path, flags);
    return raw_openat(AT_FDCWD, path, flags, 0);
}

int __openat_2(int dirfd, const char *path, int flags)
{
    kobo_openat_2_fn fn = __atomic_load_n(&next___openat_2, __ATOMIC_ACQUIRE);
    if (needs_mode(flags)) {
        if (fn) return fn(dirfd, path, flags);
        __builtin_trap();
    }
    if (kobo_redirect_log_open(path, flags)) {
        int r = kobo_redirect_log_fd(flags);
        if (r >= 0) return r;
    }
    if (fn) return fn(dirfd, path, flags);
    return raw_openat(dirfd, path, flags, 0);
}
#endif /* __arm__ */

static int read_small_file(const char *path, char *buf, int sz)
{
    int fd = raw_open(path, 0, 0);
    if (fd < 0) return -1;
    long n = read(fd, buf, (size_t)(sz - 1));
    close(fd);
    if (n < 0) n = 0;
    buf[n] = 0;
    return (int)n;
}

static int parse_uint(const char *s)
{
    int v = 0;
    while (*s >= '0' && *s <= '9') {
        v = v * 10 + (*s - '0');
        s++;
    }
    return v;
}

static __attribute__((unused)) int read_mem_available_kb(void)
{
    char buf[1024];
    int n = read_small_file("/proc/meminfo", buf, sizeof(buf));
    if (n <= 0) return 999999;
    const char *p = buf;
    while (*p) {
        if (str_starts(p, "MemAvailable:")) {
            p += 13;
            while (*p == ' ' || *p == '\t') p++;
            return parse_uint(p);
        }
        while (*p && *p != '\n') p++;
        if (*p == '\n') p++;
    }
    return 999999;
}

/* LLVM folds the short str_starts() comparisons in tune_weread_threads() into
   immediate constants, so keep one readable copy of the live policy in .rodata:
   `strings libkobo_madvise.so` then documents exactly which threads are demoted
   on the device without needing the matching source tree. */
static const char kobo_thread_policy[] __attribute__((used)) =
    "autoflush|Bugly-|BuglyThread|BUGLY_|WRTimeReport|RMonitor|Beacon|TPNS|Profile Saver|glide-|WRNetworkPool|MPool|"
    "OkHttp|RxIoScheduler|RxComputation|WRLowPriorityPo|Jit thread pool|WRCommonPool|TypeSetting";

static void tune_weread_threads(void)
{
    void *d = opendir("/proc/self/task");
    if (!d) return;
    struct kobo_dirent *ent;
    char path[64], comm[32];
    while ((ent = (struct kobo_dirent *)readdir(d)) != NULL) {
        if (ent->d_name[0] < '1' || ent->d_name[0] > '9')
            continue;
        int k = 0;
        const char *a = "/proc/self/task/";
        while (*a) path[k++] = *a++;
        for (const char *s = ent->d_name; *s && k < 48; ) path[k++] = *s++;
        a = "/comm";
        while (*a) path[k++] = *a++;
        path[k] = 0;
        if (read_small_file(path, comm, sizeof(comm)) <= 0)
            continue;
        unsigned int tid = (unsigned int)parse_uint(ent->d_name);
        if (tid == 0) continue;
        if (str_starts(comm, "autoflush") || str_starts(comm, "Bugly-") ||
            str_starts(comm, "BuglyThread") || str_starts(comm, "BUGLY_") ||
            str_starts(comm, "WRTimeReport") || str_starts(comm, "RMonitor") ||
            str_starts(comm, "Beacon") || str_starts(comm, "TPNS")) {
            /* Write-attribution tracing: autoflush caused 100% of pre-frame I/O
               overlaps during page turns; Bugly-ThreadMon writes bugly_db_ rows and
               WRTimeReport syncs KV report logs. Live Android 7.1 caught
               Bugly-ThreadMon at nice 0 because the old "BuglyThread" prefix never
               matched its hyphenated comm. BUGLY_/RMonitor/Beacon/TPNS are the
               crash/APM/analytics uploaders that wake on the same log batches.
               Keep all of them at the lowest priority so they never compete with
               UI/TypeSetting on the single core. */
            setpriority(PRIO_PROCESS, tid, 19);
        } else if (str_starts(comm, "Profile Saver")) {
            /* ART Profile Saver fsyncs primary.prof for up to 1.4s; demote below
               UI and reader work without starving it completely. */
            setpriority(PRIO_PROCESS, tid, 15);
        } else if (str_starts(comm, "glide-")) {
            /* Glide disk/source/active/anim workers decode and upload images.
               Nice 14 keeps them above telemetry writers but far below UI and
               TypeSetting so page turns are never blocked behind image work. */
            setpriority(PRIO_PROCESS, tid, 14);
        } else if (str_starts(comm, "WRNetworkPool") || str_starts(comm, "MPool") ||
                   str_starts(comm, "OkHttp") || str_starts(comm, "RxIoScheduler") ||
                   str_starts(comm, "RxComputation") || str_starts(comm, "WRLowPriorityPo")) {
            /* Network, image and Rx schedulers share nice 12: they still make
               progress while UI (0), TypeSetting (1) and WRCommonPool (6) win. */
            setpriority(PRIO_PROCESS, tid, 12);
        } else if (str_starts(comm, "Jit thread pool")) {
            /* Nougat ART runs its Jit thread pool at nice 9
               (kJitPoolThreadPthreadPriority), not at UI priority. Nudging it to
               nice 10 keeps it strictly below UI (0), TypeSetting (1) and
               WRCommonPool (6) with minimal JitCodeCache::lock_ inversion risk,
               while JIT/usejitprofiles stay enabled for speed-profile collection. */
            setpriority(PRIO_PROCESS, tid, 10);
        } else if (str_starts(comm, "WRCommonPool")) {
            /* WeRead creates WRCommonPool at THREAD_PRIORITY_BACKGROUND (nice 10), yet runs
               PageCursorWindow.preFillWindow() and SQLiteConnectionPool work on it while holding
               monitors that the UI thread acquires on page turns (causing 686ms priority-inversion
               stalls on single-core Cortex-A9). Nice 6 releases those locks promptly while still
               yielding to UI (0) and TypeSetting (1), and stays above all background pools (12-19). */
            setpriority(PRIO_PROCESS, tid, 6);
        } else if (str_starts(comm, "TypeSetting")) {
            /* Nice 1 keeps typesetting just below UI (0) so active page draws are never
               preempted, while chapter jumps still get 100% CPU the moment UI sleeps. */
            setpriority(PRIO_PROCESS, tid, 1);
        }
    }
    closedir(d);
}

/* Minimal JNI 1.1+ vtable helpers (ABI-fixed slot indices, zero external headers). */
typedef void *jobj;
typedef void ***JNIEnvPtr;
typedef void ***JavaVMPtr;

static void jni_clear_exc(JNIEnvPtr e)
{
    uint8_t (*exc_chk)(JNIEnvPtr) = (uint8_t (*)(JNIEnvPtr))((*e)[228]);
    void (*exc_clr)(JNIEnvPtr) = (void (*)(JNIEnvPtr))((*e)[17]);
    if (exc_chk(e)) exc_clr(e);
}

static const char *defer_webview_pool(JNIEnvPtr e, jobj app)
{
    jobj (*find_cls)(JNIEnvPtr, const char *) = (jobj (*)(JNIEnvPtr, const char *))((*e)[6]);
    jobj (*get_mid)(JNIEnvPtr, jobj, const char *, const char *) = (jobj (*)(JNIEnvPtr, jobj, const char *, const char *))((*e)[33]);
    jobj (*call_obj)(JNIEnvPtr, jobj, jobj, ...) = (jobj (*)(JNIEnvPtr, jobj, jobj, ...))((*e)[34]);
    jobj (*get_sfid)(JNIEnvPtr, jobj, const char *, const char *) = (jobj (*)(JNIEnvPtr, jobj, const char *, const char *))((*e)[144]);
    uint8_t (*get_sbool)(JNIEnvPtr, jobj, jobj) = (uint8_t (*)(JNIEnvPtr, jobj, jobj))((*e)[146]);
    void (*set_sbool)(JNIEnvPtr, jobj, jobj, uint8_t) = (void (*)(JNIEnvPtr, jobj, jobj, uint8_t))((*e)[155]);
    jobj (*new_str)(JNIEnvPtr, const char *) = (jobj (*)(JNIEnvPtr, const char *))((*e)[167]);

    jobj ctx = find_cls(e, "android/content/Context");
    jobj m_cl = ctx ? get_mid(e, ctx, "getClassLoader", "()Ljava/lang/ClassLoader;") : NULL;
    if (!m_cl) return "no_get_cl";
    jobj cl = call_obj(e, app, m_cl);
    jni_clear_exc(e);
    if (!cl) return "cl_null";

    jobj cl_cls = find_cls(e, "java/lang/ClassLoader");
    jobj m_load = cl_cls ? get_mid(e, cl_cls, "loadClass", "(Ljava/lang/String;)Ljava/lang/Class;") : NULL;
    if (!m_load) return "no_load_cls";
    jobj s_name = new_str(e, "com.tencent.weread.WRWebViewPool");
    if (!s_name) return "no_str";
    jobj pool = call_obj(e, cl, m_load, s_name);
    jni_clear_exc(e);
    if (!pool) return "pool_missing";

    jobj f_inited = get_sfid(e, pool, "isInited", "Z");
    jni_clear_exc(e);
    if (!f_inited) return "no_isInited";
    if (get_sbool(e, pool, f_inited)) return "too_late";
    set_sbool(e, pool, f_inited, 1);
    return "deferred";
}

static __attribute__((unused)) int read_self_rss_kb(void)
{
    char buf[1024];
    int n = read_small_file("/proc/self/status", buf, sizeof(buf));
    if (n <= 0) return -1;
    const char *p = buf;
    while (*p) {
        if (str_starts(p, "VmRSS:")) {
            p += 6;
            while (*p == ' ' || *p == '\t') p++;
            return parse_uint(p);
        }
        while (*p && *p != '\n') p++;
        if (*p == '\n') p++;
    }
    return -1;
}

static void lower_seg_worker_priorities(void)
{
    unsigned int self_pid = (unsigned int)getpid();
    void *d = opendir("/proc/self/task");
    if (!d) return;
    struct kobo_dirent *ent;
    char path[64], comm[32];
    while ((ent = (struct kobo_dirent *)readdir(d)) != NULL) {
        if (ent->d_name[0] < '1' || ent->d_name[0] > '9')
            continue;
        unsigned int tid = (unsigned int)parse_uint(ent->d_name);
        if (tid == 0 || tid == self_pid)
            continue;
        int k = 0;
        const char *a = "/proc/self/task/";
        while (*a) path[k++] = *a++;
        for (const char *s = ent->d_name; *s && k < 48; ) path[k++] = *s++;
        a = "/comm";
        while (*a) path[k++] = *a++;
        path[k] = 0;
        if (read_small_file(path, comm, sizeof(comm)) <= 0)
            continue;
        if (str_starts(comm, "Binder:") || str_starts(comm, "HeapTaskDaemon")
                || str_starts(comm, "Finalizer") || str_starts(comm, "ReferenceQueue")
                || str_starts(comm, "Signal Catcher") || str_starts(comm, "JDWP"))
            continue;
        /* Let UI work take precedence while :seg background workers retain CPU time. */
        setpriority(PRIO_PROCESS, tid, 12);
    }
    closedir(d);
}

static __attribute__((unused)) void jni_trim_heap(JNIEnvPtr e)
{
    jobj (*find_cls)(JNIEnvPtr, const char *) = (jobj (*)(JNIEnvPtr, const char *))((*e)[6]);
    jobj (*get_smid)(JNIEnvPtr, jobj, const char *, const char *) = (jobj (*)(JNIEnvPtr, jobj, const char *, const char *))((*e)[113]);
    jobj (*call_sobj)(JNIEnvPtr, jobj, jobj, ...) = (jobj (*)(JNIEnvPtr, jobj, jobj, ...))((*e)[114]);
    jobj (*get_mid)(JNIEnvPtr, jobj, const char *, const char *) = (jobj (*)(JNIEnvPtr, jobj, const char *, const char *))((*e)[33]);
    void (*call_void)(JNIEnvPtr, jobj, jobj, ...) = (void (*)(JNIEnvPtr, jobj, jobj, ...))((*e)[61]);

    jobj vmr = find_cls(e, "dalvik/system/VMRuntime");
    if (!vmr) { jni_clear_exc(e); return; }
    jobj m_get = get_smid(e, vmr, "getRuntime", "()Ldalvik/system/VMRuntime;");
    jobj m_gc = get_mid(e, vmr, "concurrentGC", "()V");
    jobj m_trim = get_mid(e, vmr, "trimHeap", "()V");
    if (!m_get || !m_trim) { jni_clear_exc(e); return; }
    jobj rt = call_sobj(e, vmr, m_get);
    jni_clear_exc(e);
    if (rt) {
        if (m_gc) {
            call_void(e, rt, m_gc);
            jni_clear_exc(e);
        }
        call_void(e, rt, m_trim);
        jni_clear_exc(e);
    }
}

static const char *load_weread_opt_jar(JNIEnvPtr e, jobj app, const char *proc_name)
{
    jobj (*find_cls)(JNIEnvPtr, const char *) = (jobj (*)(JNIEnvPtr, const char *))((*e)[6]);
    jobj (*new_obj)(JNIEnvPtr, jobj, jobj, ...) = (jobj (*)(JNIEnvPtr, jobj, jobj, ...))((*e)[28]);
    jobj (*get_mid)(JNIEnvPtr, jobj, const char *, const char *) = (jobj (*)(JNIEnvPtr, jobj, const char *, const char *))((*e)[33]);
    jobj (*call_obj)(JNIEnvPtr, jobj, jobj, ...) = (jobj (*)(JNIEnvPtr, jobj, jobj, ...))((*e)[34]);
    jobj (*get_smid)(JNIEnvPtr, jobj, const char *, const char *) = (jobj (*)(JNIEnvPtr, jobj, const char *, const char *))((*e)[113]);
    void (*call_svoid)(JNIEnvPtr, jobj, jobj, ...) = (void (*)(JNIEnvPtr, jobj, jobj, ...))((*e)[141]);
    jobj (*new_str)(JNIEnvPtr, const char *) = (jobj (*)(JNIEnvPtr, const char *))((*e)[167]);

    int fd = raw_open("/system/framework/kobo-weread-opt.jar", 0, 0);
    if (fd < 0) return "jar_missing";
    close(fd);

    jobj ctx = find_cls(e, "android/content/Context");
    jobj m_cl = ctx ? get_mid(e, ctx, "getClassLoader", "()Ljava/lang/ClassLoader;") : NULL;
    jobj m_cc = ctx ? get_mid(e, ctx, "getCodeCacheDir", "()Ljava/io/File;") : NULL;
    if (!m_cl || !m_cc) { jni_clear_exc(e); return "no_ctx_methods"; }
    jobj parent_cl = call_obj(e, app, m_cl);
    jobj cc_dir = call_obj(e, app, m_cc);
    jni_clear_exc(e);
    if (!parent_cl || !cc_dir) return "null_cl_or_cc";

    jobj file_cls = find_cls(e, "java/io/File");
    jobj m_path = file_cls ? get_mid(e, file_cls, "getAbsolutePath", "()Ljava/lang/String;") : NULL;
    if (!m_path) { jni_clear_exc(e); return "no_file_path"; }
    jobj opt_dir = call_obj(e, cc_dir, m_path);
    jni_clear_exc(e);
    if (!opt_dir) return "null_opt_dir";

    jobj dcl_cls = find_cls(e, "dalvik/system/DexClassLoader");
    jobj dcl_init = dcl_cls ? get_mid(e, dcl_cls, "<init>", "(Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/ClassLoader;)V") : NULL;
    jobj dcl_load = dcl_cls ? get_mid(e, dcl_cls, "loadClass", "(Ljava/lang/String;)Ljava/lang/Class;") : NULL;
    if (!dcl_init || !dcl_load) { jni_clear_exc(e); return "no_dcl"; }

    jobj s_jar = new_str(e, "/system/framework/kobo-weread-opt.jar");
    jobj dcl = new_obj(e, dcl_cls, dcl_init, s_jar, opt_dir, NULL, parent_cl);
    jni_clear_exc(e);
    if (!dcl) return "dcl_failed";

    jobj s_cls = new_str(e, "KoboWeReadOpt");
    jobj opt_cls = call_obj(e, dcl, dcl_load, s_cls);
    jni_clear_exc(e);
    if (!opt_cls) return "cls_missing";

    /* Publish the verified NEON blitter state before init() so Java can persist
       kobo-neon.status for post-mortem diagnosis (logcat may already be rotated).
       Neither Java field exists in older JARs: lookup/clear exceptions defensively. */
    if (__atomic_load_n(&neon_blit16_installed, __ATOMIC_ACQUIRE) ||
        __atomic_load_n(&neon_blit_installed, __ATOMIC_ACQUIRE)) {
        jobj (*get_sfid)(JNIEnvPtr, jobj, const char *, const char *) =
            (jobj (*)(JNIEnvPtr, jobj, const char *, const char *))((*e)[144]);
        void (*set_sbool)(JNIEnvPtr, jobj, jobj, uint8_t) =
            (void (*)(JNIEnvPtr, jobj, jobj, uint8_t))((*e)[155]);
        /* The Java reader RGB_565 gate is only armed after the NEON_BLIT16
           self-test has verified both 16-bit blitters bit-for-bit. */
        if (__atomic_load_n(&neon_blit16_installed, __ATOMIC_ACQUIRE)) {
            jobj f_ready = get_sfid(e, opt_cls, "neonBlit16Ready", "Z");
            jni_clear_exc(e);
            if (f_ready) set_sbool(e, opt_cls, f_ready, 1);
            jni_clear_exc(e);
        }
        if (__atomic_load_n(&neon_blit_installed, __ATOMIC_ACQUIRE)) {
            jobj f_blit = get_sfid(e, opt_cls, "neonBlitReady", "Z");
            jni_clear_exc(e);
            if (f_blit) set_sbool(e, opt_cls, f_blit, 1);
            jni_clear_exc(e);
        }
    }

    jobj m_init = get_smid(e, opt_cls, "init", "(Landroid/app/Application;Ljava/lang/String;)V");
    jni_clear_exc(e);
    if (!m_init) return "no_init_method";

    jobj s_proc = new_str(e, proc_name);
    call_svoid(e, opt_cls, m_init, app, s_proc);
    jni_clear_exc(e);
    return "loaded";
}

static void configure_weread_art_heap(const char *proc, int (*say)(int, const char *, const char *, ...));

static void *weread_seg_opt_thread(void *unused)
{
    (void)unused;
    void *log = dlopen("liblog.so", RTLD_LAZY);
    int (*say)(int, const char *, const char *, ...) =
        log ? (int (*)(int, const char *, const char *, ...))dlsym(log, "__android_log_print") : NULL;

    /* Apply the tight :seg ART heap (4m-8m, 0.78, 56m cap) with concurrent CMS GC */
    configure_weread_art_heap("seg", say);

    int (*get_vms)(JavaVMPtr *, int, int *) =
        (int (*)(JavaVMPtr *, int, int *))dlsym((void *)-2L, "JNI_GetCreatedJavaVMs");
    if (!get_vms) {
        void *art = dlopen("/system/lib/libart.so", RTLD_LAZY);
        if (!art) art = dlopen("libart.so", RTLD_LAZY);
        if (art) get_vms = (int (*)(JavaVMPtr *, int, int *))dlsym(art, "JNI_GetCreatedJavaVMs");
    }
    JavaVMPtr vm = NULL;
    JNIEnvPtr env = NULL;
    int nvms = 0;
    if (get_vms && get_vms(&vm, 1, &nvms) == 0 && nvms >= 1 && vm) {
        int (*attach)(JavaVMPtr, void **, void *) = (int (*)(JavaVMPtr, void **, void *))((*vm)[7]);
        if (attach(vm, (void **)&env, NULL) == 0 && env) {
            jobj (*find_cls)(JNIEnvPtr, const char *) = (jobj (*)(JNIEnvPtr, const char *))((*env)[6]);
            jobj (*get_smid)(JNIEnvPtr, jobj, const char *, const char *) = (jobj (*)(JNIEnvPtr, jobj, const char *, const char *))((*env)[113]);
            jobj (*call_sobj)(JNIEnvPtr, jobj, jobj, ...) = (jobj (*)(JNIEnvPtr, jobj, jobj, ...))((*env)[114]);
            jobj at = find_cls(env, "android/app/ActivityThread");
            jobj m_cur = at ? get_smid(env, at, "currentApplication", "()Landroid/app/Application;") : NULL;
            jobj app = NULL;
            for (int i = 0; m_cur && i < 400 && !app; i++) {
                app = call_sobj(env, at, m_cur);
                jni_clear_exc(env);
                if (!app) usleep(15000);
            }
            if (app) {
                const char *r = load_weread_opt_jar(env, app, "com.tencent.weread.eink:seg");
                if (say) say(4, "KoboWeRead", "SEG_OPT_JAR result=%s", r);
            }
            /* Detach from ART so we do not hold a permanent JNI thread/stack while sleeping. */
            ((int (*)(JavaVMPtr))((*vm)[5]))(vm);
        }
    }
    if (say) say(4, "KoboWeRead", "SEG_OPT ready env=%p", (void *)env);

    int ticks = 0;
    for (;;) {
        lower_seg_worker_priorities();
        int step = (ticks < 10) ? 2 : (ticks < 40) ? 10 : 60;
        usleep((unsigned int)step * 1000000u);
        ticks += step;
    }
    return NULL;
}

/* ---- Koboweread: ARM NEON Skia glyph & solid-color row blitters + log fsync skip ---- */
#ifdef __ARM_NEON
typedef void (*kobo_blit_mask_fn)(uint32_t *, size_t, const uint8_t *, size_t, uint32_t, int, int);
static kobo_blit_mask_fn orig_blit_mask = NULL;
static uint32_t (*sk_premultiply)(uint32_t) = NULL;
static int sk_alpha_lane = 3;
static volatile int font_gamma_level = 0;

/* Precomputed E-Ink glyph-edge alpha Gamma LUTs: round(255 * (a / 255)^(1 / g)).
   Only affects Skia A8 glyph masks (text), leaving images, covers, and gray UI untouched. */
static const uint8_t font_gamma_lut[3][256] = {
    /* level 1: gamma=1.30 (轻度) */
    {
          0,   4,   6,   8,  10,  12,  14,  16,  18,  19,  21,  23,  24,  26,  27,  29,
         30,  32,  33,  35,  36,  37,  39,  40,  41,  43,  44,  45,  47,  48,  49,  50,
         52,  53,  54,  55,  57,  58,  59,  60,  61,  63,  64,  65,  66,  67,  68,  69,
         71,  72,  73,  74,  75,  76,  77,  78,  79,  81,  82,  83,  84,  85,  86,  87,
         88,  89,  90,  91,  92,  93,  94,  95,  96,  97,  98,  99, 100, 102, 103, 104,
        105, 106, 107, 108, 109, 110, 111, 112, 112, 113, 114, 115, 116, 117, 118, 119,
        120, 121, 122, 123, 124, 125, 126, 127, 128, 129, 130, 131, 132, 133, 134, 134,
        135, 136, 137, 138, 139, 140, 141, 142, 143, 144, 145, 146, 146, 147, 148, 149,
        150, 151, 152, 153, 154, 155, 155, 156, 157, 158, 159, 160, 161, 162, 163, 163,
        164, 165, 166, 167, 168, 169, 170, 170, 171, 172, 173, 174, 175, 176, 176, 177,
        178, 179, 180, 181, 182, 182, 183, 184, 185, 186, 187, 188, 188, 189, 190, 191,
        192, 193, 193, 194, 195, 196, 197, 198, 198, 199, 200, 201, 202, 203, 203, 204,
        205, 206, 207, 207, 208, 209, 210, 211, 212, 212, 213, 214, 215, 216, 216, 217,
        218, 219, 220, 220, 221, 222, 223, 224, 224, 225, 226, 227, 228, 228, 229, 230,
        231, 232, 232, 233, 234, 235, 236, 236, 237, 238, 239, 239, 240, 241, 242, 243,
        243, 244, 245, 246, 246, 247, 248, 249, 250, 250, 251, 252, 253, 253, 254, 255,
    },
    /* level 2: gamma=1.55 (适中) */
    {
          0,   7,  11,  15,  17,  20,  23,  25,  27,  29,  32,  34,  35,  37,  39,  41,
         43,  44,  46,  48,  49,  51,  52,  54,  56,  57,  58,  60,  61,  63,  64,  65,
         67,  68,  69,  71,  72,  73,  75,  76,  77,  78,  80,  81,  82,  83,  84,  86,
         87,  88,  89,  90,  91,  93,  94,  95,  96,  97,  98,  99, 100, 101, 102, 103,
        105, 106, 107, 108, 109, 110, 111, 112, 113, 114, 115, 116, 117, 118, 119, 120,
        121, 122, 123, 124, 125, 126, 126, 127, 128, 129, 130, 131, 132, 133, 134, 135,
        136, 137, 138, 138, 139, 140, 141, 142, 143, 144, 145, 146, 146, 147, 148, 149,
        150, 151, 152, 153, 153, 154, 155, 156, 157, 158, 158, 159, 160, 161, 162, 163,
        163, 164, 165, 166, 167, 168, 168, 169, 170, 171, 172, 172, 173, 174, 175, 176,
        176, 177, 178, 179, 180, 180, 181, 182, 183, 183, 184, 185, 186, 186, 187, 188,
        189, 190, 190, 191, 192, 193, 193, 194, 195, 196, 196, 197, 198, 199, 199, 200,
        201, 201, 202, 203, 204, 204, 205, 206, 207, 207, 208, 209, 209, 210, 211, 212,
        212, 213, 214, 214, 215, 216, 217, 217, 218, 219, 219, 220, 221, 222, 222, 223,
        224, 224, 225, 226, 226, 227, 228, 228, 229, 230, 230, 231, 232, 233, 233, 234,
        235, 235, 236, 237, 237, 238, 239, 239, 240, 241, 241, 242, 243, 243, 244, 245,
        245, 246, 247, 247, 248, 249, 249, 250, 250, 251, 252, 252, 253, 254, 254, 255,
    },
    /* level 3: gamma=1.85 (浓郁) */
    {
          0,  13,  19,  23,  27,  30,  34,  37,  39,  42,  44,  47,  49,  51,  53,  55,
         57,  59,  61,  63,  64,  66,  68,  69,  71,  73,  74,  76,  77,  79,  80,  82,
         83,  84,  86,  87,  89,  90,  91,  92,  94,  95,  96,  97,  99, 100, 101, 102,
        103, 105, 106, 107, 108, 109, 110, 111, 112, 113, 115, 116, 117, 118, 119, 120,
        121, 122, 123, 124, 125, 126, 127, 128, 129, 130, 131, 132, 133, 133, 134, 135,
        136, 137, 138, 139, 140, 141, 142, 143, 143, 144, 145, 146, 147, 148, 149, 150,
        150, 151, 152, 153, 154, 155, 155, 156, 157, 158, 159, 159, 160, 161, 162, 163,
        163, 164, 165, 166, 167, 167, 168, 169, 170, 170, 171, 172, 173, 173, 174, 175,
        176, 176, 177, 178, 179, 179, 180, 181, 182, 182, 183, 184, 184, 185, 186, 187,
        187, 188, 189, 189, 190, 191, 191, 192, 193, 193, 194, 195, 196, 196, 197, 198,
        198, 199, 200, 200, 201, 202, 202, 203, 204, 204, 205, 205, 206, 207, 207, 208,
        209, 209, 210, 211, 211, 212, 213, 213, 214, 214, 215, 216, 216, 217, 218, 218,
        219, 219, 220, 221, 221, 222, 222, 223, 224, 224, 225, 225, 226, 227, 227, 228,
        228, 229, 230, 230, 231, 231, 232, 233, 233, 234, 234, 235, 235, 236, 237, 237,
        238, 238, 239, 239, 240, 241, 241, 242, 242, 243, 243, 244, 245, 245, 246, 246,
        247, 247, 248, 248, 249, 250, 250, 251, 251, 252, 252, 253, 253, 254, 254, 255,
    },
};

static void refresh_font_gamma(void)
{
    char buf[8];
    int n = read_small_file("/data/local/tmp/kobo-font-gamma", buf, sizeof(buf));
    if (n > 0 && buf[0] >= '0' && buf[0] <= '3') {
        font_gamma_level = buf[0] - '0';
    } else {
        font_gamma_level = 0;
    }
}

static inline uint8x8_t k_mul255(uint8x8_t x, uint8x8_t y)
{
    return vshrn_n_u16(vaddw_u8(vmull_u8(x, y), x), 8);
}

static inline uint8_t k_mul255s(uint8_t x, uint8_t y)
{
    return (uint8_t)((x * y + x) >> 8);
}

static void neon_blit_mask(uint32_t *dst, size_t dstRB, const uint8_t *mask, size_t maskRB,
                           uint32_t color, int w, int h)
{
    static unsigned int fg_ticks = 0;
    if ((++fg_ticks & 4095u) == 0u) refresh_font_gamma();
    int glvl = font_gamma_level;
    const uint8_t *glut = (glvl >= 1 && glvl <= 3) ? font_gamma_lut[glvl - 1] : NULL;
    int mode = (color == 0xFF000000u) ? 0 : ((color >> 24) == 0xFFu) ? 1 : 2;
    uint32_t pm = sk_premultiply(color);
    const uint32x4_t pm_v = vdupq_n_u32(pm);
    uint8_t s[4];
    for (int k = 0; k < 4; k++) s[k] = (uint8_t)(pm >> (8 * k));
    const uint8x8_t ff = vdup_n_u8(255);
    for (; h > 0; h--, dst = (uint32_t *)((char *)dst + dstRB), mask += maskRB) {
        int x = 0;
        for (; x + 8 <= w; x += 8) {
            /* Constant-size builtin copies lower to two ARMv7 ldr instructions
               (never a libc memcpy call) and stay fully defined for unaligned
               mask pointers, so the mask test needs no NEON->ARM VMOV (a
               Cortex-A9 VMOV from a D register costs ~20 cycles). 0x00 leaves
               dst untouched (the gamma LUT maps 0 to 0) and, except in the
               translucent mode, 0xFF overwrites dst with the premultiplied color
               (the LUT maps 255 to 255). */
            const uint8_t *mp = mask + x;
            uint32_t m0, m1;
            __builtin_memcpy(&m0, mp, 4);
            __builtin_memcpy(&m1, mp + 4, 4);
            if ((m0 | m1) == 0u) continue;
            if ((m0 & m1) == 0xFFFFFFFFu && mode != 2) {
                vst1q_u32(dst + x, pm_v);
                vst1q_u32(dst + x + 4, pm_v);
                continue;
            }
            uint8x8_t aa;
            if (glut) {
                uint8_t mg[8];
                for (int k = 0; k < 8; k++) mg[k] = glut[mp[k]];
                aa = vld1_u8(mg);
            } else {
                aa = vld1_u8(mp);
            }
            uint8x8x4_t d = vld4_u8((const uint8_t *)(dst + x));
            if (mode == 0) {
                uint8x8_t inv = vsub_u8(ff, aa);
                for (int k = 0; k < 4; k++) d.val[k] = k_mul255(d.val[k], inv);
                d.val[sk_alpha_lane] = vadd_u8(d.val[sk_alpha_lane], aa);
            } else {
                uint8x8_t left[4], inv;
                for (int k = 0; k < 4; k++) left[k] = k_mul255(vdup_n_u8(s[k]), aa);
                inv = vsub_u8(ff, mode == 1 ? aa : left[sk_alpha_lane]);
                for (int k = 0; k < 4; k++) d.val[k] = vadd_u8(left[k], k_mul255(d.val[k], inv));
            }
            vst4_u8((uint8_t *)(dst + x), d);
        }
        for (; x < w; x++) {
            uint8_t ma = mask[x];
            if (ma == 0) continue;
            uint8_t *p = (uint8_t *)(dst + x), aa = glut ? glut[ma] : ma, inv, left[4];
            if (mode == 0) {
                inv = (uint8_t)(255 - aa);
                for (int k = 0; k < 4; k++) p[k] = k_mul255s(p[k], inv);
                p[sk_alpha_lane] = (uint8_t)(p[sk_alpha_lane] + aa);
                continue;
            }
            for (int k = 0; k < 4; k++) left[k] = k_mul255s(s[k], aa);
            inv = (uint8_t)(255 - (mode == 1 ? aa : left[sk_alpha_lane]));
            for (int k = 0; k < 4; k++) p[k] = (uint8_t)(left[k] + k_mul255s(p[k], inv));
        }
    }
}

static int neon_blit_matches(void)
{
    static uint32_t a[3 * 40], b[3 * 40];
    static uint8_t m[3 * 41];
    static const uint32_t colors[] = {
        0xFF000000u, 0xFF333333u, 0xFF8A5A2Bu, 0x80405060u, 0x20FFFFFFu, 0xFFFFFFFFu
    };
    uint32_t seed = 12345u;
    for (unsigned c = 0; c < sizeof(colors) / sizeof(*colors); c++) {
        for (unsigned i = 0; i < 3 * 41; i++) {
            seed = seed * 1103515245u + 12345u;
            m[i] = (uint8_t)(i % 5 == 0 ? 0 : i % 7 == 0 ? 255 : (seed >> 16));
        }
        /* Explicit 8-byte runs exercise both fast paths bit-for-bit against stock:
           row 0 x=0..7 is all-zero, row 1 x=8..15 is all-0xFF. */
        for (unsigned i = 0; i < 8; i++) m[i] = 0;
        for (unsigned i = 0; i < 8; i++) m[41 + 8 + i] = 0xFF;
        for (unsigned i = 0; i < 3 * 40; i++) {
            seed = seed * 1103515245u + 12345u;
            uint8_t al = (uint8_t)(i % 3 ? 255 : (seed >> 24));
            uint8_t r = (uint8_t)((((seed >> 8) & 255u) * (al + 1u)) >> 8);
            uint8_t g = (uint8_t)((((seed >> 16) & 255u) * (al + 1u)) >> 8);
            uint8_t bl = (uint8_t)(((seed & 255u) * (al + 1u)) >> 8);
            uint8_t px[4] = { r, g, bl, r };
            px[sk_alpha_lane] = al;
            a[i] = b[i] = (uint32_t)px[0] | ((uint32_t)px[1] << 8) | ((uint32_t)px[2] << 16) | ((uint32_t)px[3] << 24);
        }
        orig_blit_mask(a, 40 * 4, m, 41, colors[c], 37, 3);
        neon_blit_mask(b, 40 * 4, m, 41, colors[c], 37, 3);
        for (unsigned i = 0; i < 3 * 40; i++)
            if (a[i] != b[i]) return -(int)(c + 1);
    }
    return 1;
}

static void install_neon_blit(void *skia, int (*say)(int, const char *, const char *, ...))
{
    kobo_blit_mask_fn *slot = (kobo_blit_mask_fn *)dlsym(skia, "_ZN6SkOpts16blit_mask_d32_a8E");
    sk_premultiply = (uint32_t (*)(uint32_t))dlsym(skia, "_Z18SkPreMultiplyColorj");
    if (!slot || !*slot || !sk_premultiply) {
        if (say) say(4, "KoboWeRead", "NEON_BLIT missing_symbols");
        return;
    }
    uint32_t black = sk_premultiply(0xFF000000u);
    for (sk_alpha_lane = 0; sk_alpha_lane < 4 && ((black >> (8 * sk_alpha_lane)) & 0xFFu) != 0xFFu; sk_alpha_lane++);
    if (sk_alpha_lane == 4) {
        if (say) say(4, "KoboWeRead", "NEON_BLIT no_alpha_lane");
        return;
    }
    orig_blit_mask = *slot;
    font_gamma_level = 0;
    int ok = neon_blit_matches();
    if (ok == 1) {
        refresh_font_gamma();
        *slot = neon_blit_mask;
        __atomic_store_n(&neon_blit_installed, 1, __ATOMIC_RELEASE);
    }
    if (say) say(4, "KoboWeRead", "NEON_BLIT %s alpha_lane=%d font_gamma=%d", ok == 1 ? "installed" : "mismatch", sk_alpha_lane, font_gamma_level);
}

/* ---- 16-bit RGB_565 glyph blitters (SkRGB16_Opaque_Blitter / SkRGB16_Blitter) ----
 *
 * SkBlitter_ChooseD565 routes all solid-color RGB_565 text to two vtables:
 *   _ZTV22SkRGB16_Opaque_Blitter  (alpha == 0xFF, stock already NEON)
 *   _ZTV15SkRGB16_Blitter         (0 < alpha < 0xFF, stock scalar)
 * Both derive their per-device state from SkBitmapDevice:
 *   +12 fPixels, +20 fRowBytes (bytes), +48 fExpandedRaw16, +52 fScale (1 + alpha).
 * The 4-level KFB_FONT_GAMMA LUT is applied to A8 mask bytes before blending, so
 * 16-bit text keeps both the stock NEON math and the font darkening. */
struct kobo_sk_irect {
    int32_t fLeft, fTop, fRight, fBottom;
};

struct kobo_sk_mask {
    uint8_t *fImage;
    struct kobo_sk_irect fBounds;
    uint32_t fRowBytes;
    int32_t fFormat;
};

typedef void (*kobo_rgb16_blit_mask_fn)(void *self, const struct kobo_sk_mask *mask,
                                        const struct kobo_sk_irect *clip);
static kobo_rgb16_blit_mask_fn orig_rgb16_opaque_blit_mask = NULL;
static kobo_rgb16_blit_mask_fn orig_rgb16_blit_mask = NULL;

/* SkExpand_rgb_16(): R/B stay in the low 16 bits, G moves to bits 21..26. */
static inline uint32_t kobo_expand_rgb_16(uint32_t c)
{
    return ((c & 0x07E0u) << 16) | (c & 0xF81Fu);
}

static int kobo_rgb16_gamma_level(void)
{
    static unsigned int fg16_ticks = 0;
    if ((++fg16_ticks & 4095u) == 0u) refresh_font_gamma();
    return font_gamma_level;
}

static void neon_rgb16_opaque_core(uint16_t *dst, size_t dst_rb, const uint8_t *m, size_t m_rb,
                                   uint32_t src_exp, int w, int h, const uint8_t *glut)
{
    const uint32x4_t v_mg = vdupq_n_u32(0x07E0u);
    const uint32x4_t v_mrb = vdupq_n_u32(0xF81Fu);
    const uint32x4_t v_src = vdupq_n_u32(src_exp);
    /* A full-alpha mask makes the opaque blend an exact copy of the source color. */
    const uint16_t raw16 = (uint16_t)((src_exp & 0xF81Fu) | ((src_exp >> 16) & 0x07E0u));
    const uint16x8_t raw16_v = vdupq_n_u16(raw16);
    for (; h > 0; h--, dst = (uint16_t *)((uint8_t *)dst + dst_rb), m += m_rb) {
        int x = 0;
        for (; x + 8 <= w; x += 8) {
            /* Two ARM-core ldr loads (constant-size builtin, no libc call) instead
               of a NEON->ARM VMOV; then a single NEON load only when the gamma LUT
               is not in play. */
            const uint8_t *mp = m + x;
            uint32_t m0, m1;
            __builtin_memcpy(&m0, mp, 4);
            __builtin_memcpy(&m1, mp + 4, 4);
            if ((m0 | m1) == 0u) continue;
            if ((m0 & m1) == 0xFFFFFFFFu) {
                vst1q_u16(dst + x, raw16_v);
                continue;
            }
            uint8x8_t aa8;
            if (glut) {
                uint8_t mg[8];
                for (int k = 0; k < 8; k++) mg[k] = glut[mp[k]];
                aa8 = vld1_u8(mg);
            } else {
                aa8 = vld1_u8(mp);
            }
            uint16x8_t aa16 = vshrq_n_u16(vaddw_u8(vdupq_n_u16(1), aa8), 3);
            uint32x4_t aa_lo = vmovl_u16(vget_low_u16(aa16));
            uint32x4_t aa_hi = vmovl_u16(vget_high_u16(aa16));
            uint16x8_t d16 = vld1q_u16(dst + x);
            uint32x4_t d_lo = vmovl_u16(vget_low_u16(d16));
            uint32x4_t d_hi = vmovl_u16(vget_high_u16(d16));
            uint32x4_t dexp_lo = vorrq_u32(vshlq_n_u32(vandq_u32(d_lo, v_mg), 16), vandq_u32(d_lo, v_mrb));
            uint32x4_t dexp_hi = vorrq_u32(vshlq_n_u32(vandq_u32(d_hi, v_mg), 16), vandq_u32(d_hi, v_mrb));
            uint32x4_t prod_lo = vmlsq_u32(vmulq_u32(v_src, aa_lo), dexp_lo, aa_lo);
            uint32x4_t prod_hi = vmlsq_u32(vmulq_u32(v_src, aa_hi), dexp_hi, aa_hi);
            uint32x4_t res_lo = vsraq_n_u32(dexp_lo, prod_lo, 5);
            uint32x4_t res_hi = vsraq_n_u32(dexp_hi, prod_hi, 5);
            uint32x4_t out_lo = vbslq_u32(v_mg, vshrq_n_u32(res_lo, 16), res_lo);
            uint32x4_t out_hi = vbslq_u32(v_mg, vshrq_n_u32(res_hi, 16), res_hi);
            vst1q_u16(dst + x, vcombine_u16(vmovn_u32(out_lo), vmovn_u32(out_hi)));
        }
        for (; x < w; x++) {
            uint8_t ma = m[x];
            if (ma == 0) continue;
            uint32_t d = dst[x];
            d = (d | (d << 16)) & 0x07E0F81Fu;
            uint32_t aa = ((uint32_t)(glut ? glut[ma] : ma) + 1u) >> 3;
            uint32_t res = d + (((src_exp - d) * aa) >> 5);
            dst[x] = (uint16_t)((res & 0xF81Fu) | ((res >> 16) & 0x07E0u));
        }
    }
}

static void neon_rgb16_blend_core(uint16_t *dst, size_t dst_rb, const uint8_t *m, size_t m_rb,
                                  uint32_t src_exp, uint32_t fscale, int w, int h, const uint8_t *glut)
{
    const uint32x4_t v_mg = vdupq_n_u32(0x07E0u);
    const uint32x4_t v_mrb = vdupq_n_u32(0xF81Fu);
    const uint32x4_t v_src = vdupq_n_u32(src_exp);
    const uint32x4_t v_fscale = vdupq_n_u32(fscale);
    const uint32x4_t v_32 = vdupq_n_u32(32u);
    for (; h > 0; h--, dst = (uint16_t *)((uint8_t *)dst + dst_rb), m += m_rb) {
        int x = 0;
        for (; x + 8 <= w; x += 8) {
            /* 0xFF is NOT a copy here: fscale < 256 still blends with dst, so only
               the all-zero skip is legal. Two ARM-core loads keep the mask test
               off the NEON->ARM VMOV path. */
            const uint8_t *mp = m + x;
            uint32_t m0, m1;
            __builtin_memcpy(&m0, mp, 4);
            __builtin_memcpy(&m1, mp + 4, 4);
            if ((m0 | m1) == 0u) continue;
            uint8x8_t aa8;
            if (glut) {
                uint8_t mg[8];
                for (int k = 0; k < 8; k++) mg[k] = glut[mp[k]];
                aa8 = vld1_u8(mg);
            } else {
                aa8 = vld1_u8(mp);
            }
            uint16x8_t a16 = vaddw_u8(vdupq_n_u16(1), aa8);
            uint32x4_t sc_lo = vshrq_n_u32(vmulq_u32(v_fscale, vmovl_u16(vget_low_u16(a16))), 11);
            uint32x4_t sc_hi = vshrq_n_u32(vmulq_u32(v_fscale, vmovl_u16(vget_high_u16(a16))), 11);
            uint32x4_t inv_lo = vsubq_u32(v_32, sc_lo);
            uint32x4_t inv_hi = vsubq_u32(v_32, sc_hi);
            uint16x8_t d16 = vld1q_u16(dst + x);
            uint32x4_t d_lo = vmovl_u16(vget_low_u16(d16));
            uint32x4_t d_hi = vmovl_u16(vget_high_u16(d16));
            uint32x4_t dexp_lo = vorrq_u32(vshlq_n_u32(vandq_u32(d_lo, v_mg), 16), vandq_u32(d_lo, v_mrb));
            uint32x4_t dexp_hi = vorrq_u32(vshlq_n_u32(vandq_u32(d_hi, v_mg), 16), vandq_u32(d_hi, v_mrb));
            uint32x4_t res_lo = vmlaq_u32(vmulq_u32(v_src, sc_lo), dexp_lo, inv_lo);
            uint32x4_t res_hi = vmlaq_u32(vmulq_u32(v_src, sc_hi), dexp_hi, inv_hi);
            uint32x4_t out_lo = vorrq_u32(vandq_u32(vshrq_n_u32(res_lo, 5), v_mrb),
                                          vandq_u32(vshrq_n_u32(res_lo, 21), v_mg));
            uint32x4_t out_hi = vorrq_u32(vandq_u32(vshrq_n_u32(res_hi, 5), v_mrb),
                                          vandq_u32(vshrq_n_u32(res_hi, 21), v_mg));
            vst1q_u16(dst + x, vcombine_u16(vmovn_u32(out_lo), vmovn_u32(out_hi)));
        }
        for (; x < w; x++) {
            uint8_t ma = m[x];
            if (ma == 0) continue;
            uint32_t d = dst[x];
            d = (d | (d << 16)) & 0x07E0F81Fu;
            uint32_t sc = (((uint32_t)(glut ? glut[ma] : ma) + 1u) * fscale) >> 11;
            uint32_t res = src_exp * sc + d * (32u - sc);
            dst[x] = (uint16_t)(((res >> 5) & 0xF81Fu) | ((res >> 21) & 0x07E0u));
        }
    }
}

static void neon_rgb16_opaque_blit_mask(void *self, const struct kobo_sk_mask *mask,
                                        const struct kobo_sk_irect *clip)
{
    int glvl = kobo_rgb16_gamma_level();
    if (!mask || !clip || mask->fFormat != 1 || !mask->fImage || glvl < 1 || glvl > 3) {
        orig_rgb16_opaque_blit_mask(self, mask, clip);
        return;
    }
    int w = clip->fRight - clip->fLeft;
    int h = clip->fBottom - clip->fTop;
    if (w <= 0 || h <= 0) return;
    const uint8_t *pixels = *(const uint8_t *const *)((const char *)self + 12);
    size_t dst_rb = *(const size_t *)((const char *)self + 20);
    uint32_t src_exp = *(const uint32_t *)((const char *)self + 48);
    uint16_t *dst = (uint16_t *)(pixels + (size_t)clip->fTop * dst_rb) + clip->fLeft;
    const uint8_t *m = mask->fImage
                     + (size_t)(clip->fTop - mask->fBounds.fTop) * mask->fRowBytes
                     + (clip->fLeft - mask->fBounds.fLeft);
    neon_rgb16_opaque_core(dst, dst_rb, m, mask->fRowBytes, src_exp, w, h,
                           font_gamma_lut[glvl - 1]);
}

static void neon_rgb16_blit_mask(void *self, const struct kobo_sk_mask *mask,
                                 const struct kobo_sk_irect *clip)
{
    int glvl = kobo_rgb16_gamma_level();
    if (!mask || !clip || mask->fFormat != 1 || !mask->fImage) {
        orig_rgb16_blit_mask(self, mask, clip);
        return;
    }
    int w = clip->fRight - clip->fLeft;
    int h = clip->fBottom - clip->fTop;
    if (w <= 0 || h <= 0) return;
    const uint8_t *pixels = *(const uint8_t *const *)((const char *)self + 12);
    size_t dst_rb = *(const size_t *)((const char *)self + 20);
    uint32_t src_exp = *(const uint32_t *)((const char *)self + 48);
    uint32_t fscale = *(const uint32_t *)((const char *)self + 52);
    uint16_t *dst = (uint16_t *)(pixels + (size_t)clip->fTop * dst_rb) + clip->fLeft;
    const uint8_t *m = mask->fImage
                     + (size_t)(clip->fTop - mask->fBounds.fTop) * mask->fRowBytes
                     + (clip->fLeft - mask->fBounds.fLeft);
    const uint8_t *glut = (glvl >= 1 && glvl <= 3) ? font_gamma_lut[glvl - 1] : NULL;
    neon_rgb16_blend_core(dst, dst_rb, m, mask->fRowBytes, src_exp, fscale, w, h, glut);
}

static int neon_blit16_matches(void)
{
    static uint16_t a[4 * 40], b[4 * 40];  /* clip rows 1..3 + untouched row 0 */
    static uint8_t m[5 * 41];
    uint8_t fake[72] __attribute__((aligned(8)));
    static const uint16_t colors[] = { 0x0000, 0x3186, 0x8AD5, 0x8410, 0xCE79, 0xFFFF };
    static const uint32_t scales[] = { 1, 64, 128, 200, 255 };
    struct kobo_sk_irect clip = { 3, 1, 40, 4 };
    struct kobo_sk_mask mask;

    for (unsigned i = 0; i < sizeof(fake); i++) fake[i] = 0;
    mask.fImage = m;
    mask.fBounds.fLeft = 1;
    mask.fBounds.fTop = 0;
    mask.fBounds.fRight = 42;
    mask.fBounds.fBottom = 5;
    mask.fRowBytes = 41;
    mask.fFormat = 1;
    *(uint8_t **)(fake + 12) = (uint8_t *)a;
    *(size_t *)(fake + 20) = 40 * 2;

    uint32_t seed = 24681357u;
    for (unsigned i = 0; i < sizeof(m); i++) {
        seed = seed * 1103515245u + 12345u;
        m[i] = (uint8_t)(i % 5 == 0 ? 0 : i % 7 == 0 ? 255 : (seed >> 16));
    }
    /* neon_rgb16_*_core() sees m + 41 + 2, so row 0 x=0..7 is m[43..50] and
       row 1 x=8..15 is m[92..99]: force an all-zero and an all-0xFF run. */
    for (unsigned i = 0; i < 8; i++) m[43 + i] = 0;
    for (unsigned i = 0; i < 8; i++) m[43 + 41 + 8 + i] = 0xFF;
    for (unsigned c = 0; c < sizeof(colors) / sizeof(*colors); c++) {
        uint32_t src_exp = kobo_expand_rgb_16(colors[c]);
        for (unsigned i = 0; i < 4 * 40; i++) {
            seed = seed * 1103515245u + 12345u;
            a[i] = b[i] = (uint16_t)(seed >> 8);
        }
        *(uint32_t *)(fake + 48) = src_exp;
        orig_rgb16_opaque_blit_mask(fake, &mask, &clip);
        neon_rgb16_opaque_core(b + 40 + 3, 40 * 2, m + 41 + 2, 41, src_exp, 37, 3, NULL);
        for (unsigned i = 0; i < 4 * 40; i++)
            if (a[i] != b[i]) return -(int)(c + 1);

        for (unsigned s = 0; s < sizeof(scales) / sizeof(*scales); s++) {
            for (unsigned i = 0; i < 4 * 40; i++) {
                seed = seed * 1103515245u + 12345u;
                a[i] = b[i] = (uint16_t)(seed >> 8);
            }
            *(uint32_t *)(fake + 52) = scales[s];
            orig_rgb16_blit_mask(fake, &mask, &clip);
            neon_rgb16_blend_core(b + 40 + 3, 40 * 2, m + 41 + 2, 41, src_exp, scales[s], 37, 3, NULL);
            for (unsigned i = 0; i < 4 * 40; i++)
                if (a[i] != b[i]) return -(int)(100 + c * 10 + s);
        }
    }
    return 1;
}

static void install_neon_blit16(void *skia, int (*say)(int, const char *, const char *, ...))
{
    if (__atomic_load_n(&neon_blit16_installed, __ATOMIC_ACQUIRE)) return;
    void **vt_opaque = (void **)dlsym(skia, "_ZTV22SkRGB16_Opaque_Blitter");
    void **vt_base = (void **)dlsym(skia, "_ZTV15SkRGB16_Blitter");
    void *fn_opaque = dlsym(skia, "_ZN22SkRGB16_Opaque_Blitter8blitMaskERK6SkMaskRK7SkIRect");
    void *fn_base = dlsym(skia, "_ZN15SkRGB16_Blitter8blitMaskERK6SkMaskRK7SkIRect");
    if (!vt_opaque || !vt_base || !fn_opaque || !fn_base) {
        if (say) say(4, "KoboWeRead", "NEON_BLIT16 missing_symbols");
        return;
    }
    int op_slot = -1, bs_slot = -1;
    for (int i = 2; i <= 17; i++) {
        if (vt_opaque[i] == fn_opaque) op_slot = i;
        if (vt_base[i] == fn_base) bs_slot = i;
    }
    if (op_slot < 0 || bs_slot < 0) {
        if (say) say(4, "KoboWeRead", "NEON_BLIT16 slot_not_found opaque=%d blend=%d", op_slot, bs_slot);
        return;
    }
    orig_rgb16_opaque_blit_mask = (kobo_rgb16_blit_mask_fn)fn_opaque;
    orig_rgb16_blit_mask = (kobo_rgb16_blit_mask_fn)fn_base;
    int ok = neon_blit16_matches();
    if (ok != 1) {
        if (say) say(4, "KoboWeRead", "NEON_BLIT16 mismatch rc=%d", ok);
        return;
    }

    uintptr_t slot_a = (uintptr_t)&vt_opaque[op_slot];
    uintptr_t slot_b = (uintptr_t)&vt_base[bs_slot];
    uintptr_t lo = slot_a < slot_b ? slot_a : slot_b;
    uintptr_t hi = (slot_a > slot_b ? slot_a : slot_b) + sizeof(void *);
    uintptr_t p0 = lo & ~(uintptr_t)(KOBO_PAGE_SIZE - 1);
    uintptr_t p1 = (hi + KOBO_PAGE_SIZE - 1) & ~(uintptr_t)(KOBO_PAGE_SIZE - 1);
    if (mprotect((void *)p0, (size_t)(p1 - p0), KOBO_PROT_READ | KOBO_PROT_WRITE) != 0) {
        if (say) say(4, "KoboWeRead", "NEON_BLIT16 mprotect_failed");
        return;
    }
    __atomic_store_n(&vt_opaque[op_slot], (void *)neon_rgb16_opaque_blit_mask, __ATOMIC_RELEASE);
    __atomic_store_n(&vt_base[bs_slot], (void *)neon_rgb16_blit_mask, __ATOMIC_RELEASE);
    mprotect((void *)p0, (size_t)(p1 - p0), KOBO_PROT_READ);
    refresh_font_gamma();
    __atomic_store_n(&neon_blit16_installed, 1, __ATOMIC_RELEASE);
    if (say) say(4, "KoboWeRead", "NEON_BLIT16 installed opaque_slot=%d blend_slot=%d font_gamma=%d",
                 op_slot, bs_slot, font_gamma_level);
}


typedef void (*kobo_row_color_fn)(uint32_t *, const uint32_t *, int, uint32_t);
static kobo_row_color_fn orig_row_color = NULL;

static void neon_row_color(uint32_t *dst, const uint32_t *src, int count, uint32_t color)
{
    unsigned inv = 255u - (color >> 24);
    inv += inv >> 7;
    const uint8_t a = (uint8_t)inv;
    uint8_t c[16];
    for (int k = 0; k < 16; k++) c[k] = (uint8_t)(color >> (8 * (k & 3)));
    const uint8x16_t cv = vld1q_u8(c);
    const uint8x8_t av = vdup_n_u8(a);
    const uint16x8_t rnd = vdupq_n_u16(128);
    const uint16x8_t add_lo = vaddq_u16(vshll_n_u8(vget_low_u8(cv), 8), rnd);
    const uint16x8_t add_hi = vaddq_u16(vshll_n_u8(vget_high_u8(cv), 8), rnd);
    const uint8_t *s8 = (const uint8_t *)src;
    uint8_t *d8 = (uint8_t *)dst;
    int n = count * 4, i = 0;
    for (; i + 16 <= n; i += 16) {
        uint8x16_t x = vld1q_u8(s8 + i);
        uint16x8_t lo = vaddq_u16(vmull_u8(vget_low_u8(x), av), add_lo);
        uint16x8_t hi = vaddq_u16(vmull_u8(vget_high_u8(x), av), add_hi);
        vst1q_u8(d8 + i, vcombine_u8(vshrn_n_u16(lo, 8), vshrn_n_u16(hi, 8)));
    }
    for (; i < n; i++) d8[i] = (uint8_t)((uint16_t)(s8[i] * a + (c[i & 3] << 8) + 128) >> 8);
}

static int neon_color_matches(void)
{
    static uint32_t s[40], a[40], b[40];
    uint32_t seed = 54321u;
    for (unsigned al = 0; al < 256; al++) {
        seed = seed * 1103515245u + 12345u;
        uint32_t color = (al << 24) | ((seed >> 8) & 0xFFFFFFu);
        for (unsigned i = 0; i < 40; i++) {
            seed = seed * 1103515245u + 12345u;
            s[i] = seed ^ (seed << 7);
            a[i] = b[i] = s[i];
        }
        orig_row_color(a, s, 37, color);
        neon_row_color(b, s, 37, color);
        for (unsigned i = 0; i < 40; i++)
            if (a[i] != b[i]) return -(int)(al + 1);
        orig_row_color(a, a, 37, color);
        neon_row_color(b, b, 37, color);
        for (unsigned i = 0; i < 40; i++)
            if (a[i] != b[i]) return -(int)(al + 1) - 1000;
    }
    return 1;
}

static void install_neon_color(void *skia, int (*say)(int, const char *, const char *, ...))
{
    kobo_row_color_fn *slot = (kobo_row_color_fn *)dlsym(skia, "_ZN6SkOpts16blit_row_color32E");
    if (!slot || !*slot) {
        if (say) say(4, "KoboWeRead", "NEON_COLOR missing_symbols");
        return;
    }
    orig_row_color = *slot;
    int ok = neon_color_matches();
    if (ok == 1) *slot = neon_row_color;
    if (say) say(4, "KoboWeRead", "NEON_COLOR %s", ok == 1 ? "installed" : "mismatch");
}
#endif

/* Skip fsync/fdatasync ONLY on WeRead's own log files (wr-*.log, wr.log.*, /log/, /logs/, /BusReport/);
   SQLite, LevelDB, and SharedPreferences still sync normally. Eliminates 2-4s autoflush stalls on book close. */
static int str_has(const char *s, const char *w)
{
    for (; *s; s++) {
        int k = 0;
        while (w[k] && s[k] == w[k]) k++;
        if (!w[k]) return 1;
    }
    return 0;
}

static int skip_weread_log_sync(int fd)
{
    if (!is_weread_proc() || fd < 0) return 0;
    char p[40], l[256];
    int k = 0;
    const char *pre = "/proc/self/fd/";
    while (*pre) p[k++] = *pre++;
    char dig[16];
    int dn = 0, v = fd;
    if (v == 0) dig[dn++] = '0';
    else while (v > 0 && dn < 12) { dig[dn++] = (char)('0' + (v % 10)); v /= 10; }
    while (dn > 0) p[k++] = dig[--dn];
    p[k] = 0;
    long n = readlink(p, l, sizeof(l) - 1);
    if (n <= 0 || n == sizeof(l) - 1) return 0;
    l[n] = 0;
    /* A deleted (unlinked) log file still has an open fd: readlink appends
       " (deleted)". Strip it before the suffix/log checks so the real name is
       matched and a SQLite sidecar can never hide behind the suffix. */
    if (n > 10) {
        static const char deleted[] = " (deleted)";
        int del = 1;
        for (int i = 0; i < 10; i++) {
            if (l[n - 10 + i] != deleted[i]) { del = 0; break; }
        }
        if (del) { n -= 10; l[n] = 0; }
    }
    /* Redirected WeRead log FDs point at /dev/null; fsync/fdatasync there return
       EINVAL, which autoflush surfaces as SyncFailedException. Treat as synced. */
    if (str_eq(l, "/dev/null")) return 1;
    /* SQLite WAL/SHM/journal, .db/.db3/.sqlite files are never WeRead logs, even
       when they live under /log/: always return 0 so their sync reaches the kernel. */
    if (n >= 4 && (str_starts(l + n - 4, "-wal") || str_starts(l + n - 4, "-shm"))) return 0;
    if (n >= 8 && str_starts(l + n - 8, "-journal")) return 0;
    if (n >= 3 && str_starts(l + n - 3, ".db")) return 0;
    if (n >= 4 && str_starts(l + n - 4, ".db3")) return 0;
    if (n >= 7 && str_starts(l + n - 7, ".sqlite")) return 0;
    const char *base = l;
    for (const char *c = l; *c; c++) if (*c == '/') base = c + 1;
    return str_has(l, "/log/") || str_has(l, "/logs/") || str_has(l, "/BusReport/") ||
           str_starts(base, "bugly_db") || str_starts(base, "WaitReport") || str_starts(base, "beacon") ||
           (base[0] == 'w' && base[1] == 'r' && (base[2] == '-' || str_has(base, "wr.log.")));
}

int fsync(int fd)
{
    if (skip_weread_log_sync(fd)) return 0;
    return (int)syscall(118L, fd);
}

int fdatasync(int fd)
{
    if (skip_weread_log_sync(fd)) return 0;
    return (int)syscall(148L, fd);
}

/* Per-process ART property overrides (matching Koboweread jit-config.c).
   Main (com.tencent.weread.eink) keeps the reading-verified 96m/10m-12m/0.70 profile
   with 8M JIT; the :seg worker gets a tighter 56m/4m-8m/0.78 profile and 2M JIT so a
   chapter-segmentation spike cannot push its RSS over the 512 MB device's limit.
   Both processes keep the background GC at CMS (no CollectorTransition whole-heap
   compaction/zram swap-in) and start with a 16m/8m heap so cold starts do not loop
   through GC_ALLOC expansion. Other app processes keep standard Android CMS defaults
   and 64m memory class. */
int __system_property_get(const char *name, char *value)
{
    const char *setting = NULL;
    if (name && value) {
        if (is_weread_proc()) {
            int seg = is_weread_seg_proc();
            if (str_eq(name, "dalvik.vm.gctype")) setting = "CMS";
            else if (str_eq(name, "dalvik.vm.backgroundgctype")) setting = "CMS";
            else if (str_eq(name, "dalvik.vm.heapstartsize")) setting = seg ? "8m" : "16m";
            else if (str_eq(name, "dalvik.vm.heapminfree")) setting = seg ? "4m" : "10m";
            else if (str_eq(name, "dalvik.vm.heapmaxfree")) setting = seg ? "8m" : "12m";
            else if (str_eq(name, "dalvik.vm.heaptargetutilization")) setting = seg ? "0.78" : "0.70";
            else if (str_eq(name, "dalvik.vm.heapgrowthlimit")) setting = seg ? "56m" : "96m";
            else if (str_eq(name, "dalvik.vm.usejit")) setting = "true";
            else if (str_eq(name, "dalvik.vm.usejitprofiles")) setting = "true";
            else if (str_eq(name, "dalvik.vm.jitinitialsize")) setting = seg ? "128K" : "256K";
            else if (str_eq(name, "dalvik.vm.jitmaxsize")) setting = seg ? "2M" : "8M";
        } else if (getuid() >= 10000) {
            if (str_eq(name, "dalvik.vm.heapgrowthlimit")) setting = "64m";
        }
        if (setting) {
            int n = 0;
            while (setting[n]) { value[n] = setting[n]; n++; }
            value[n] = 0;
            return n;
        }
    }
    const struct prop_info *pi = name ? __system_property_find(name) : NULL;
    if (!pi) {
        if (value) value[0] = 0;
        return 0;
    }
    return __system_property_read(pi, NULL, value);
}

static void configure_weread_art_heap(const char *proc, int (*say)(int, const char *, const char *, ...))
{
    void *art = dlopen("/system/lib/libart.so", RTLD_LAZY);
    if (!art) art = dlopen("libart.so", RTLD_LAZY);
    if (!art) return;
    uintptr_t *rt_sym = (uintptr_t *)dlsym(art, "_ZN3art7Runtime9instance_E");
    void (*set_util)(void *, float) =
        (void (*)(void *, float))dlsym(art, "_ZN3art2gc4Heap24SetTargetHeapUtilizationEf");
    if (!rt_sym || !*rt_sym) return;
    uint32_t *heap = *(uint32_t **)(*rt_sym + 0xc8u);
    if (!heap) return;
    if (heap[0xec / 4] == (192u << 20) &&
        (heap[0xf0 / 4] == (96u << 20) || heap[0xf0 / 4] == (64u << 20) ||
         heap[0xf0 / 4] == (128u << 20) || heap[0xf0 / 4] == (56u << 20)) &&
        (heap[0x58 / 4] == 1u || heap[0x58 / 4] == 2u) &&
        (heap[0x5c / 4] == 1u || heap[0x5c / 4] == 2u) &&
        heap[0x2d8 / 4] >= (512u << 10) && heap[0x2d8 / 4] <= (32u << 20)) {
        /* Keep Concurrent Mark-Sweep (CMS) active on Kobo Libra 2 single-core Cortex-A9!
           Main (~18-32 MB live) gets a 10m-12m / 0.70 free window (hard 96 MB growth cap) so
           initial chapter layout and continuous reading keep a smaller retained heap.
           :seg (~4 MB live, IK dictionary spikes) gets 4m-8m / 0.78, a hard 56 MB growth cap
           and a 2M JIT code cache (was 8M): enough headroom for one chapter, no room for the
           heap to balloon into LMK before SegDictRelease/MemoryTrim can return it. */
        int is_main = proc && str_eq(proc, "main");
        uint32_t minfree = (is_main ? 10u : 4u) << 20;
        uint32_t maxfree = (is_main ? 12u : 8u) << 20;
        float util = is_main ? 0.70f : 0.78f;
        heap[0x2d8 / 4] = minfree;
        heap[0x2dc / 4] = maxfree;
        if (set_util) set_util(heap, util);
        /* Only cap a :seg heap that Zygote forked above 56m; never raise a lower one. */
        if (!is_main && heap[0xf0 / 4] > (56u << 20)) heap[0xf0 / 4] = 56u << 20;
        if (say) say(4, "KoboWeRead", "ART_HEAP proc=%s gctype=CMS minfree=%um maxfree=%um util=%.2f growth=%um",
                     proc ? proc : "?", minfree >> 20, maxfree >> 20, (double)util, heap[0xf0 / 4] >> 20);
    } else if (say) {
        say(4, "KoboWeRead", "ART_HEAP proc=%s skipped cap=%u growth=%u fg=%u",
            proc, heap[0xec / 4], heap[0xf0 / 4], heap[0x5c / 4]);
    }
}

static void *other_app_skia_opt_thread(void *arg)
{
    int boost_cache = (arg != NULL);
    usleep(400000);
    void *log = dlopen("liblog.so", RTLD_LAZY);
    int (*say)(int, const char *, const char *, ...) =
        log ? (int (*)(int, const char *, const char *, ...))dlsym(log, "__android_log_print") : NULL;
    void *skia = dlopen("libskia.so", RTLD_LAZY);
    if (skia) {
#ifdef __ARM_NEON
        install_neon_blit(skia, say);
        install_neon_blit16(skia, say);
        install_neon_color(skia, say);
#endif
        if (boost_cache) {
            unsigned (*set_lim)(unsigned) = (unsigned (*)(unsigned))dlsym(skia, "_ZN10SkGraphics17SetFontCacheLimitEj");
            int (*set_cnt)(int) = (int (*)(int))dlsym(skia, "_ZN10SkGraphics22SetFontCacheCountLimitEi");
            unsigned (*get_lim)(void) = (unsigned (*)(void))dlsym(skia, "_ZN10SkGraphics17GetFontCacheLimitEv");
            if (set_lim) set_lim(8u << 20);
            if (set_cnt) set_cnt(4096);
            if (say && get_lim)
                say(4, "KoboWeRead", "SKIA_ALL_APP limit=%u count_limit=4096", get_lim());
        } else if (say) {
            say(4, "KoboWeRead", "SKIA_SYS_APP neon_only=1");
        }
    }
    return NULL;
}

static void *weread_opt_thread(void *unused)
{
    (void)unused;
    void *log = dlopen("liblog.so", RTLD_LAZY);
    int (*say)(int, const char *, const char *, ...) =
        log ? (int (*)(int, const char *, const char *, ...))dlsym(log, "__android_log_print") : NULL;

    /* 0. Apply the main-process WeRead ART heap (10m-12m, 0.70, 96m cap) keeping concurrent CMS GC */
    configure_weread_art_heap("main", say);

    /* 1. Install NEON Skia blitters (byte-for-byte self-verified) + 16 MB Skia glyph cache */
    void *skia = dlopen("libskia.so", RTLD_LAZY);
    if (skia) {
#ifdef __ARM_NEON
        install_neon_blit(skia, say);
        install_neon_blit16(skia, say);
        install_neon_color(skia, say);
#endif
        unsigned (*set_lim)(unsigned) = (unsigned (*)(unsigned))dlsym(skia, "_ZN10SkGraphics17SetFontCacheLimitEj");
        int (*set_cnt)(int) = (int (*)(int))dlsym(skia, "_ZN10SkGraphics22SetFontCacheCountLimitEi");
        unsigned (*get_lim)(void) = (unsigned (*)(void))dlsym(skia, "_ZN10SkGraphics17GetFontCacheLimitEv");
        int (*get_cnt)(void) = (int (*)(void))dlsym(skia, "_ZN10SkGraphics22GetFontCacheCountLimitEv");
        if (set_lim) set_lim(16u << 20);
        if (set_cnt) set_cnt(16384);
        if (say && get_lim && get_cnt)
            say(4, "KoboWeRead", "SKIA_FONT_CACHE limit=%u count_limit=%d", get_lim(), get_cnt());
    }

    /* 2. Attach daemon thread to ART and defer WRWebViewPool.preInit */
    int (*get_vms)(JavaVMPtr *, int, int *) =
        (int (*)(JavaVMPtr *, int, int *))dlsym((void *)-2L, "JNI_GetCreatedJavaVMs");
    if (!get_vms) {
        void *art = dlopen("/system/lib/libart.so", RTLD_LAZY);
        if (!art) art = dlopen("libart.so", RTLD_LAZY);
        if (art) get_vms = (int (*)(JavaVMPtr *, int, int *))dlsym(art, "JNI_GetCreatedJavaVMs");
    }
    JavaVMPtr vm = NULL;
    JNIEnvPtr env = NULL;
    int nvms = 0;
    if (get_vms && get_vms(&vm, 1, &nvms) == 0 && nvms >= 1 && vm) {
        int (*attach)(JavaVMPtr, void **, void *) = (int (*)(JavaVMPtr, void **, void *))((*vm)[7]);
        if (attach(vm, (void **)&env, NULL) == 0 && env) {
            jobj (*find_cls)(JNIEnvPtr, const char *) = (jobj (*)(JNIEnvPtr, const char *))((*env)[6]);
            jobj (*get_smid)(JNIEnvPtr, jobj, const char *, const char *) = (jobj (*)(JNIEnvPtr, jobj, const char *, const char *))((*env)[113]);
            jobj (*call_sobj)(JNIEnvPtr, jobj, jobj, ...) = (jobj (*)(JNIEnvPtr, jobj, jobj, ...))((*env)[114]);
            jobj at = find_cls(env, "android/app/ActivityThread");
            jobj m_cur = at ? get_smid(env, at, "currentApplication", "()Landroid/app/Application;") : NULL;
            jobj app = NULL;
            for (int i = 0; m_cur && i < 400 && !app; i++) {
                app = call_sobj(env, at, m_cur);
                jni_clear_exc(env);
                if (!app) usleep(15000);
            }
            if (app) {
                const char *res = defer_webview_pool(env, app);
                if (say) say(4, "KoboWeRead", "WEBVIEW_POOL result=%s", res);
                const char *ores = load_weread_opt_jar(env, app, "com.tencent.weread.eink");
                if (say) say(4, "KoboWeRead", "MAIN_OPT_JAR result=%s", ores);
            } else if (say) {
                say(4, "KoboWeRead", "WEBVIEW_POOL skipped=no_app");
            }
            /* Detach from ART so we do not hold a permanent JNI thread/stack while sleeping. */
            ((int (*)(JavaVMPtr))((*vm)[5]))(vm);
        }
    } else if (say) {
        say(4, "KoboWeRead", "WEBVIEW_POOL skipped=no_vm get_vms=%p nvms=%d", (void *)get_vms, nvms);
    }

    /* 3. Background thread-pool priority loop (memory trimming handled by Java MemoryTrim) */
    int ticks = 0;
    for (;;) {
        tune_weread_threads();
#ifdef __ARM_NEON
        refresh_font_gamma();
#endif
        int step = (ticks < 20) ? 2 : (ticks < 60) ? 10 : 30;
        usleep((unsigned int)step * 1000000u);
        ticks += step;
    }
    return NULL;
}

static volatile int init_pid = 0;
static int weread_pid;
static int weread_flag;
static int seg_pid;
static int seg_flag;

static int is_weread_proc(void)
{
    int pid = getpid();
    if (__builtin_expect(__atomic_load_n(&weread_pid, __ATOMIC_ACQUIRE) == pid, 1))
        return __atomic_load_n(&weread_flag, __ATOMIC_RELAXED);
    if (getuid() < 10000)
        return 0;
    char cmd[64];
    if (read_small_file("/proc/self/cmdline", cmd, sizeof(cmd)) <= 0)
        return 0;
    if (str_starts(cmd, "zygote") || str_starts(cmd, "<pre-initialized>"))
        return 0;
    int match = str_eq(cmd, "com.tencent.weread.eink") || str_starts(cmd, "com.tencent.weread.eink:");
    __atomic_store_n(&weread_flag, match, __ATOMIC_RELAXED);
    __atomic_store_n(&weread_pid, pid, __ATOMIC_RELEASE);
    return match;
}

/* WeRead's segment worker process (com.tencent.weread.eink:seg). Cached per pid
   like is_weread_proc(); the main process's cmdline is never ":seg". */
static int is_weread_seg_proc(void)
{
    int pid = getpid();
    if (__builtin_expect(__atomic_load_n(&seg_pid, __ATOMIC_ACQUIRE) == pid, 1))
        return __atomic_load_n(&seg_flag, __ATOMIC_RELAXED);
    /* Do not cache before Zygote's setArgV0(): an early "zygote" / unreadable
       cmdline must stay uncached so the real process name is seen later. */
    if (getuid() < 10000)
        return 0;
    char cmd[64];
    if (read_small_file("/proc/self/cmdline", cmd, sizeof(cmd)) <= 0)
        return 0;
    if (str_starts(cmd, "zygote") || str_starts(cmd, "<pre-initialized>"))
        return 0;
    int match = str_eq(cmd, "com.tencent.weread.eink:seg");
    __atomic_store_n(&seg_flag, match, __ATOMIC_RELAXED);
    __atomic_store_n(&seg_pid, pid, __ATOMIC_RELEASE);
    return match;
}

static void maybe_init_weread_opt(void)
{
    int pid = getpid();
    if (__builtin_expect(init_pid == pid, 1))
        return;
    if (getuid() < 10000)
        return;
    char cmd[64];
    if (read_small_file("/proc/self/cmdline", cmd, sizeof(cmd)) <= 0)
        return;
    if (str_starts(cmd, "zygote") || str_starts(cmd, "<pre-initialized>"))
        return;
    if (__sync_lock_test_and_set(&init_pid, pid) == pid)
        return;
    if (str_eq(cmd, "com.tencent.weread.eink")) {
        long tid = 0;
        if (pthread_create(&tid, NULL, weread_opt_thread, NULL) == 0)
            pthread_detach(tid);
    } else if (str_eq(cmd, "com.tencent.weread.eink:seg")) {
        long tid = 0;
        if (pthread_create(&tid, NULL, weread_seg_opt_thread, NULL) == 0)
            pthread_detach(tid);
    } else if (cmd[0] != '/' && str_has(cmd, ".") && !str_starts(cmd, "com.tencent.weread.eink")) {
        int fd = raw_open("/data/local/tmp/kobo-skia-all", 0, 0);
        if (fd >= 0) {
            close(fd);
            /* Keep NEON blitting for all apps, but avoid inflating Skia glyph cache to 8 MB
               in resident system/launcher/IME processes on 512 MB RAM. */
            int is_sys = str_starts(cmd, "com.veradroid.") || str_starts(cmd, "com.android.") || str_starts(cmd, "android.");
            long tid = 0;
            if (pthread_create(&tid, NULL, other_app_skia_opt_thread, is_sys ? NULL : (void *)1) == 0)
                pthread_detach(tid);
        }
    }
}

/*
 * Linux 4.1 memfd COW fix. ART maps its ashmem-dalvik-* memfds with MAP_PRIVATE.
 * On 4.1 do_cow_fault() allocates BOTH a zeroed Shmem page and an Anon page (2x
 * RAM), and madvise(MADV_DONTNEED) releases only the Anon page; the Shmem page
 * stays charged until munmap (forever for zygote-inherited dalvik-main space).
 * An empty anonymous Dalvik space can be mapped MAP_PRIVATE|MAP_ANONYMOUS
 * instead: its contents are identical zero pages, only one Anon page is charged,
 * and MADV_DONTNEED actually returns it to the kernel. Read-only file-backed,
 * executable (JIT/oat), shared, and already-anonymous mappings are untouched.
 */
#ifdef __arm__
#define ARM_NR_MMAP2    192L
#define ARM_NR_FSTAT64  197L
#define PROT_EXEC       0x4
#define MAP_SHARED      0x01
#define MAP_PRIVATE     0x02
#define MAP_ANONYMOUS   0x20
#define KOBO_MAP_FAILED ((void *)-1)

static int kobo_prefix(const char *s, const char *pfx)
{
    while (*pfx) {
        if (*s++ != *pfx++) return 0;
    }
    return 1;
}

static int is_safe_dalvik_anon_memfd(int fd)
{
    static const char *const spaces[] = {
        "main space",
        "large object space",
        "zygote space",
        "non moving space",
        "LinearAlloc",
        "allocspace ",
        "card table",
        "large marked objects",
        "rosalloc ",
        "indirect ref table",
        "mod union bitmap",
        "live stack",
        "allocation stack",
        "mark stack",
        "free list large object space",
    };
    char path[32], link[256];
    int k = 0;
    const char *pre = "/proc/self/fd/";
    while (*pre) path[k++] = *pre++;
    char dig[16];
    int dn = 0, v = fd;
    if (v == 0) dig[dn++] = '0';
    else while (v > 0 && dn < 12) { dig[dn++] = (char)('0' + (v % 10)); v /= 10; }
    while (dn > 0) path[k++] = dig[--dn];
    path[k] = 0;

    long n = readlink(path, link, sizeof(link) - 1);
    if (n <= 0 || n >= (long)sizeof(link) - 1) return 0;
    link[n] = 0;
    if (n < 21 || !kobo_prefix(link, "/memfd:ashmem-dalvik-")) return 0;
    const char *suf = link + 21;
    int safe = 0;
    for (size_t i = 0; i < sizeof(spaces) / sizeof(spaces[0]); i++) {
        if (kobo_prefix(suf, spaces[i])) { safe = 1; break; }
    }
    if (!safe) return 0;

    uint64_t st_buf[16];  /* struct stat64: st_blocks is the 9th u64 (byte offset 64) */
    if (syscall(ARM_NR_FSTAT64, fd, st_buf) != 0) return 0;
    return st_buf[8] == 0;
}

void *mmap(void *addr, size_t length, int prot, int flags, int fd, long offset)
{
    if ((offset & 4095L) != 0) {
        *__errno() = ERR_EINVAL;
        return KOBO_MAP_FAILED;
    }
    int saved_errno = *__errno();
    if ((flags & MAP_PRIVATE) != 0 && (flags & (MAP_SHARED | MAP_ANONYMOUS)) == 0 &&
        (prot & PROT_EXEC) == 0 && fd >= 0 && offset == 0 && length >= 4096 &&
        is_safe_dalvik_anon_memfd(fd)) {
        flags |= MAP_ANONYMOUS;
        fd = -1;
        offset = 0;
    }
    *__errno() = saved_errno;
    return (void *)syscall(ARM_NR_MMAP2, addr, length, prot, flags, fd,
                           (unsigned long)offset >> 12);
}

void *mmap64(void *addr, size_t length, int prot, int flags, int fd, int64_t offset)
{
    if (offset < 0 || (offset & 4095LL) != 0) {
        *__errno() = ERR_EINVAL;
        return KOBO_MAP_FAILED;
    }
    int saved_errno = *__errno();
    if ((flags & MAP_PRIVATE) != 0 && (flags & (MAP_SHARED | MAP_ANONYMOUS)) == 0 &&
        (prot & PROT_EXEC) == 0 && fd >= 0 && offset == 0 && length >= 4096 &&
        is_safe_dalvik_anon_memfd(fd)) {
        flags |= MAP_ANONYMOUS;
        fd = -1;
        offset = 0;
    }
    *__errno() = saved_errno;
    return (void *)syscall(ARM_NR_MMAP2, addr, length, prot, flags, fd,
                           (unsigned long)((uint64_t)offset >> 12));
}
#endif
