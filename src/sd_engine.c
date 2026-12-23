/*
 * SnoopDecrypt — decrypt App Store apps installed on your own jailbroken
 * device into an IPA, for tweak development and debugging.
 *
 * How it works: every encrypted Mach-O in the app bundle (main executable,
 * frameworks, extensions) is mapped and handed to the kernel's
 * mremap_encrypted(), which decrypts pages with the device's FairPlay keys
 * as they are read. The plain bytes are written into a copy of the bundle,
 * cryptid is set to 0, and the copy is zipped as Payload/App.app.
 * The app never has to be launched.
 *
 * Build with -DSD_TEST to compile on Linux/macOS for testing: decryption
 * becomes a plain copy and bundle-ID lookup is disabled.
 */

#define _FILE_OFFSET_BITS 64
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>
#include <dirent.h>
#include <limits.h>
#include <stdarg.h>
#include <time.h>
#include <sys/stat.h>
#include <sys/mman.h>
#include <sys/types.h>
#include <zlib.h>
#include "sd_engine.h"

#if defined(__APPLE__) && !defined(SD_TEST)
#include <dlfcn.h>
#include <CoreFoundation/CoreFoundation.h>
#define SD_DEVICE 1
#endif

#define SD_MOBILE_UID 501

static int g_verbose = 0;
static sd_log_fn g_log;
static sd_progress_fn g_progress;
static void *g_ctx;
static int g_done, g_total;

void sd_set_callbacks(sd_log_fn log, sd_progress_fn progress, void *ctx) {
    g_log = log; g_progress = progress; g_ctx = ctx;
}
void sd_set_verbose(int v) { g_verbose = v; }

static void sd_emit(int is_err, const char *fmt, va_list ap) {
    char line[2048];
    vsnprintf(line, sizeof line, fmt, ap);
    if (g_log) g_log(g_ctx, is_err, line);
    else fputs(line, is_err ? stderr : stdout);
}
static void sd_out(const char *fmt, ...) { va_list ap; va_start(ap, fmt); sd_emit(0, fmt, ap); va_end(ap); }
static void sd_err(const char *fmt, ...) { va_list ap; va_start(ap, fmt); sd_emit(1, fmt, ap); va_end(ap); }
static void vlog(const char *fmt, ...) {
    if (!g_verbose) return;
    va_list ap; va_start(ap, fmt); sd_emit(0, fmt, ap); va_end(ap);
}
static void progress(int phase) { if (g_progress) g_progress(g_ctx, phase, g_done, g_total); }

/* ------------------------------------------------------------------ */
/* Paths & file helpers                                                */
/* ------------------------------------------------------------------ */

static int join(char *out, size_t n, const char *a, const char *b) {
    int r = snprintf(out, n, "%s/%s", a, b);
    return (r < 0 || (size_t)r >= n) ? -1 : 0;
}

static int mkdir_p(const char *path) {
    char tmp[PATH_MAX];
    if (snprintf(tmp, sizeof tmp, "%s", path) >= (int)sizeof tmp) return -1;
    for (char *p = tmp + 1; *p; p++) {
        if (*p == '/') {
            *p = 0;
            if (mkdir(tmp, 0755) && errno != EEXIST) return -1;
            *p = '/';
        }
    }
    if (mkdir(tmp, 0755) && errno != EEXIST) return -1;
    return 0;
}

static int rm_tree(const char *path) {
    struct stat st;
    if (lstat(path, &st)) return errno == ENOENT ? 0 : -1;
    if (S_ISDIR(st.st_mode)) {
        DIR *d = opendir(path);
        if (!d) return -1;
        struct dirent *e;
        char child[PATH_MAX];
        while ((e = readdir(d))) {
            if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, "..")) continue;
            if (join(child, sizeof child, path, e->d_name) == 0) rm_tree(child);
        }
        closedir(d);
        return rmdir(path);
    }
    return unlink(path);
}

static int copy_file(const char *src, const char *dst, mode_t mode) {
    int in = open(src, O_RDONLY);
    if (in < 0) return -1;
    int out = open(dst, O_WRONLY | O_CREAT | O_TRUNC, mode & 0777);
    if (out < 0) { close(in); return -1; }
    static char buf[1 << 20];
    ssize_t n;
    int rc = 0;
    while ((n = read(in, buf, sizeof buf)) > 0) {
        char *p = buf;
        while (n > 0) {
            ssize_t w = write(out, p, (size_t)n);
            if (w <= 0) { rc = -1; break; }
            p += w; n -= w;
        }
        if (rc) break;
    }
    if (n < 0) rc = -1;
    close(in);
    if (close(out)) rc = -1;
    return rc;
}

static int copy_tree(const char *src, const char *dst) {
    struct stat st;
    if (lstat(src, &st)) return -1;
    if (S_ISLNK(st.st_mode)) {
        char target[PATH_MAX];
        ssize_t n = readlink(src, target, sizeof target - 1);
        if (n < 0) return -1;
        target[n] = 0;
        return symlink(target, dst);
    }
    if (S_ISDIR(st.st_mode)) {
        if (mkdir(dst, 0755) && errno != EEXIST) return -1;
        DIR *d = opendir(src);
        if (!d) return -1;
        struct dirent *e;
        char s[PATH_MAX], t[PATH_MAX];
        int rc = 0;
        while ((e = readdir(d))) {
            if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, "..")) continue;
            if (join(s, sizeof s, src, e->d_name) || join(t, sizeof t, dst, e->d_name)) { rc = -1; break; }
            if (copy_tree(s, t)) {
                sd_err("copy failed: %s (%s)\n", s, strerror(errno));
                rc = -1;
                break;
            }
        }
        closedir(d);
        return rc;
    }
    if (S_ISREG(st.st_mode)) return copy_file(src, dst, st.st_mode);
    return 0; /* skip sockets, fifos, devices */
}

/* ------------------------------------------------------------------ */
/* Mach-O parsing                                                      */
/* ------------------------------------------------------------------ */

#define MH_MAGIC32   0xfeedfaceu
#define MH_MAGIC64   0xfeedfacfu
#define FAT_MAGIC32  0xcafebabeu
#define FAT_MAGIC64  0xcafebabfu
#define LC_ENC32     0x21u
#define LC_ENC64     0x2cu
#define MAX_SLICES   16

static uint32_t rd32(const uint8_t *p) { uint32_t v; memcpy(&v, p, 4); return v; }
static void     wr32(uint8_t *p, uint32_t v) { memcpy(p, &v, 4); }
static uint32_t rbe32(const uint8_t *p) {
    return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3];
}
static uint64_t rbe64(const uint8_t *p) { return (uint64_t)rbe32(p) << 32 | rbe32(p + 4); }

typedef struct { uint64_t off, size; } Slice;

typedef struct {
    int      found;
    uint64_t cmd_off;               /* file offset of the encryption command */
    uint32_t cryptoff, cryptsize, cryptid;
    uint32_t cputype, cpusubtype;
} EncInfo;

/* Returns slice count, 0 if not a Mach-O, -1 if malformed. */
static int list_slices(const uint8_t *m, size_t len, Slice *out, int max) {
    if (len < 32) return 0;
    uint32_t be = rbe32(m);
    if (be == FAT_MAGIC32 || be == FAT_MAGIC64) {
        uint32_t n = rbe32(m + 4);
        if (n == 0 || n > (uint32_t)max) return 0;  /* also rejects Java .class files */
        size_t esz = be == FAT_MAGIC32 ? 20 : 32;
        if (8 + (uint64_t)n * esz > len) return 0;
        for (uint32_t i = 0; i < n; i++) {
            const uint8_t *a = m + 8 + i * esz;
            uint64_t off = be == FAT_MAGIC32 ? rbe32(a + 8)  : rbe64(a + 8);
            uint64_t sz  = be == FAT_MAGIC32 ? rbe32(a + 12) : rbe64(a + 16);
            if (off + sz > len || off + sz < off) return -1;
            out[i].off = off;
            out[i].size = sz;
        }
        return (int)n;
    }
    uint32_t le = rd32(m);
    if (le == MH_MAGIC64 || le == MH_MAGIC32) {
        out[0].off = 0;
        out[0].size = len;
        return 1;
    }
    return 0;
}

static int slice_encryption(const uint8_t *m, Slice s, EncInfo *e) {
    memset(e, 0, sizeof *e);
    if (s.size < 32) return -1;
    const uint8_t *h = m + s.off;
    uint32_t magic = rd32(h);
    size_t hsz;
    if (magic == MH_MAGIC64) hsz = 32;
    else if (magic == MH_MAGIC32) hsz = 28;
    else return -1;
    e->cputype    = rd32(h + 4);
    e->cpusubtype = rd32(h + 8);
    uint32_t ncmds = rd32(h + 16), sizeofcmds = rd32(h + 20);
    uint64_t end = hsz + (uint64_t)sizeofcmds;
    if (end > s.size) return -1;
    uint64_t p = hsz;
    for (uint32_t i = 0; i < ncmds; i++) {
        if (p + 8 > end) return -1;
        uint32_t cmd = rd32(h + p), csz = rd32(h + p + 4);
        if (csz < 8 || p + csz > end) return -1;
        if ((cmd == LC_ENC32 || cmd == LC_ENC64) && csz >= 20) {
            e->found     = 1;
            e->cmd_off   = s.off + p;
            e->cryptoff  = rd32(h + p + 8);
            e->cryptsize = rd32(h + p + 12);
            e->cryptid   = rd32(h + p + 16);
            if ((uint64_t)e->cryptoff + e->cryptsize > s.size) return -1;
            return 0;
        }
        p += csz;
    }
    return 0;
}

static const char *cpu_name(uint32_t t, uint32_t st) {
    if (t == 0x0100000c) return (st & 0xff) == 2 ? "arm64e" : "arm64";
    if (t == 12) return "armv7";
    if (t == 0x01000007) return "x86_64";
    return "cpu?";
}

/* ------------------------------------------------------------------ */
/* FairPlay decryption                                                 */
/* ------------------------------------------------------------------ */

#ifdef SD_DEVICE
typedef int (*mremap_encrypted_fn)(void *, size_t, uint32_t, uint32_t, uint32_t);

static int sd_mremap_encrypted(void *addr, size_t len, uint32_t id, uint32_t ct, uint32_t cst) {
    static mremap_encrypted_fn fn;
    static int looked;
    if (!looked) {
        fn = (mremap_encrypted_fn)dlsym(RTLD_DEFAULT, "mremap_encrypted");
        looked = 1;
    }
    if (!fn) { errno = ENOSYS; return -1; }
    return fn(addr, len, id, ct, cst);
}
#endif

/* Reads `size` bytes at `file_off` of the original binary, decrypted, into dst. */
static int fairplay_read(int srcfd, uint64_t file_off, uint32_t size, const EncInfo *e, uint8_t *dst) {
#ifdef SD_DEVICE
    long page = sysconf(_SC_PAGESIZE);
    if (page <= 0 || file_off % (uint64_t)page) { errno = EINVAL; return -1; }
    void *base = mmap(NULL, size, PROT_READ | PROT_EXEC, MAP_PRIVATE, srcfd, (off_t)file_off);
    if (base == MAP_FAILED) return -1;
    if (sd_mremap_encrypted(base, size, e->cryptid, e->cputype, e->cpusubtype) != 0) {
        int err = errno;
        munmap(base, size);
        errno = err;
        return -1;
    }
    memcpy(dst, base, size);
    munmap(base, size);
    return 0;
#else
    (void)e;
    ssize_t r = pread(srcfd, dst, size, (off_t)file_off);
    return r == (ssize_t)size ? 0 : -1;
#endif
}

/* ------------------------------------------------------------------ */
/* Per-binary work                                                     */
/* ------------------------------------------------------------------ */

typedef SDStats Stats;

typedef int (*file_fn)(const char *src, const char *dst, const char *rel, Stats *st);

static int map_file(const char *path, int writable, int *fd_out, uint8_t **map_out, size_t *len_out) {
    int fd = open(path, writable ? O_RDWR : O_RDONLY);
    if (fd < 0) return -1;
    struct stat st;
    if (fstat(fd, &st) || st.st_size < 32) { close(fd); return -1; }
    void *m = mmap(NULL, (size_t)st.st_size, writable ? PROT_READ | PROT_WRITE : PROT_READ,
                   writable ? MAP_SHARED : MAP_PRIVATE, fd, 0);
    if (m == MAP_FAILED) { close(fd); return -1; }
    *fd_out = fd;
    *map_out = m;
    *len_out = (size_t)st.st_size;
    return 0;
}

static int is_macho_quick(const char *path) {
    int fd = open(path, O_RDONLY);
    if (fd < 0) return 0;
    uint8_t b[4];
    ssize_t n = read(fd, b, 4);
    close(fd);
    if (n != 4) return 0;
    uint32_t le = rd32(b), be = rbe32(b);
    return le == MH_MAGIC64 || le == MH_MAGIC32 || be == FAT_MAGIC32 || be == FAT_MAGIC64;
}

static int info_one(const char *src, const char *dst, const char *rel, Stats *st) {
    (void)dst;
    if (!is_macho_quick(src)) return 0;
    int fd; uint8_t *m; size_t len;
    if (map_file(src, 0, &fd, &m, &len)) return 0;
    Slice sl[MAX_SLICES];
    int n = list_slices(m, len, sl, MAX_SLICES);
    if (n > 0) {
        st->binaries++;
        sd_out("%s\n", rel);
        for (int i = 0; i < n; i++) {
            EncInfo e;
            if (slice_encryption(m, sl[i], &e)) { sd_out("    slice %d: malformed\n", i); continue; }
            if (!e.found) sd_out("    %-7s not encrypted (no encryption info)\n", cpu_name(e.cputype, e.cpusubtype));
            else sd_out("    %-7s cryptid=%u  off=0x%x  size=0x%x%s\n", cpu_name(e.cputype, e.cpusubtype),
                        e.cryptid, e.cryptoff, e.cryptsize, e.cryptid ? "  ENCRYPTED" : "");
        }
    }
    munmap(m, len);
    close(fd);
    return 0;
}

static int decrypt_one(const char *src, const char *dst, const char *rel, Stats *st) {
    if (!is_macho_quick(dst)) return 0;
    int fd; uint8_t *m; size_t len;
    if (map_file(dst, 1, &fd, &m, &len)) {
        sd_err("  ! can't open %s: %s\n", rel, strerror(errno));
        return 0;
    }
    Slice sl[MAX_SLICES];
    int n = list_slices(m, len, sl, MAX_SLICES);
    if (n <= 0) { munmap(m, len); close(fd); return 0; }
    st->binaries++;

    int srcfd = -1, encrypted = 0, ok = 1;
    for (int i = 0; i < n; i++) {
        EncInfo e;
        if (slice_encryption(m, sl[i], &e)) {
            sd_err("  ! %s: slice %d is malformed, skipped\n", rel, i);
            continue;
        }
        if (!e.found || e.cryptid == 0) continue;
        encrypted = 1;
        if (srcfd < 0 && (srcfd = open(src, O_RDONLY)) < 0) { ok = 0; break; }

        uint64_t off = sl[i].off + e.cryptoff;
        vlog("  %s [%s] decrypting 0x%x bytes at 0x%llx\n", rel, cpu_name(e.cputype, e.cpusubtype),
             e.cryptsize, (unsigned long long)off);
        if (fairplay_read(srcfd, off, e.cryptsize, &e, m + off)) {
            sd_err("  ! FAILED %s [%s]: %s\n", rel, cpu_name(e.cputype, e.cpusubtype), strerror(errno));
            ok = 0;
            continue;
        }
        wr32(m + e.cmd_off + 16, 0); /* cryptid = 0 */

#ifdef SD_DEVICE
        /* If the output still equals the encrypted input, the kernel didn't decrypt. */
        uint8_t raw[4096];
        size_t cmp = e.cryptsize < sizeof raw ? e.cryptsize : sizeof raw;
        if (pread(srcfd, raw, cmp, (off_t)off) == (ssize_t)cmp && memcmp(raw, m + off, cmp) == 0) {
            sd_err("  ? %s: output identical to encrypted input — decryption may have failed\n", rel);
            st->suspicious++;
        }
#endif
    }
    msync(m, len, MS_SYNC);
    munmap(m, len);
    close(fd);
    if (srcfd >= 0) close(srcfd);

    if (!encrypted) { st->plain++; vlog("  plain %s\n", rel); }
    else if (ok)    { st->decrypted++; sd_out("  decrypted %s\n", rel); }
    else            { st->failed++; }
    g_done++;
    progress(SD_PHASE_DECRYPT);
    return 0;
}

/* Walks src and dst in parallel (dst == src for read-only walks). */
static int walk(const char *src, const char *dst, const char *rel, file_fn fn, Stats *st) {
    struct stat s;
    if (lstat(dst, &s)) return -1;
    if (S_ISDIR(s.st_mode)) {
        DIR *d = opendir(dst);
        if (!d) return -1;
        struct dirent *e;
        char cs[PATH_MAX], cd[PATH_MAX], cr[PATH_MAX];
        while ((e = readdir(d))) {
            if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, "..")) continue;
            if (join(cs, sizeof cs, src, e->d_name) || join(cd, sizeof cd, dst, e->d_name) ||
                join(cr, sizeof cr, rel, e->d_name)) continue;
            walk(cs, cd, cr, fn, st);
        }
        closedir(d);
    } else if (S_ISREG(s.st_mode)) {
        fn(src, dst, rel, st);
    }
    return 0;
}

/* ------------------------------------------------------------------ */
/* ZIP (IPA) writer: deflate or store, ZIP64 end records for >65535    */
/* entries. Individual files and offsets must stay under 4 GB.         */
/* ------------------------------------------------------------------ */

typedef struct {
    char *name;
    uint32_t crc, ext;
    uint64_t csize, usize, off;
    uint16_t method, dtime, ddate;
} ZEntry;

typedef struct {
    FILE *f;
    ZEntry *e;
    size_t n, cap;
    int level;
    int failed;
} Zip;

static void w16(FILE *f, uint16_t v) { uint8_t b[2] = { v & 0xff, v >> 8 }; fwrite(b, 1, 2, f); }
static void w32(FILE *f, uint32_t v) { uint8_t b[4] = { v, v >> 8, v >> 16, v >> 24 }; fwrite(b, 1, 4, f); }
static void w64(FILE *f, uint64_t v) { w32(f, (uint32_t)v); w32(f, (uint32_t)(v >> 32)); }

static void dos_time(time_t t, uint16_t *dtime, uint16_t *ddate) {
    struct tm tm;
    localtime_r(&t, &tm);
    if (tm.tm_year < 80) { *dtime = 0; *ddate = (1 << 5) | 1; return; }
    *dtime = (uint16_t)(tm.tm_hour << 11 | tm.tm_min << 5 | tm.tm_sec / 2);
    *ddate = (uint16_t)((tm.tm_year - 80) << 9 | (tm.tm_mon + 1) << 5 | tm.tm_mday);
}

static int zip_write_data(Zip *z, FILE *in, ZEntry *ent) {
    static unsigned char ibuf[1 << 18], obuf[1 << 18];
    uLong crc = crc32(0L, Z_NULL, 0);
    uint64_t usize = 0, csize = 0;
    size_t n;
    if (ent->method == 0) {
        while ((n = fread(ibuf, 1, sizeof ibuf, in)) > 0) {
            crc = crc32(crc, ibuf, (uInt)n);
            if (fwrite(ibuf, 1, n, z->f) != n) return -1;
            usize += n;
        }
        csize = usize;
    } else {
        z_stream zs;
        memset(&zs, 0, sizeof zs);
        if (deflateInit2(&zs, z->level, Z_DEFLATED, -15, 8, Z_DEFAULT_STRATEGY) != Z_OK) return -1;
        int flush;
        do {
            n = fread(ibuf, 1, sizeof ibuf, in);
            if (ferror(in)) { deflateEnd(&zs); return -1; }
            flush = feof(in) ? Z_FINISH : Z_NO_FLUSH;
            crc = crc32(crc, ibuf, (uInt)n);
            usize += n;
            zs.next_in = ibuf;
            zs.avail_in = (uInt)n;
            do {
                zs.next_out = obuf;
                zs.avail_out = sizeof obuf;
                deflate(&zs, flush);
                size_t have = sizeof obuf - zs.avail_out;
                if (fwrite(obuf, 1, have, z->f) != have) { deflateEnd(&zs); return -1; }
                csize += have;
            } while (zs.avail_out == 0);
        } while (flush != Z_FINISH);
        deflateEnd(&zs);
    }
    ent->crc = (uint32_t)crc;
    ent->usize = usize;
    ent->csize = csize;
    return 0;
}

static int zip_add(Zip *z, const char *path, const char *name, const struct stat *st) {
    ZEntry ent;
    memset(&ent, 0, sizeof ent);
    int isdir = S_ISDIR(st->st_mode), islnk = S_ISLNK(st->st_mode);
    size_t nlen = strlen(name);
    ent.name = malloc(nlen + 2);
    if (!ent.name) return -1;
    memcpy(ent.name, name, nlen + 1);
    if (isdir && (nlen == 0 || name[nlen - 1] != '/')) { ent.name[nlen++] = '/'; ent.name[nlen] = 0; }
    ent.off = (uint64_t)ftello(z->f);
    ent.ext = ((uint32_t)st->st_mode & 0xffff) << 16;
    ent.method = (isdir || islnk || z->level == 0) ? 0 : 8;
    dos_time(st->st_mtime, &ent.dtime, &ent.ddate);
    if (ent.off > 0xffffffffULL) { sd_err("IPA would exceed 4 GB; not supported\n"); free(ent.name); return -1; }

    w32(z->f, 0x04034b50); w16(z->f, 20); w16(z->f, 0x0800); w16(z->f, ent.method);
    w16(z->f, ent.dtime); w16(z->f, ent.ddate);
    w32(z->f, 0); w32(z->f, 0); w32(z->f, 0);          /* crc, sizes: patched below */
    w16(z->f, (uint16_t)nlen); w16(z->f, 0);
    fwrite(ent.name, 1, nlen, z->f);

    if (islnk) {
        char target[PATH_MAX];
        ssize_t n = readlink(path, target, sizeof target);
        if (n < 0) { free(ent.name); return -1; }
        ent.crc = (uint32_t)crc32(crc32(0L, Z_NULL, 0), (const Bytef *)target, (uInt)n);
        ent.usize = ent.csize = (uint64_t)n;
        fwrite(target, 1, (size_t)n, z->f);
    } else if (!isdir) {
        FILE *in = fopen(path, "rb");
        if (!in) { free(ent.name); return -1; }
        int rc = zip_write_data(z, in, &ent);
        fclose(in);
        if (rc) { free(ent.name); return -1; }
    }
    if (ent.usize > 0xffffffffULL || ent.csize > 0xffffffffULL) {
        sd_err("%s is over 4 GB; not supported\n", name);
        free(ent.name);
        return -1;
    }
    off_t end = ftello(z->f);
    fseeko(z->f, (off_t)ent.off + 14, SEEK_SET);
    w32(z->f, ent.crc); w32(z->f, (uint32_t)ent.csize); w32(z->f, (uint32_t)ent.usize);
    fseeko(z->f, end, SEEK_SET);

    if (z->n == z->cap) {
        size_t cap = z->cap ? z->cap * 2 : 1024;
        ZEntry *ne = realloc(z->e, cap * sizeof *ne);
        if (!ne) { free(ent.name); return -1; }
        z->e = ne;
        z->cap = cap;
    }
    z->e[z->n++] = ent;
    g_done++;
    if ((g_done & 31) == 0 || g_done == g_total) progress(SD_PHASE_PACK);
    return 0;
}

static int zip_tree(Zip *z, const char *path, const char *name) {
    struct stat st;
    if (lstat(path, &st)) return -1;
    if (zip_add(z, path, name, &st)) return -1;
    if (!S_ISDIR(st.st_mode)) return 0;
    DIR *d = opendir(path);
    if (!d) return -1;
    struct dirent *e;
    char cp[PATH_MAX], cn[PATH_MAX];
    int rc = 0;
    while ((e = readdir(d))) {
        if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, "..")) continue;
        if (join(cp, sizeof cp, path, e->d_name) || join(cn, sizeof cn, name, e->d_name)) { rc = -1; break; }
        if (zip_tree(z, cp, cn)) { rc = -1; break; }
    }
    closedir(d);
    return rc;
}

static int zip_finish(Zip *z) {
    uint64_t cd_off = (uint64_t)ftello(z->f);
    for (size_t i = 0; i < z->n; i++) {
        ZEntry *e = &z->e[i];
        size_t nlen = strlen(e->name);
        w32(z->f, 0x02014b50); w16(z->f, 0x0314); w16(z->f, 20); w16(z->f, 0x0800);
        w16(z->f, e->method); w16(z->f, e->dtime); w16(z->f, e->ddate);
        w32(z->f, e->crc); w32(z->f, (uint32_t)e->csize); w32(z->f, (uint32_t)e->usize);
        w16(z->f, (uint16_t)nlen); w16(z->f, 0); w16(z->f, 0); w16(z->f, 0); w16(z->f, 0);
        w32(z->f, e->ext); w32(z->f, (uint32_t)e->off);
        fwrite(e->name, 1, nlen, z->f);
    }
    uint64_t cd_end = (uint64_t)ftello(z->f);
    uint64_t cd_size = cd_end - cd_off;
    int need64 = z->n > 0xffff || cd_off > 0xffffffffULL || cd_size > 0xffffffffULL;
    if (need64) {
        w32(z->f, 0x06064b50); w64(z->f, 44); w16(z->f, 0x0314); w16(z->f, 45);
        w32(z->f, 0); w32(z->f, 0); w64(z->f, z->n); w64(z->f, z->n);
        w64(z->f, cd_size); w64(z->f, cd_off);
        w32(z->f, 0x07064b50); w32(z->f, 0); w64(z->f, cd_end); w32(z->f, 1);
    }
    uint16_t cnt = z->n > 0xffff ? 0xffff : (uint16_t)z->n;
    w32(z->f, 0x06054b50); w16(z->f, 0); w16(z->f, 0); w16(z->f, cnt); w16(z->f, cnt);
    w32(z->f, cd_size > 0xffffffffULL ? 0xffffffffu : (uint32_t)cd_size);
    w32(z->f, cd_off > 0xffffffffULL ? 0xffffffffu : (uint32_t)cd_off);
    w16(z->f, 0);
    for (size_t i = 0; i < z->n; i++) free(z->e[i].name);
    free(z->e);
    return ferror(z->f) ? -1 : 0;
}

/* ------------------------------------------------------------------ */
/* Info.plist & app lookup                                             */
/* ------------------------------------------------------------------ */

char *sd_plist_string(const char *app, const char *key) {
#ifdef SD_DEVICE
    char path[PATH_MAX];
    if (join(path, sizeof path, app, "Info.plist")) return NULL;
    FILE *f = fopen(path, "rb");
    if (!f) return NULL;
    fseeko(f, 0, SEEK_END);
    long len = (long)ftello(f);
    fseeko(f, 0, SEEK_SET);
    if (len <= 0 || len > 16 * 1024 * 1024) { fclose(f); return NULL; }
    UInt8 *buf = malloc((size_t)len);
    if (!buf || fread(buf, 1, (size_t)len, f) != (size_t)len) { free(buf); fclose(f); return NULL; }
    fclose(f);
    CFDataRef data = CFDataCreate(NULL, buf, len);
    free(buf);
    if (!data) return NULL;
    CFPropertyListRef pl = CFPropertyListCreateWithData(NULL, data, kCFPropertyListImmutable, NULL, NULL);
    CFRelease(data);
    if (!pl) return NULL;
    char *out = NULL;
    if (CFGetTypeID(pl) == CFDictionaryGetTypeID()) {
        CFStringRef k = CFStringCreateWithCString(NULL, key, kCFStringEncodingUTF8);
        CFTypeRef v = CFDictionaryGetValue((CFDictionaryRef)pl, k);
        if (v && CFGetTypeID(v) == CFStringGetTypeID()) {
            CFIndex max = CFStringGetMaximumSizeForEncoding(CFStringGetLength(v), kCFStringEncodingUTF8) + 1;
            out = malloc((size_t)max);
            if (out && !CFStringGetCString(v, out, max, kCFStringEncodingUTF8)) { free(out); out = NULL; }
        }
        CFRelease(k);
    }
    CFRelease(pl);
    return out;
#else
    (void)app; (void)key;
    return NULL;
#endif
}

int sd_for_each_app(int (*fn)(const char *app_path, void *ctx), void *ctx) {
    DIR *root = opendir(SD_BUNDLE_ROOT);
    if (!root) {
        sd_err("can't read %s: %s (run as root)\n", SD_BUNDLE_ROOT, strerror(errno));
        return -1;
    }
    struct dirent *u;
    char upath[PATH_MAX], apath[PATH_MAX];
    while ((u = readdir(root))) {
        if (u->d_name[0] == '.') continue;
        if (join(upath, sizeof upath, SD_BUNDLE_ROOT, u->d_name)) continue;
        DIR *d = opendir(upath);
        if (!d) continue;
        struct dirent *a;
        while ((a = readdir(d))) {
            size_t l = strlen(a->d_name);
            if (l < 5 || strcmp(a->d_name + l - 4, ".app")) continue;
            if (join(apath, sizeof apath, upath, a->d_name)) continue;
            if (fn(apath, ctx)) { closedir(d); closedir(root); return 1; }
        }
        closedir(d);
    }
    closedir(root);
    return 0;
}

typedef struct { const char *want; char *found; } FindCtx;

static int match_app(const char *app, void *ctx) {
    FindCtx *f = ctx;
    char *bid = sd_plist_string(app, "CFBundleIdentifier");
    int hit = bid && !strcmp(bid, f->want);
    free(bid);
    if (hit) f->found = strdup(app);
    return hit;
}

char *sd_resolve_app(const char *target) {
    struct stat st;
    if (strchr(target, '/') && !stat(target, &st) && S_ISDIR(st.st_mode)) {
        char *rp = realpath(target, NULL);
        return rp;
    }
    FindCtx f = { target, NULL };
    sd_for_each_app(match_app, &f);
    return f.found;
}

/* ------------------------------------------------------------------ */
/* Public operations                                                   */
/* ------------------------------------------------------------------ */

static int count_macho(const char *src, const char *dst, const char *rel, Stats *st) {
    (void)src; (void)rel;
    if (is_macho_quick(dst)) st->binaries++;
    return 0;
}

static int count_entries(const char *path) {
    struct stat st;
    if (lstat(path, &st)) return 0;
    int n = 1;
    if (!S_ISDIR(st.st_mode)) return n;
    DIR *d = opendir(path);
    if (!d) return n;
    struct dirent *e;
    char c[PATH_MAX];
    while ((e = readdir(d))) {
        if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, "..")) continue;
        if (join(c, sizeof c, path, e->d_name) == 0) n += count_entries(c);
    }
    closedir(d);
    return n;
}

static void sanitize(char *s) {
    for (; *s; s++) if (*s == '/' || *s == ' ' || *s == ':') *s = '_';
}

static const char *base_name(const char *p) {
    const char *b = strrchr(p, '/');
    return b ? b + 1 : p;
}

int sd_info_app(const char *app, SDStats *stats) {
    Stats st = {0};
    walk(app, app, base_name(app), info_one, &st);
    if (stats) *stats = st;
    return 0;
}

int sd_decrypt_app(const char *app, const char *outdir, int level, int keep,
                   char *ipa_out, size_t ipa_len, SDStats *stats) {
    Stats st = {0};
    if (stats) *stats = st;
    const char *appname = base_name(app);
    size_t alen = strlen(appname);
    if (alen < 5 || strcmp(appname + alen - 4, ".app")) { sd_err("not an .app bundle: %s\n", app); return 1; }

    char *bid = sd_plist_string(app, "CFBundleIdentifier");
    char *ver = sd_plist_string(app, "CFBundleShortVersionString");
    if (!bid) { bid = strdup(appname); if (bid) bid[alen - 4] = 0; }
    if (!ver) ver = strdup("unknown");
    if (!bid || !ver) { free(bid); free(ver); return 1; }
    sanitize(bid);
    sanitize(ver);

    int rc = 1;
    char work[PATH_MAX], payload[PATH_MAX], dstapp[PATH_MAX], ipa[PATH_MAX], part[PATH_MAX];
    if (mkdir_p(outdir)) { sd_err("can't create %s: %s\n", outdir, strerror(errno)); goto out; }
    snprintf(work, sizeof work, "%s/.work-%d", outdir, (int)getpid());
    snprintf(payload, sizeof payload, "%s/Payload", work);
    snprintf(ipa, sizeof ipa, "%s/%s_%s_decrypted.ipa", outdir, bid, ver);
    snprintf(part, sizeof part, "%s.part", ipa);
    rm_tree(work);
    if (mkdir_p(payload) || join(dstapp, sizeof dstapp, payload, appname)) {
        sd_err("can't create work folder: %s\n", strerror(errno));
        goto out;
    }

    sd_out("App: %s\nOutput: %s\n\nCopying bundle...\n", app, ipa);
    g_done = g_total = 0;
    progress(SD_PHASE_COPY);
    if (copy_tree(app, dstapp)) { sd_err("copying the app failed\n"); goto cleanup; }

    sd_out("Decrypting binaries...\n");
    Stats counted = {0};
    walk(dstapp, dstapp, appname, count_macho, &counted);
    g_done = 0;
    g_total = counted.binaries;
    progress(SD_PHASE_DECRYPT);
    walk(app, dstapp, appname, decrypt_one, &st);

    sd_out("Packing IPA%s...\n", level == 0 ? " (no compression)" : "");
    g_done = 0;
    g_total = count_entries(payload);
    progress(SD_PHASE_PACK);
    Zip z;
    memset(&z, 0, sizeof z);
    z.level = level;
    z.f = fopen(part, "wb");
    int zrc = -1;
    if (z.f) {
        char saved[PATH_MAX];
        if (getcwd(saved, sizeof saved) && chdir(work) == 0) {
            zrc = zip_tree(&z, "Payload", "Payload");
            if (zrc == 0) zrc = zip_finish(&z);
            if (chdir(saved)) { /* not fatal */ }
        }
        if (fclose(z.f)) zrc = -1;
    }
    if (zrc == 0 && rename(part, ipa) == 0) {
        if (geteuid() == 0) {
            if (chown(ipa, 501, 501) || chown(outdir, 501, 501)) { /* not fatal */ }
        }
        rc = (st.failed || st.suspicious) ? 2 : 0;
        if (ipa_out) snprintf(ipa_out, ipa_len, "%s", ipa);
    } else {
        sd_err("writing the IPA failed: %s\n", strerror(errno));
        unlink(part);
    }

    sd_out("\n%d binaries: %d decrypted, %d not encrypted, %d failed\n",
           st.binaries, st.decrypted, st.plain, st.failed);
    if (st.suspicious) sd_err("%d binaries look like they're still encrypted\n", st.suspicious);
    if (rc != 1) sd_out("Done: %s\n", ipa);

cleanup:
    if (keep) sd_out("Kept work folder: %s\n", work);
    else rm_tree(work);
out:
    if (stats) *stats = st;
    free(bid);
    free(ver);
    return rc;
}
