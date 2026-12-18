/* Mac apps without macOS (experimental): importing, describing and running them through the translation layer. */
#include "henge-tl.h"

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <libkern/OSByteOrder.h>
#include <mach-o/fat.h>
#include <mach-o/loader.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#include "henge-ios-jit.h"
#include "henge-vm.h"
#include "../../../tl/dmg/tl_dmg.h"
#include "../../../tl/loader/tl_loader.h"

HengeDualMapping *henge_ios_jit_get_mapping(void);
extern _Atomic int henge_tl_ran; /* henge-vm.c: no Mac starts once this is set */

#define TL_REGION (64u << 20) /* the far end of the JIT region, for a program's code */

int henge_tl_used(void) { return atomic_load(&henge_tl_ran); }

static int is_macho(uint32_t magic) {
    return magic == MH_MAGIC_64 || magic == FAT_MAGIC || magic == FAT_CIGAM || magic == FAT_MAGIC_64 || magic == FAT_CIGAM_64;
}

int henge_tl_import_dmg(const char *dmg, const char *dir, char *err, size_t errlen) {
    TlDisk *disk = tl_disk_open(dmg, err, errlen);
    if (!disk) return -1;
    TlVolume *vol = tl_volume_open(disk, err, errlen);
    if (!vol) {
        tl_disk_close(disk);
        return -1;
    }
    TlNode root;
    if (tl_volume_lookup(vol, "/", &root) != 0) {
        snprintf(err, errlen, "The disk image's volume has no top folder.");
        tl_volume_close(vol), tl_disk_close(disk);
        return -1;
    }
    /* What to copy: names first, as copying while listing would walk the catalog twice at once. */
    __block char **names = NULL;
    __block int count = 0;
    tl_volume_list(vol, &root, ^int(const char *name, const TlNode *node) {
        if (name[0] == '.') return 0;
        size_t len = strlen(name);
        int app = S_ISDIR(node->mode) && len > 4 && !strcasecmp(name + len - 4, ".app");
        int program = 0;
        if (S_ISREG(node->mode) && node->size >= 4) {
            uint32_t magic = 0;
            if (tl_volume_read(vol, node, 0, &magic, 4) == 4) program = is_macho(magic);
        }
        if (!app && !program) return 0;
        char **more = realloc(names, sizeof *names * (size_t)(count + 1));
        if (!more) return 1;
        names = more;
        names[count++] = strdup(name);
        return 0;
    });
    int copied = 0;
    for (int i = 0; i < count; i++) {
        char from[1100], to[2048];
        snprintf(from, sizeof from, "/%s", names[i]);
        snprintf(to, sizeof to, "%s/%s", dir, names[i]);
        char why[512] = "";
        if (tl_volume_extract(vol, from, to, why, sizeof why) == 0) copied++;
        else snprintf(err, errlen, "Could not copy %s: %s", names[i], why);
        free(names[i]);
    }
    free(names);
    tl_volume_close(vol);
    tl_disk_close(disk);
    if (!copied && count) return -1;
    if (!count) snprintf(err, errlen, "The disk image holds no app or program at its top level.");
    return copied;
}

/* The arm64 slice's load commands: which libraries it links and what platform it was built for. */
static void scan_slice(int fd, uint64_t off, HengeTlInfo *info, int *appkit, int *swiftui, int *catalyst) {
    struct mach_header_64 mh;
    if (pread(fd, &mh, sizeof mh, (off_t)off) != sizeof mh || mh.magic != MH_MAGIC_64 || mh.sizeofcmds > (1u << 24)) return;
    uint8_t *cmds = malloc(mh.sizeofcmds);
    if (!cmds || pread(fd, cmds, mh.sizeofcmds, (off_t)(off + sizeof mh)) != (ssize_t)mh.sizeofcmds) {
        free(cmds);
        return;
    }
    for (uint32_t i = 0, at = 0; i < mh.ncmds && at + sizeof(struct load_command) <= mh.sizeofcmds; i++) {
        const struct load_command *lc = (const void *)(cmds + at);
        if (!lc->cmdsize || at + lc->cmdsize > mh.sizeofcmds) break;
        if (lc->cmd == LC_LOAD_DYLIB || lc->cmd == LC_LOAD_WEAK_DYLIB || lc->cmd == LC_REEXPORT_DYLIB ||
            lc->cmd == LC_LAZY_LOAD_DYLIB || lc->cmd == LC_LOAD_UPWARD_DYLIB) {
            const struct dylib_command *d = (const void *)lc;
            if (d->dylib.name.offset < lc->cmdsize) {
                const char *name = (const char *)lc + d->dylib.name.offset;
                size_t room = lc->cmdsize - d->dylib.name.offset;
                if (memchr(name, 0, room)) {
                    info->libraries++;
                    if (strstr(name, "/AppKit.framework/") || strstr(name, "/Cocoa.framework/")) *appkit = 1;
                    if (strstr(name, "/SwiftUI.framework/")) *swiftui = 1;
                    if (strstr(name, "/System/iOSSupport/") || strstr(name, "/UIKit.framework/")) *catalyst = 1;
                }
            }
        } else if (lc->cmd == LC_BUILD_VERSION && ((const struct build_version_command *)lc)->platform == PLATFORM_MACCATALYST) {
            *catalyst = 1;
        }
        at += lc->cmdsize;
    }
    free(cmds);
}

/* One Mach-O file's arm64 code (the whole file, or its slice of a universal one): see scan_slice. */
static void scan_file(const char *path, HengeTlInfo *info, int *appkit, int *swiftui, int *catalyst) {
    int fd = open(path, O_RDONLY);
    if (fd >= 0) {
        uint32_t magic = 0;
        if (pread(fd, &magic, 4, 0) == 4) {
            if (magic == MH_MAGIC_64) scan_slice(fd, 0, info, appkit, swiftui, catalyst);
            else if (magic == FAT_CIGAM || magic == FAT_CIGAM_64) { /* universal: big-endian table */
                struct fat_header fh;
                if (pread(fd, &fh, sizeof fh, 0) == sizeof fh) {
                    uint32_t n = OSSwapBigToHostInt32(fh.nfat_arch);
                    int wide = magic == FAT_CIGAM_64;
                    for (uint32_t i = 0; i < n && i < 16; i++) {
                        uint64_t off = 0;
                        int32_t cpu = 0;
                        if (wide) {
                            struct fat_arch_64 a;
                            if (pread(fd, &a, sizeof a, (off_t)(sizeof fh + i * sizeof a)) != sizeof a) break;
                            cpu = (int32_t)OSSwapBigToHostInt32((uint32_t)a.cputype), off = OSSwapBigToHostInt64(a.offset);
                        } else {
                            struct fat_arch a;
                            if (pread(fd, &a, sizeof a, (off_t)(sizeof fh + i * sizeof a)) != sizeof a) break;
                            cpu = (int32_t)OSSwapBigToHostInt32((uint32_t)a.cputype), off = OSSwapBigToHostInt32(a.offset);
                        }
                        if (cpu == CPU_TYPE_ARM64) {
                            scan_slice(fd, off, info, appkit, swiftui, catalyst);
                            break;
                        }
                    }
                }
            }
        }
        close(fd);
    }
}

/* An app's own frameworks and libraries (Contents/Frameworks): a Chromium or Electron app's program links only
   libSystem and loads its framework, which is where AppKit shows. */
static void scan_frameworks(const char *app, int *appkit, int *swiftui, int *catalyst) {
    char dir[1100];
    snprintf(dir, sizeof dir, "%s/Contents/Frameworks", app);
    DIR *d = opendir(dir);
    if (!d) return;
    struct dirent *e;
    while ((e = readdir(d))) {
        size_t n = strlen(e->d_name);
        char bin[2400];
        HengeTlInfo scratch;
        memset(&scratch, 0, sizeof scratch);
        if (n > 10 && !strcmp(e->d_name + n - 10, ".framework")) {
            snprintf(bin, sizeof bin, "%s/%s/%.*s", dir, e->d_name, (int)(n - 10), e->d_name);
            struct stat st;
            if (stat(bin, &st) != 0) snprintf(bin, sizeof bin, "%s/%s/Versions/Current/%.*s", dir, e->d_name, (int)(n - 10), e->d_name);
        } else if (n > 6 && !strcmp(e->d_name + n - 6, ".dylib")) {
            snprintf(bin, sizeof bin, "%s/%s", dir, e->d_name);
        } else continue;
        scan_file(bin, &scratch, appkit, swiftui, catalyst);
    }
    closedir(d);
}

int henge_tl_info(const char *path, HengeTlInfo *info, char *err, size_t errlen) {
    memset(info, 0, sizeof *info);
    TlAppInfo ai;
    if (tl_app_info(path, &ai, err, errlen) != 0) return -1;
    struct stat st;
    if (stat(path, &st) != 0) return snprintf(err, errlen, "%s", strerror(errno)), -1;
    if (S_ISDIR(st.st_mode)) snprintf(info->executable, sizeof info->executable, "%s/Contents/MacOS/%s", path, ai.executable);
    else snprintf(info->executable, sizeof info->executable, "%s", path);
    const char *base = strrchr(path, '/');
    snprintf(info->name, sizeof info->name, "%s", ai.name[0] ? ai.name : base ? base + 1 : path);
    snprintf(info->identifier, sizeof info->identifier, "%s", ai.identifier);
    snprintf(info->min_macos, sizeof info->min_macos, "%s", ai.min_macos[0] ? ai.min_macos : ai.build_min_macos);
    info->arm64 = ai.has_arm64 || ai.has_arm64e;
    info->x86_64 = ai.has_x86_64;
    int appkit = 0, swiftui = 0, catalyst = 0;
    scan_file(info->executable, info, &appkit, &swiftui, &catalyst);
    if (S_ISDIR(st.st_mode)) scan_frameworks(path, &appkit, &swiftui, &catalyst);
    info->kind = !info->arm64 ? HENGE_TL_INTEL : catalyst ? HENGE_TL_CATALYST : appkit ? HENGE_TL_APPKIT
               : swiftui ? HENGE_TL_SWIFTUI : HENGE_TL_PROGRAM;
    return 0;
}

/* ---- running ---- */

static _Atomic int exit_code;

/* The program's exit() ends its own thread, not Henge. */
static void guest_exit(int code) {
    fflush(NULL);
    atomic_store(&exit_code, code);
    pthread_exit(NULL);
}

static void *shim_lookup(const char *install_name, const char *symbol) {
    if (!strstr(install_name, "libSystem")) return NULL;
    if (!strcmp(symbol, "_exit") || !strcmp(symbol, "__exit") || !strcmp(symbol, "__Exit")) return (void *)guest_exit;
    return NULL;
}

static void log_line(const char *line) { fprintf(stderr, "%s\n", line); }

typedef struct RunArgs {
    TlImage *exe;
    const char *path;
} RunArgs;

static void *run_thread(void *opaque) {
    RunArgs *a = opaque;
    const char *argv[] = {a->path, NULL};
    static char home[1100];
    const char *tmp = getenv("TMPDIR");
    snprintf(home, sizeof home, "HOME=%s", tmp && *tmp ? tmp : "/tmp"); /* the app's own temporary folder on iOS */
    const char *envp[] = {home, NULL};
    atomic_store(&exit_code, tl_run_main(a->exe, 1, argv, envp));
    fflush(NULL);
    return NULL;
}

/* One program per launch: the loader has no unloading, and the Objective-C and Swift runtimes keep pointing at what
   a program registered, so a second one cannot reuse the region (nor, with the same classes, share the runtimes). */
static _Atomic int runs;
int henge_tl_ran_program(void) { return atomic_load(&runs); }
void henge_tl_mark_ran(void) { atomic_store(&runs, 1); }

int henge_tl_run(const char *path, const char *out_path, char *err, size_t errlen) {
    if (atomic_load(&runs)) return snprintf(err, errlen, "One program per launch: quit Henge (swipe it away) and open it again to run another."), -1;
    int vm = henge_vm_state();
    if (vm == 1 || vm == 3 || vm == 4) return snprintf(err, errlen, "Stop the Mac first: a Mac app and a Mac cannot run at once."), -1;
    HengeDualMapping *jit = henge_ios_jit_get_mapping();
    if (!jit || !jit->rw_addr || !jit->rx_addr) return snprintf(err, errlen, "Turn on JIT first."), -1;
    if (jit->size < 4 * (size_t)TL_REGION) return snprintf(err, errlen, "The JIT region is too small."), -1;
    TlHost host;
    memset(&host, 0, sizeof host);
    size_t at = jit->size - TL_REGION;
    tl_host_init_region(&host, jit->rx_addr + at, jit->rw_addr + at, TL_REGION);
    host.map_install_name = tl_ios_map_install_name;
    host.shim_lookup = shim_lookup;
    host.log = log_line;
    /* From here part of the JIT region may be remapped for the program's data: no Mac in this launch. */
    atomic_store(&henge_tl_ran, 1);
    atomic_store(&runs, 1);
    fprintf(stderr, "henge: tl: loading %s\n", path);
    TlImage *exe = tl_load(&host, path, err, errlen);
    if (!exe) {
        fprintf(stderr, "henge: tl: %s\n", err);
        return -1;
    }
    fprintf(stderr, "henge: tl: loaded at %p, %zu bytes, %d missing symbols\n", tl_image_base(exe), tl_image_size(exe), tl_missing_count());
    /* Not tl_adopt_main_bundle: it hands the whole process's main bundle to the program, and Henge reads its own
       (resources, its build) for the rest of the launch. A program without windows gets by without; an app with
       windows will need it, with Henge's own reads kept apart first. */
    int out = open(out_path, O_CREAT | O_TRUNC | O_WRONLY, 0644);
    fflush(NULL);
    int saved1 = dup(1), saved2 = dup(2);
    if (out >= 0) dup2(out, 1), dup2(out, 2);
    atomic_store(&exit_code, -1);
    RunArgs a = {exe, path};
    pthread_attr_t attr;
    pthread_attr_init(&attr);
    pthread_attr_setstacksize(&attr, 8u << 20);
    pthread_t t;
    int started = pthread_create(&t, &attr, run_thread, &a) == 0;
    pthread_attr_destroy(&attr);
    if (started) pthread_join(t, NULL);
    fflush(NULL);
    if (saved1 >= 0) dup2(saved1, 1), close(saved1);
    if (saved2 >= 0) dup2(saved2, 2), close(saved2);
    if (out >= 0) close(out);
    if (!started) return snprintf(err, errlen, "No thread for the program."), -1;
    int code = atomic_load(&exit_code);
    fprintf(stderr, "henge: tl: %s returned %d\n", path, code);
    return code;
}


/* ---- built-in streaming tar extractor (USTAR + PAX + GNU LongLink + base-256) ---- */
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>

static unsigned long long g_tl_tar_done = 0;
static unsigned long long g_tl_tar_total = 0;

void henge_tl_tar_progress(unsigned long long *done, unsigned long long *total) {
    if (done) *done = __atomic_load_n(&g_tl_tar_done, __ATOMIC_RELAXED);
    if (total) *total = __atomic_load_n(&g_tl_tar_total, __ATOMIC_RELAXED);
}

static void tl_tar_set_err(char *err, size_t errlen, const char *fmt, ...) {
    if (!err || errlen == 0) return;
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(err, errlen, fmt, ap);
    va_end(ap);
}

static int tl_tar_is_zero(const unsigned char *h) {
    for (int i = 0; i < 512; i++) if (h[i]) return 0;
    return 1;
}

static int tl_tar_parse_num(const unsigned char *p, size_t n, uint64_t *out, int allow_b256) {
    if (allow_b256 && n > 0 && (p[0] & 0x80u)) {
        if (p[0] & 0x40u) return 0;
        uint64_t v = p[0] & 0x7fu;
        for (size_t i = 1; i < n; i++) {
            if (v > (UINT64_MAX >> 8)) return 0;
            v = (v << 8) | p[i];
        }
        *out = v;
        return 1;
    }
    size_t i = 0;
    while (i < n && (p[i] == ' ' || p[i] == '\0')) i++;
    if (i == n) { *out = 0; return 1; }
    uint64_t v = 0;
    int any = 0;
    for (; i < n && p[i] >= '0' && p[i] <= '7'; i++) {
        if (v > (UINT64_MAX >> 3)) return 0;
        v = (v << 3) | (uint64_t)(p[i] - '0');
        any = 1;
    }
    if (!any) return 0;
    if (i < n && p[i] != ' ' && p[i] != '\0') return 0;
    *out = v;
    return 1;
}

static int tl_tar_checksum_ok(const unsigned char *h) {
    uint64_t stored = 0;
    if (!tl_tar_parse_num(h + 148, 8, &stored, 0)) return 0;
    unsigned long usum = 0;
    long ssum = 0;
    for (int i = 0; i < 512; i++) {
        unsigned char c = (i >= 148 && i < 156) ? (unsigned char)' ' : h[i];
        usum += c;
        ssum += (signed char)c;
    }
    return ((uint64_t)usum == stored) || ((int64_t)stored == (int64_t)ssum);
}

static int tl_tar_sanitize_rel(const char *in, char *out, size_t outsz) {
    if (!in || outsz < 2) return 0;
    out[0] = '\0';
    size_t len = 0;
    const char *p = in;
    while (*p) {
        while (*p == '/') p++;
        if (!*p) break;
        const char *end = strchr(p, '/');
        size_t clen = end ? (size_t)(end - p) : strlen(p);
        if (clen == 1 && p[0] == '.') {
            p = end ? end : p + clen;
            continue;
        }
        if (clen == 2 && p[0] == '.' && p[1] == '.') {
            return 0;
        }
        if (len + (len ? 1 : 0) + clen >= outsz) return 0;
        if (len) out[len++] = '/';
        memcpy(out + len, p, clen);
        len += clen;
        out[len] = '\0';
        p = end ? end : p + clen;
    }
    return 1;
}

static int tl_tar_is_junk(const char *rel) {
    if (!rel || !rel[0]) return 1;
    if (strcmp(rel, "__MACOSX") == 0 || strncmp(rel, "__MACOSX/", 9) == 0) return 1;
    const char *base = strrchr(rel, '/');
    base = base ? base + 1 : rel;
    if (base[0] == '.' && base[1] == '_') return 1;
    if (strcmp(base, ".DS_Store") == 0) return 1;
    const char *p = rel;
    while (*p) {
        const char *sl = strchr(p, '/');
        size_t len = sl ? (size_t)(sl - p) : strlen(p);
        if ((len == 9 && memcmp(p, "PaxHeader", 9) == 0) ||
            (len > 11 && memcmp(p, "PaxHeaders.", 11) == 0)) return 1;
        if (!sl) break;
        p = sl + 1;
    }
    return 0;
}

static int tl_tar_mkdirs_under(const char *base, const char *rel, mode_t leaf_mode) {
    char tmp[PATH_MAX];
    int bn = snprintf(tmp, sizeof(tmp), "%s", base);
    if (bn <= 0 || (size_t)bn >= sizeof(tmp)) { errno = ENAMETOOLONG; return -1; }
    while (bn > 1 && tmp[bn - 1] == '/') tmp[--bn] = '\0';
    if (mkdir(tmp, 0755) != 0 && errno != EEXIST) {
        struct stat st;
        if (stat(tmp, &st) != 0 || !S_ISDIR(st.st_mode)) return -1;
    }
    if (!rel || !rel[0]) return 0;
    const char *p = rel;
    while (*p) {
        while (*p == '/') p++;
        if (!*p) break;
        const char *end = strchr(p, '/');
        size_t clen = end ? (size_t)(end - p) : strlen(p);
        if ((size_t)bn + 1 + clen >= sizeof(tmp)) { errno = ENAMETOOLONG; return -1; }
        tmp[bn++] = '/';
        memcpy(tmp + bn, p, clen);
        bn += (int)clen;
        tmp[bn] = '\0';
        mode_t m = end ? 0755 : leaf_mode;
        if (mkdir(tmp, m) != 0 && errno != EEXIST) {
            struct stat st;
            if (stat(tmp, &st) != 0 || !S_ISDIR(st.st_mode)) return -1;
        }
        p = end ? end : p + clen;
    }
    return 0;
}

static void tl_tar_parent(const char *rel, char *parent, size_t psz) {
    const char *sl = strrchr(rel, '/');
    if (!sl) { parent[0] = '\0'; return; }
    size_t n = (size_t)(sl - rel);
    if (n >= psz) n = psz - 1;
    memcpy(parent, rel, n);
    parent[n] = '\0';
}

static int tl_tar_write_all(int fd, const unsigned char *buf, size_t n) {
    size_t off = 0;
    while (off < n) {
        ssize_t w = write(fd, buf + off, n - off);
        if (w < 0) {
            if (errno == EINTR) continue;
            return -1;
        }
        off += (size_t)w;
    }
    return 0;
}

static int tl_tar_skip(FILE *fp, uint64_t n, uint64_t *pos) {
    if (n == 0) return 0;
    if (n <= (uint64_t)INT64_MAX && fseeko(fp, (off_t)n, SEEK_CUR) == 0) {
        *pos += n;
        __atomic_store_n(&g_tl_tar_done, (unsigned long long)(*pos), __ATOMIC_RELAXED);
        return 0;
    }
    return -1;
}

static char *tl_tar_read_meta(FILE *fp, uint64_t size, uint64_t *pos, char *err, size_t errlen) {
    if (size > 16ULL * 1024ULL * 1024ULL) {
        tl_tar_set_err(err, errlen, "tar metadata block too large (%llu bytes)", (unsigned long long)size);
        return NULL;
    }
    char *m = malloc((size_t)size + 1);
    if (!m) {
        tl_tar_set_err(err, errlen, "out of memory reading tar metadata");
        return NULL;
    }
    size_t got = size ? fread(m, 1, (size_t)size, fp) : 0;
    if (got != (size_t)size) {
        free(m);
        tl_tar_set_err(err, errlen, "truncated tar metadata block");
        return NULL;
    }
    m[size] = '\0';
    *pos += got;
    uint64_t pad = (512ULL - (size & 511ULL)) & 511ULL;
    if (tl_tar_skip(fp, pad, pos) != 0) {
        free(m);
        tl_tar_set_err(err, errlen, "failed to skip tar metadata padding");
        return NULL;
    }
    return m;
}

static void tl_tar_parse_pax(const char *buf, size_t len,
                             char **out_path, char **out_link,
                             int *out_has_size, uint64_t *out_size) {
    size_t pos = 0;
    while (pos < len) {
        size_t start = pos;
        size_t rlen = 0;
        while (pos < len && buf[pos] >= '0' && buf[pos] <= '9') {
            if (rlen > (len - start)) break;
            rlen = rlen * 10 + (size_t)(buf[pos] - '0');
            pos++;
        }
        if (rlen < 5 || pos >= len || buf[pos] != ' ' || start + rlen > len) break;
        size_t kv_start = pos + 1;
        size_t kv_end = start + rlen;
        if (buf[kv_end - 1] == '\n') kv_end--;
        const char *eq = memchr(buf + kv_start, '=', kv_end - kv_start);
        if (eq) {
            size_t klen = (size_t)(eq - (buf + kv_start));
            const char *val = eq + 1;
            size_t vlen = (size_t)((buf + kv_end) - val);
            if (klen == 4 && memcmp(buf + kv_start, "path", 4) == 0) {
                free(*out_path);
                *out_path = malloc(vlen + 1);
                if (*out_path) { memcpy(*out_path, val, vlen); (*out_path)[vlen] = '\0'; }
            } else if (klen == 8 && memcmp(buf + kv_start, "linkpath", 8) == 0) {
                free(*out_link);
                *out_link = malloc(vlen + 1);
                if (*out_link) { memcpy(*out_link, val, vlen); (*out_link)[vlen] = '\0'; }
            } else if (klen == 4 && memcmp(buf + kv_start, "size", 4) == 0) {
                uint64_t sv = 0;
                int ok = (vlen > 0);
                for (size_t j = 0; j < vlen; j++) {
                    if (val[j] < '0' || val[j] > '9' || sv > (UINT64_MAX / 10)) { ok = 0; break; }
                    uint64_t d = (uint64_t)(val[j] - '0');
                    if (sv == UINT64_MAX / 10 && d > UINT64_MAX % 10) { ok = 0; break; }
                    sv = sv * 10 + d;
                }
                if (ok) { *out_has_size = 1; *out_size = sv; }
            }
        }
        pos = start + rlen;
    }
}

static int tl_tar_copy_fd_fallback(const char *src, const char *dst, unsigned char *buf, size_t bufsz, char *err, size_t errlen) {
    int in_fd = open(src, O_RDONLY);
    if (in_fd < 0) {
        tl_tar_set_err(err, errlen, "hardlink target open failed: %s (%s)", src, strerror(errno));
        return -1;
    }
    struct stat st;
    if (fstat(in_fd, &st) != 0 || !S_ISREG(st.st_mode)) {
        close(in_fd);
        tl_tar_set_err(err, errlen, "hardlink target is not a regular file: %s", src);
        return -1;
    }
    int out_fd = open(dst, O_WRONLY | O_CREAT | O_EXCL, 0644);
    if (out_fd < 0) {
        close(in_fd);
        tl_tar_set_err(err, errlen, "hardlink copy create failed: %s (%s)", dst, strerror(errno));
        return -1;
    }
    for (;;) {
        ssize_t r = read(in_fd, buf, bufsz);
        if (r < 0) {
            if (errno == EINTR) continue;
            close(in_fd); close(out_fd);
            tl_tar_set_err(err, errlen, "hardlink copy read failed: %s", strerror(errno));
            return -1;
        }
        if (r == 0) break;
        if (tl_tar_write_all(out_fd, buf, (size_t)r) != 0) {
            close(in_fd); close(out_fd);
            tl_tar_set_err(err, errlen, "hardlink copy write failed: %s", strerror(errno));
            return -1;
        }
    }
    fchmod(out_fd, (st.st_mode & 0777) | 0600);
    close(in_fd);
    if (close(out_fd) != 0) {
        tl_tar_set_err(err, errlen, "hardlink copy close failed: %s", strerror(errno));
        return -1;
    }
    return 0;
}

int henge_tl_import_tar(const char *tar_path, const char *dest_dir, char *err, size_t errlen) {
    if (err && errlen) err[0] = '\0';
    __atomic_store_n(&g_tl_tar_done, 0, __ATOMIC_RELAXED);
    __atomic_store_n(&g_tl_tar_total, 0, __ATOMIC_RELAXED);

    if (!tar_path || !dest_dir) {
        tl_tar_set_err(err, errlen, "invalid tar arguments");
        return -1;
    }
    struct stat arch_st;
    if (stat(tar_path, &arch_st) != 0) {
        tl_tar_set_err(err, errlen, "cannot stat %s: %s", tar_path, strerror(errno));
        return -1;
    }
    FILE *fp = fopen(tar_path, "rb");
    if (!fp) {
        tl_tar_set_err(err, errlen, "cannot open %s: %s", tar_path, strerror(errno));
        return -1;
    }
    const size_t bufsz = 1024 * 1024;
    unsigned char *buf = malloc(bufsz);
    if (!buf) {
        fclose(fp);
        tl_tar_set_err(err, errlen, "out of memory allocating tar buffer");
        return -1;
    }
    if (tl_tar_mkdirs_under(dest_dir, NULL, 0755) != 0) {
        free(buf); fclose(fp);
        tl_tar_set_err(err, errlen, "cannot create destination %s: %s", dest_dir, strerror(errno));
        return -1;
    }

    __atomic_store_n(&g_tl_tar_total, (unsigned long long)arch_st.st_size, __ATOMIC_RELAXED);

    char base[PATH_MAX];
    int blen = snprintf(base, sizeof(base), "%s", dest_dir);
    if (blen <= 0 || (size_t)blen >= sizeof(base)) {
        free(buf); fclose(fp);
        tl_tar_set_err(err, errlen, "destination path too long");
        return -1;
    }
    while (blen > 1 && base[blen - 1] == '/') base[--blen] = '\0';

    unsigned char hdr[512];
    char *pax_path = NULL, *pax_link = NULL;
    char *gnu_long_name = NULL, *gnu_long_link = NULL;
    int pax_has_size = 0;
    uint64_t pax_size = 0;
    uint64_t pos = 0;
    int entries = 0;
    int meta_seen = 0;
    int rc = 0;

    for (;;) {
        size_t got = fread(hdr, 1, 512, fp);
        if (got == 0) {
            if (entries == 0 && !meta_seen) {
                tl_tar_set_err(err, errlen, "empty tar archive");
                rc = -1;
            }
            break;
        }
        if (got != 512) {
            tl_tar_set_err(err, errlen, "truncated tar header");
            rc = -1;
            break;
        }
        pos += 512;
        __atomic_store_n(&g_tl_tar_done, (unsigned long long)pos, __ATOMIC_RELAXED);

        if (entries == 0 && !meta_seen) {
            if (hdr[0] == 0x1f && hdr[1] == 0x8b) {
                tl_tar_set_err(err, errlen, "gzip tar (.tar.gz/.tgz) is not supported; repack with tar -cf (no -z)");
                rc = -1; break;
            }
            if (hdr[0] == 'B' && hdr[1] == 'Z' && hdr[2] == 'h') {
                tl_tar_set_err(err, errlen, "bzip2 tar is not supported; repack with tar -cf");
                rc = -1; break;
            }
            if (hdr[0] == 0xfd && hdr[1] == '7' && hdr[2] == 'z' && hdr[3] == 'X' && hdr[4] == 'Z' && hdr[5] == 0x00) {
                tl_tar_set_err(err, errlen, "xz tar is not supported; repack with tar -cf");
                rc = -1; break;
            }
        }
        if (tl_tar_is_zero(hdr)) break;

        if (!tl_tar_checksum_ok(hdr)) {
            tl_tar_set_err(err, errlen, "corrupt tar header checksum");
            rc = -1; break;
        }

        uint64_t hdr_mode = 0644, hdr_size = 0;
        if (!tl_tar_parse_num(hdr + 100, 8, &hdr_mode, 1) ||
            !tl_tar_parse_num(hdr + 124, 12, &hdr_size, 1)) {
            tl_tar_set_err(err, errlen, "invalid tar header mode/size");
            rc = -1; break;
        }
        unsigned char type = hdr[156];

        if (type == 'x') {
            meta_seen = 1;
            char *m = tl_tar_read_meta(fp, hdr_size, &pos, err, errlen);
            if (!m) { rc = -1; break; }
            tl_tar_parse_pax(m, (size_t)hdr_size, &pax_path, &pax_link, &pax_has_size, &pax_size);
            free(m);
            continue;
        }
        if (type == 'g' || type == 'X') {
            meta_seen = 1;
            uint64_t pad = (512ULL - (hdr_size & 511ULL)) & 511ULL;
            if (tl_tar_skip(fp, hdr_size + pad, &pos) != 0) {
                tl_tar_set_err(err, errlen, "failed to skip global pax header");
                rc = -1; break;
            }
            continue;
        }
        if (type == 'L') {
            meta_seen = 1;
            free(gnu_long_name);
            gnu_long_name = tl_tar_read_meta(fp, hdr_size, &pos, err, errlen);
            if (!gnu_long_name) { rc = -1; break; }
            continue;
        }
        if (type == 'K') {
            meta_seen = 1;
            free(gnu_long_link);
            gnu_long_link = tl_tar_read_meta(fp, hdr_size, &pos, err, errlen);
            if (!gnu_long_link) { rc = -1; break; }
            continue;
        }

        char raw_name[512];
        char raw_link[256];
        const char *chosen_name = NULL;
        const char *chosen_link = NULL;

        if (pax_path) chosen_name = pax_path;
        else if (gnu_long_name) chosen_name = gnu_long_name;
        else {
            char name_part[101], prefix_part[156];
            memcpy(name_part, hdr, 100); name_part[100] = '\0';
            prefix_part[0] = '\0';
            if (memcmp(hdr + 257, "ustar\0", 6) == 0 && hdr[345] != '\0') {
                memcpy(prefix_part, hdr + 345, 155); prefix_part[155] = '\0';
            }
            if (prefix_part[0]) snprintf(raw_name, sizeof(raw_name), "%s/%s", prefix_part, name_part);
            else snprintf(raw_name, sizeof(raw_name), "%s", name_part);
            chosen_name = raw_name;
        }

        if (pax_link) chosen_link = pax_link;
        else if (gnu_long_link) chosen_link = gnu_long_link;
        else {
            memcpy(raw_link, hdr + 157, 100); raw_link[100] = '\0';
            chosen_link = raw_link;
        }

        uint64_t fsize = pax_has_size ? pax_size : hdr_size;
        uint64_t pad = (512ULL - (fsize & 511ULL)) & 511ULL;

        char rel[PATH_MAX];
        char link_target[PATH_MAX];
        int name_ok = tl_tar_sanitize_rel(chosen_name, rel, sizeof(rel));
        int link_len = snprintf(link_target, sizeof(link_target), "%s", chosen_link ? chosen_link : "");

        free(pax_path); pax_path = NULL;
        free(pax_link); pax_link = NULL;
        free(gnu_long_name); gnu_long_name = NULL;
        free(gnu_long_link); gnu_long_link = NULL;
        pax_has_size = 0; pax_size = 0;

        if (!name_ok || link_len < 0 || (size_t)link_len >= sizeof(link_target)) {
            tl_tar_set_err(err, errlen, "unsafe or too-long path in tar archive");
            rc = -1; break;
        }

        if (tl_tar_is_junk(rel)) {
            if (tl_tar_skip(fp, fsize + pad, &pos) != 0) {
                tl_tar_set_err(err, errlen, "failed to skip ignored tar entry");
                rc = -1; break;
            }
            continue;
        }

        char full[PATH_MAX];
        char parent[PATH_MAX];
        if (snprintf(full, sizeof(full), "%s/%s", base, rel) >= (int)sizeof(full)) {
            tl_tar_set_err(err, errlen, "extracted path too long: %s", rel);
            rc = -1; break;
        }
        tl_tar_parent(rel, parent, sizeof(parent));

        if (type == '5') {
            mode_t dmode = ((mode_t)hdr_mode & 0777) | 0700;
            if (tl_tar_mkdirs_under(base, rel, dmode) != 0) {
                tl_tar_set_err(err, errlen, "mkdir %s failed: %s", rel, strerror(errno));
                rc = -1; break;
            }
            if (tl_tar_skip(fp, fsize + pad, &pos) != 0) {
                tl_tar_set_err(err, errlen, "skip dir payload failed");
                rc = -1; break;
            }
            entries++;
        } else if (type == '2') {
            if (tl_tar_mkdirs_under(base, parent, 0755) != 0) {
                tl_tar_set_err(err, errlen, "mkdir parent %s failed: %s", parent, strerror(errno));
                rc = -1; break;
            }
            unlink(full);
            if (symlink(link_target, full) != 0) {
                tl_tar_set_err(err, errlen, "symlink %s -> %s failed: %s", rel, link_target, strerror(errno));
                rc = -1; break;
            }
            if (tl_tar_skip(fp, fsize + pad, &pos) != 0) {
                tl_tar_set_err(err, errlen, "skip symlink payload failed");
                rc = -1; break;
            }
            entries++;
        } else if (type == '1') {
            char target_rel[PATH_MAX], target_full[PATH_MAX];
            if (!tl_tar_sanitize_rel(link_target, target_rel, sizeof(target_rel)) ||
                !target_rel[0] ||
                snprintf(target_full, sizeof(target_full), "%s/%s", base, target_rel) >= (int)sizeof(target_full)) {
                tl_tar_set_err(err, errlen, "unsafe hardlink target: %s", link_target);
                rc = -1; break;
            }
            if (tl_tar_mkdirs_under(base, parent, 0755) != 0) {
                tl_tar_set_err(err, errlen, "mkdir parent %s failed: %s", parent, strerror(errno));
                rc = -1; break;
            }
            if (strcmp(target_full, full) != 0) {
                unlink(full);
                if (link(target_full, full) != 0) {
                    if (tl_tar_copy_fd_fallback(target_full, full, buf, bufsz, err, errlen) != 0) {
                        rc = -1; break;
                    }
                }
            }
            if (tl_tar_skip(fp, fsize + pad, &pos) != 0) {
                tl_tar_set_err(err, errlen, "skip hardlink payload failed");
                rc = -1; break;
            }
            entries++;
        } else if (type == '0' || type == '\0' || type == '7') {
            if (tl_tar_mkdirs_under(base, parent, 0755) != 0) {
                tl_tar_set_err(err, errlen, "mkdir parent %s failed: %s", parent, strerror(errno));
                rc = -1; break;
            }
            unlink(full);
            int fd = open(full, O_WRONLY | O_CREAT | O_EXCL, 0644);
            if (fd < 0) {
                tl_tar_set_err(err, errlen, "create %s failed: %s", rel, strerror(errno));
                rc = -1; break;
            }
            uint64_t rem = fsize;
            while (rem > 0) {
                size_t chunk = rem > (uint64_t)bufsz ? bufsz : (size_t)rem;
                size_t r = fread(buf, 1, chunk, fp);
                if (r == 0) {
                    tl_tar_set_err(err, errlen, "truncated file in tar: %s", rel);
                    rc = -1; break;
                }
                pos += r;
                __atomic_store_n(&g_tl_tar_done, (unsigned long long)pos, __ATOMIC_RELAXED);
                if (tl_tar_write_all(fd, buf, r) != 0) {
                    tl_tar_set_err(err, errlen, "write %s failed: %s", rel, strerror(errno));
                    rc = -1; break;
                }
                rem -= r;
            }
            fchmod(fd, ((mode_t)hdr_mode & 0777) | 0600);
            if (close(fd) != 0 && rc == 0) {
                tl_tar_set_err(err, errlen, "close %s failed: %s", rel, strerror(errno));
                rc = -1;
            }
            if (rc != 0) break;
            if (tl_tar_skip(fp, pad, &pos) != 0) {
                tl_tar_set_err(err, errlen, "skip file padding failed: %s", rel);
                rc = -1; break;
            }
            entries++;
        } else {
            if (tl_tar_skip(fp, fsize + pad, &pos) != 0) {
                tl_tar_set_err(err, errlen, "skip special entry failed");
                rc = -1; break;
            }
        }
    }

    free(pax_path);
    free(pax_link);
    free(gnu_long_name);
    free(gnu_long_link);
    free(buf);
    fclose(fp);
    if (rc == 0) {
        __atomic_store_n(&g_tl_tar_done, (unsigned long long)arch_st.st_size, __ATOMIC_RELAXED);
        return entries > 0 ? entries : 1;
    }
    return -1;
}
