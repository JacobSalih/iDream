#define _GNU_SOURCE
#include "dt_fixup.h"

#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#define STOCK_NAME "Apple Virtual Machine 1"
#define STOCK_MODEL "VirtualMac2,1"
#define SCAN_WINDOW (256ull << 20)
#define SCAN_EVERY 0.001
#define GIVE_UP 120.0

static uint8_t *ram;
static uint64_t ram_size, ram_base;
static char want_name[32], want_model[32], want_serial[32], want_mlb[32];
static _Atomic int active;
static _Atomic int scan_busy;
static int total_changed, diag;
static double started, last_pass;
static uint64_t tracked[8];
static int ntracked;
static uint64_t final_off, final_len;
static int have_final, final_adt;
static uint64_t passes, magic_seen, magic_valid, string_hits;
static int magic_logged, ba_logged;
static uint64_t final_span;
static uint8_t *grow_root;
static uint64_t grow_span, grow_room;
static int patch_real;

static double now(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
}

static uint32_t be32(const uint8_t *p) {
    return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | (uint32_t)p[3];
}

static uint32_t le32(const uint8_t *p) {
    return (uint32_t)p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16 | (uint32_t)p[3] << 24;
}

static int is_dtb(const uint8_t *b, uint64_t avail) {
    if (avail < 40 || be32(b) != 0xd00dfeed) return 0;
    uint32_t total = be32(b + 4), off_struct = be32(b + 8), off_strings = be32(b + 12);
    uint32_t version = be32(b + 20), size_strings = be32(b + 32), size_struct = be32(b + 36);
    if (version < 16 || version > 18 || total < 40 || total > (1u << 20) || total > avail) return 0;
    return off_struct < total && off_strings < total && size_struct <= total - off_struct &&
           size_strings <= total - off_strings;
}

static int replace(uint8_t *data, uint32_t len, const char *stock, const char *want) {
    uint32_t sl = (uint32_t)strlen(stock), n = (uint32_t)strlen(want) + 1;
    if (n > len || len < sl || memcmp(data, stock, sl)) return 0;
    if (len > sl && data[sl] != 0) return 0;
    memcpy(data, want, n);
    memset(data + n, 0, len - n);
    return 1;
}

static int replace_zeroed(uint8_t *data, uint32_t len, const char *want) {
    uint32_t n = (uint32_t)strlen(want) + 1;
    if (n > len || data[0] != 0) return 0;
    for (uint32_t i = 0; i < len; i++) {
        if (data[i] != 0) return 0;
    }
    memcpy(data, want, n);
    memset(data + n, 0, len - n);
    return 1;
}

static int replace_identity(uint8_t *data, uint32_t len, const char *prop, const char *want,
                            uint32_t *grown, int may_truncate) {
    uint32_t wl = (uint32_t)strlen(want) + 1;
    if (len < wl) {
        uint32_t oldpad = (len + 3) & ~3u, newpad = (wl + 3) & ~3u;
        uint64_t delta = (uint64_t)newpad - oldpad;
        uint64_t at = grow_root ? (uint64_t)(data - grow_root) : 0;
        if (!grow_root || at + oldpad > grow_span || grow_span + delta > grow_room || delta > 64) {
            if (may_truncate && len >= 2) {
                uint32_t take = len - 1;
                memcpy(data, want, take);
                data[take] = 0;
                if (!diag) {
                    diag = 1;
                    fprintf(stderr, "hengevm: device tree: %s is %u bytes, too short for \"%s\"; wrote \"%.*s\"\n",
                            prop, len, want, (int)take, want);
                }
                if (grown) *grown = len;
                return 1;
            }
            if (!diag) {
                diag = 1;
                fprintf(stderr, "hengevm: device tree: %s is %u bytes, too short for \"%s\"; leaving it\n",
                        prop, len, want);
            }
            return 0;
        }
        memmove(grow_root + at + newpad, grow_root + at + oldpad, grow_span - (at + oldpad));
        const uint8_t size_le[4] = {(uint8_t)wl, (uint8_t)(wl >> 8), (uint8_t)(wl >> 16), (uint8_t)(wl >> 24)};
        memcpy(data - 4, size_le, 4);
        memcpy(data, want, wl);
        memset(data + wl, 0, newpad - wl);
        grow_span += delta;
        if (!diag) {
            diag = 1;
            fprintf(stderr, "hengevm: device tree: %s is %u bytes, too short for \"%s\"; grew it to %u\n",
                    prop, len, want, wl);
        }
        if (grown) *grown = wl;
        return 1;
    }
    if (memcmp(data, want, wl) == 0) return 0;
    memcpy(data, want, wl);
    memset(data + wl, 0, len - wl);
    return 1;
}

static void mismatch(const char *prop, const uint8_t *data, uint32_t len, const char *stock, const char *want) {
    if (diag) return;
    uint32_t wl = (uint32_t)strlen(want) + 1;
    if (len >= wl && memcmp(data, want, wl) == 0) return;
    diag = 1;
    fprintf(stderr, "hengevm: device tree: %s is %u bytes \"%.*s\" (stock \"%s\", wanted \"%s\"); leaving it\n",
            prop, len, (int)(len < 60 ? len : 60), (const char *)data, stock, want);
}

static uint64_t adt_walk(uint8_t *p, uint64_t avail, int depth, int *changed, int apply) {
    if (depth > 64 || avail < 8) return 0;
    uint32_t nprop = le32(p), nchild = le32(p + 4);
    if (nprop > 4096 || nchild > 4096) return 0;
    uint64_t off = 8;
    for (uint32_t i = 0; i < nprop; i++) {
        if (off + 36 > avail) return 0;
        const char *name = (const char *)(p + off);
        uint32_t size = le32(p + off + 32) & 0x7fffffff;
        off += 36;
        if (size > avail - off) return 0;
        uint32_t taken = size;
        if (apply && memchr(name, 0, 32)) {
            if (want_model[0] && (!strcmp(name, "model") || !strcmp(name, "target-type")))
                *changed += patch_real ? replace_identity(p + off, size, name, want_model, &taken, 0)
                                       : replace(p + off, size, STOCK_MODEL, want_model);
            else if (want_name[0] && !strcmp(name, "product-name"))
                *changed += patch_real ? replace_identity(p + off, size, name, want_name, &taken, 0)
                                       : replace(p + off, size, STOCK_NAME, want_name);
            else if (want_serial[0] && !strcmp(name, "serial-number"))
                *changed += replace_identity(p + off, size, name, want_serial, &taken, 1);
            else if (want_mlb[0] && !strcmp(name, "mlb-serial-number"))
                *changed += replace_identity(p + off, size, name, want_mlb, &taken, 1);
        }
        off += (taken + 3) & ~3u;
    }
    for (uint32_t i = 0; i < nchild; i++) {
        if (off >= avail) return 0;
        uint64_t used = adt_walk(p + off, avail - off, depth + 1, changed, apply);
        if (!used) return 0;
        off += used;
    }
    return off;
}

int hv_dt_fixup_blob(uint8_t *b, uint64_t avail) {
    if (!is_dtb(b, avail)) return 0;
    uint32_t off_struct = be32(b + 8), off_strings = be32(b + 12);
    uint32_t size_strings = be32(b + 32), size_struct = be32(b + 36);
    const uint8_t *strings = b + off_strings, *stop = b + off_struct + size_struct;
    const uint8_t *p = b + off_struct;
    int depth = 0, in_product = 0, changed = 0;
    while (p + 4 <= stop) {
        uint32_t tok = be32(p);
        p += 4;
        if (tok == 9) break;
        if (tok == 4) continue;
        if (tok == 1) {
            const uint8_t *name = p;
            while (p < stop && *p) p++;
            if (p >= stop) break;
            p++;
            p += (4 - ((uintptr_t)p & 3)) & 3;
            if (p > stop) break;
            depth++;
            if (depth == 2) in_product = !strcmp((const char *)name, "product");
            continue;
        }
        if (tok == 2) {
            if (depth == 2) in_product = 0;
            depth--;
            continue;
        }
        if (tok != 3 || p + 8 > stop) break;
        uint32_t len = be32(p), nameoff = be32(p + 4);
        p += 8;
        if (len > (uint64_t)(stop - p) || nameoff >= size_strings ||
            !memchr(strings + nameoff, 0, size_strings - nameoff)) break;
        uint8_t *data = (uint8_t *)p;
        p += (len + 3) & ~3u;
        if (p > stop) break;
        const char *pname = (const char *)(strings + nameoff);
        if (depth == 1 && want_model[0] && !strcmp(pname, "model")) {
            int r = replace(data, len, STOCK_MODEL, want_model);
            if (r) changed += r;
            else mismatch("model", data, len, STOCK_MODEL, want_model);
        } else if (depth == 2 && in_product && want_name[0] && !strcmp(pname, "product-name")) {
            int r = replace(data, len, STOCK_NAME, want_name);
            if (r) changed += r;
            else mismatch("product-name", data, len, STOCK_NAME, want_name);
        } else if (want_serial[0] && !strcmp(pname, "serial-number")) {
            changed += replace_identity(data, len, pname, want_serial, NULL, 0);
        } else if (want_mlb[0] && !strcmp(pname, "mlb-serial-number")) {
            changed += replace_identity(data, len, pname, want_mlb, NULL, 0);
        }
    }
    return changed;
}

static void wait_thread_done(void);

int hv_dt_fixup_start(uint8_t *r, uint64_t size, uint64_t base, const char *product_name, const char *model_id,
                      const char *serial, const char *mlb) {
    wait_thread_done();
    ram = r;
    ram_size = size;
    ram_base = base;
    want_name[0] = want_model[0] = want_serial[0] = want_mlb[0] = 0;
    patch_real = 0;
    active = total_changed = ntracked = have_final = final_adt = diag = 0;
    final_off = final_len = final_span = 0;
    grow_root = NULL;
    passes = magic_seen = magic_valid = string_hits = 0;
    magic_logged = ba_logged = 0;
    started = last_pass = 0;
    if (!r) return 0;
    if (product_name && *product_name) {
        if (strlen(product_name) > strlen(STOCK_NAME))
            fprintf(stderr, "hengevm: device tree: \"%s\" is longer than the name slot; leaving it\n", product_name);
        else snprintf(want_name, sizeof want_name, "%s", product_name);
    }
    if (model_id && *model_id) {
        if (strlen(model_id) > strlen(STOCK_MODEL))
            fprintf(stderr, "hengevm: device tree: \"%s\" is longer than the model slot; leaving it\n", model_id);
        else snprintf(want_model, sizeof want_model, "%s", model_id);
    }
    if (serial && *serial) {
        if (strlen(serial) >= sizeof want_serial)
            fprintf(stderr, "hengevm: device tree: \"%s\" is longer than the serial slot; leaving it\n", serial);
        else snprintf(want_serial, sizeof want_serial, "%s", serial);
    }
    if (mlb && *mlb) {
        if (strlen(mlb) >= sizeof want_mlb)
            fprintf(stderr, "hengevm: device tree: \"%s\" is longer than the MLB slot; leaving it\n", mlb);
        else snprintf(want_mlb, sizeof want_mlb, "%s", mlb);
    }
    active = want_name[0] || want_model[0] || want_serial[0] || want_mlb[0];
    if (active) {
        started = now();
        fprintf(stderr, "hengevm: device tree: watching for the guest's tree (name \"%s\", model \"%s\", mlb \"%s\")\n",
                want_name[0] ? want_name : "-", want_model[0] ? want_model : "-", want_mlb[0] ? want_mlb : "-");
    }
    return active;
}

static int adt_patch(uint8_t *root, uint64_t avail, uint64_t room, uint64_t *span_out) {
    int dummy = 0;
    uint64_t span = adt_walk(root, avail, 0, &dummy, 0);
    if (!span) return -1;
    if (!room) room = span;
    grow_root = root;
    grow_span = span;
    grow_room = room;
    int changed = 0;
    adt_walk(root, avail, 0, &changed, 1);
    if (span_out) *span_out = grow_span;
    grow_root = NULL;
    return changed;
}

static int patch_final(void) {
    patch_real = 1;
    if (final_adt) {
        uint64_t span = final_span;
        int ch = adt_patch(ram + final_off, final_len, final_len, &span);
        if (ch < 0) return 0;
        final_span = span;
        return ch;
    }
    return hv_dt_fixup_blob(ram + final_off, final_len);
}

int hv_dt_fixup_tree(uint64_t offset, uint64_t len) {
    if (!atomic_load(&active) || have_final) return have_final;
    if (offset + 40 > ram_size || len < 40 || len > (1u << 20) || offset + len > ram_size) return 0;
    patch_real = 1;
    uint8_t *b = ram + offset;
    int adt = 0, n = 0;
    if (is_dtb(b, len)) {
        n = hv_dt_fixup_blob(b, len);
    } else {
        uint64_t span = 0;
        int ch = adt_patch(b, len, len, &span);
        if (ch < 0) return 0;
        adt = 1;
        n = ch;
        final_span = span;
    }
    have_final = 1;
    final_off = offset;
    final_len = len;
    final_adt = adt;
    fprintf(stderr, "hengevm: device tree: holding the final tree at RAM +%llx (%llu bytes, %s)\n",
            (unsigned long long)offset, (unsigned long long)len, adt ? "Apple ADT" : "FDT");
    if (n) {
        fprintf(stderr, "hengevm: device tree (final) at RAM +%llx: rewrote %d string%s\n",
                (unsigned long long)offset, n, n == 1 ? "" : "s");
        total_changed += n;
    }
    return 1;
}

static void consider(uint64_t off, uint64_t avail) {
    if (!is_dtb(ram + off, avail)) return;
    patch_real = 0;
    int known = 0;
    for (int i = 0; i < ntracked; i++) known |= tracked[i] == off;
    if (!known && ntracked < 8) tracked[ntracked++] = off;
    int n = hv_dt_fixup_blob(ram + off, avail);
    if (n) {
        fprintf(stderr, "hengevm: device tree at RAM +%llx: rewrote %d identity string%s\n",
                (unsigned long long)off, n, n == 1 ? "" : "s");
        total_changed += n;
    }
}

static uint64_t dt_phys(uint64_t v, uint64_t virt_base, uint64_t phys_base) {
    if (v >> 40 == 0xfffffe && virt_base) return v - virt_base + phys_base;
    return v;
}

static int looks_like_tree(const uint8_t *b, uint64_t avail) {
    if (avail < 40) return 0;
    if (be32(b) == 0xd00dfeed) return 1;
    uint32_t nprop = le32(b), nchild = le32(b + 4);
    return nprop > 0 && nprop <= 4096 && nchild <= 4096;
}

static void find_boot_args_tree(void) {
    if (have_final) return;
    for (uint64_t off = 0; off + 0x1000 <= ram_size; off += 0x4000) {
        const uint64_t *q = (const uint64_t *)(ram + off);
        const uint16_t *h = (const uint16_t *)(ram + off);
        if (h[0] < 2 || h[0] > 3 || h[1] < 1 || h[1] > 3) continue;
        if (q[1] >> 40 != 0xfffffe || q[2] < ram_base || q[2] >= ram_base + ram_size || q[3] == 0 || q[3] > ram_size)
            continue;
        if (ba_logged < 3) {
            ba_logged++;
            uint64_t pa = dt_phys(q[12], q[1], q[2]);
            fprintf(stderr, "hengevm: device tree: boot_args at RAM +%llx: virt_base=%llx phys_base=%llx devtree=%llx -> phys %llx, len %u\n",
                    (unsigned long long)off, (unsigned long long)q[1], (unsigned long long)q[2],
                    (unsigned long long)q[12], (unsigned long long)pa, (uint32_t)q[13]);
            if (pa >= ram_base && pa - ram_base + 16 <= ram_size) {
                const uint8_t *d = ram + (pa - ram_base);
                fprintf(stderr, "hengevm: device tree:   bytes at the tree: %02x %02x %02x %02x %02x %02x %02x %02x\n",
                        d[0], d[1], d[2], d[3], d[4], d[5], d[6], d[7]);
            }
        }
        const uint64_t cand[2] = {q[12], q[11]};
        const uint32_t clen[2] = {(uint32_t)q[13], (uint32_t)q[12]};
        for (int c = 0; c < 2; c++) {
            uint64_t dt_pa = dt_phys(cand[c], q[1], q[2]);
            uint32_t dt_len = clen[c];
            if (dt_pa < ram_base || dt_pa - ram_base + 40 > ram_size || dt_len < 40 || dt_len > (1u << 20) ||
                dt_pa - ram_base + dt_len > ram_size) continue;
            uint64_t dt_off = dt_pa - ram_base;
            if (looks_like_tree(ram + dt_off, dt_len) && hv_dt_fixup_tree(dt_off, dt_len)) return;
        }
    }
}

static const char *adt_node_name(const uint8_t *p, uint64_t avail) {
    if (avail < 8) return NULL;
    uint32_t nprop = le32(p);
    if (nprop > 4096) return NULL;
    uint64_t off = 8;
    for (uint32_t i = 0; i < nprop; i++) {
        if (off + 36 > avail) return NULL;
        const char *name = (const char *)(p + off);
        uint32_t size = le32(p + off + 32) & 0x7fffffff;
        off += 36;
        if (size > avail - off) return NULL;
        if (memchr(name, 0, 32) && !strcmp(name, "name")) return (const char *)(p + off);
        off += (size + 3) & ~3u;
    }
    return NULL;
}

static const uint8_t *adt_prop_value(const uint8_t *p, uint64_t avail, const char *want, uint32_t *out_size) {
    if (avail < 8) return NULL;
    uint32_t nprop = le32(p);
    if (nprop > 4096) return NULL;
    uint64_t off = 8;
    for (uint32_t i = 0; i < nprop; i++) {
        if (off + 36 > avail) return NULL;
        const char *name = (const char *)(p + off);
        uint32_t size = le32(p + off + 32) & 0x7fffffff;
        off += 36;
        if (size > avail - off) return NULL;
        if (memchr(name, 0, 32) && !strcmp(name, want)) {
            if (out_size) *out_size = size;
            return p + off;
        }
        off += (size + 3) & ~3u;
    }
    return NULL;
}

static uint8_t *adt_find_path(uint8_t *root, uint64_t avail, const char *path, uint64_t *out_off) {
    if (!path || path[0] != '/') return NULL;
    uint8_t *cur = root;
    uint64_t cur_off = 0;
    const char *p = path + 1;
    while (*p) {
        const char *slash = strchr(p, '/');
        uint32_t namelen = slash ? (uint32_t)(slash - p) : (uint32_t)strlen(p);
        if (namelen > 31) return NULL;
        char name[32];
        memcpy(name, p, namelen);
        name[namelen] = 0;
        if (cur_off + 8 > avail) return NULL;
        uint32_t nprop = le32(cur), nchild = le32(cur + 4);
        if (nprop > 4096 || nchild > 4096) return NULL;
        uint64_t off = 8;
        for (uint32_t i = 0; i < nprop; i++) {
            if (off + 36 > avail) return NULL;
            uint32_t size = le32(cur + off + 32) & 0x7fffffff;
            off += 36;
            if (size > avail - off) return NULL;
            off += (size + 3) & ~3u;
        }
        int found = 0;
        for (uint32_t i = 0; i < nchild; i++) {
            if (cur_off + off + 8 > avail) return NULL;
            uint8_t *child = cur + off;
            const char *cname = adt_node_name(child, avail - (cur_off + off));
            if (cname && !strcmp(cname, name)) {
                cur = child;
                cur_off += off;
                found = 1;
                break;
            }
            int dummy = 0;
            uint64_t child_size = adt_walk(child, avail - (cur_off + off), 0, &dummy, 0);
            if (!child_size) return NULL;
            off += child_size;
        }
        if (!found) return NULL;
        p = slash ? slash + 1 : p + namelen;
    }
    if (out_off) *out_off = cur_off;
    return cur;
}

static void patch_name_in_place(uint64_t off) {
    uint32_t sl = (uint32_t)strlen(STOCK_NAME) + 1, n = (uint32_t)strlen(want_name) + 1;
    if (!want_name[0] || n > sl || memcmp(ram + off, STOCK_NAME, sl)) return;
    memcpy(ram + off, want_name, n);
    memset(ram + off + n, 0, sl - n);
    total_changed++;
    fprintf(stderr, "hengevm: device tree: patched product-name in place at RAM +%llx\n", (unsigned long long)off);
}

static int patch_adt_containing(uint64_t hoff) {
    uint64_t floor = hoff > (1u << 21) ? hoff - (1u << 21) : 0;
    for (uint64_t r = hoff & ~3ull; r > floor; r -= 4) {
        uint32_t nprop = le32(ram + r), nchild = le32(ram + r + 4);
        if (!nprop || nprop > 256 || !nchild || nchild > 256) continue;
        int dummy = 0;
        uint64_t span = adt_walk(ram + r, ram_size - r, 0, &dummy, 0);
        if (!span || span > ram_size - r || r + span <= hoff) continue;
        uint8_t *product = adt_find_path(ram + r, span, "/product", NULL);
        uint32_t psz = 0;
        if (!product) continue;
        const uint8_t *name = adt_prop_value(product, span - (uint64_t)(product - (ram + r)),
                                             "product-name", &psz);
        if (name != ram + hoff) continue;
        if (!adt_find_path(ram + r, span, "/arm-io", NULL)) continue;
        uint64_t room = r + span + 64 <= ram_size ? span + 64 : span;
        uint64_t after = span;
        patch_real = 1;
        int changed = adt_patch(ram + r, room, room, &after);
        if (changed < 0) changed = 0;
        fprintf(stderr, "hengevm: device tree: the name sits in an ADT at RAM +%llx (%llu bytes, no boot_args "
                "naming it): rewrote %d identity string%s in place\n", (unsigned long long)r,
                (unsigned long long)span, changed, changed == 1 ? "" : "s");
        total_changed += changed;
        return 1;
    }
    return 0;
}

static int patch_adt_containing_prop(uint64_t hoff) {
    uint64_t floor = hoff > (1u << 21) ? hoff - (1u << 21) : 0;
    for (uint64_t r = hoff & ~3ull; r > floor; r -= 4) {
        uint32_t nprop = le32(ram + r), nchild = le32(ram + r + 4);
        if (!nprop || nprop > 256 || !nchild || nchild > 256) continue;
        int dummy = 0;
        uint64_t span = adt_walk(ram + r, ram_size - r, 0, &dummy, 0);
        if (!span || hoff < r || hoff >= r + span) continue;
        if (!adt_find_path(ram + r, span, "/product", NULL) ||
            !adt_find_path(ram + r, span, "/arm-io", NULL)) continue;
        uint64_t room = r + span + 64 <= ram_size ? span + 64 : span;
        uint64_t after = span;
        patch_real = 1;
        int changed = adt_patch(ram + r, room, room, &after);
        if (changed < 0) changed = 0;
        fprintf(stderr, "hengevm: device tree: an ADT at RAM +%llx (%llu bytes) carries serial-number; "
                "rewrote %d identity string%s in place\n", (unsigned long long)r,
                (unsigned long long)span, changed, changed == 1 ? "" : "s");
        total_changed += changed;
        return 1;
    }
    return 0;
}

static int patch_fdt_containing(uint64_t hoff) {
    uint64_t floor = hoff > (1u << 20) ? hoff - (1u << 20) : 0;
    for (uint64_t b = hoff & ~3ull; b > floor; b -= 4) {
        const uint8_t *c = ram + b;
        if (c[0] != 0xd0 || c[1] != 0x0d || c[2] != 0xfe || c[3] != 0xed) continue;
        if (!is_dtb(c, ram_size - b) || b + be32(c + 4) <= hoff) continue;
        patch_real = 1;
        hv_dt_fixup_tree(b, be32(c + 4));
        return 1;
    }
    return 0;
}

static void find_by_property(void) {
    static const char marker[] = "serial-number";
    uint64_t pos = 0;
    int hits = 0;
    while (pos + sizeof marker <= ram_size && hits < 8) {
        const uint8_t *hit = memmem(ram + pos, ram_size - pos, marker, sizeof marker);
        if (!hit) break;
        uint64_t hoff = (uint64_t)(hit - ram);
        hits++;
        if (patch_fdt_containing(hoff) || patch_adt_containing_prop(hoff)) return;
        pos = hoff + sizeof marker;
    }
}

static void patch_model_in_place(void) {
    static int model_patched = 0;
    if (model_patched || !want_model[0]) return;
    size_t mlen = strlen(STOCK_MODEL) + 1;
    uint32_t need = (uint32_t)strlen(want_model) + 1;
    if (need > mlen) return;
    uint64_t pos = 0;
    int patched = 0;
    while (pos + mlen <= ram_size) {
        const uint8_t *hit = memmem(ram + pos, ram_size - pos, STOCK_MODEL, mlen);
        if (!hit) break;
        uint64_t off = (uint64_t)(hit - ram);
        memcpy(ram + off, want_model, need);
        memset(ram + off + need, 0, mlen - need);
        total_changed++;
        patched++;
        fprintf(stderr, "hengevm: device tree: patched model in place at RAM +%llx\n", (unsigned long long)off);
        pos = off + mlen;
    }
    if (patched) model_patched = 1;
}

static void patch_mlb_near(uint64_t off) {
    if (!want_mlb[0]) return;
    static const char mlb_key[32] = "mlb-serial-number";
    uint64_t start = off > (2ull << 20) ? (off - (2ull << 20)) : 0;
    uint64_t end = off + (2ull << 20) <= ram_size ? off + (2ull << 20) : ram_size;
    uint32_t need = (uint32_t)strlen(want_mlb) + 1;
    uint64_t cur = start;
    while (cur + 36 <= end) {
        const uint8_t *hit = memmem(ram + cur, (size_t)(end - cur), mlb_key, 32);
        if (!hit) break;
        uint64_t pos = (uint64_t)(hit - ram);
        if (pos + 36 > ram_size) break;
        uint32_t sz = le32(ram + pos + 32) & 0x7fffffff;
        if (sz >= need && sz <= 64 && pos + 36 + sz <= ram_size &&
            replace_zeroed(ram + pos + 36, sz, want_mlb)) {
            total_changed++;
            fprintf(stderr, "hengevm: device tree: patched mlb-serial-number in place at RAM +%llx\n",
                    (unsigned long long)(pos + 36));
            return;
        }
        cur = pos + 4;
    }
}

static void find_by_string(void) {
    if (have_final) return;
    size_t nlen = strlen(STOCK_NAME) + 1;
    uint64_t pos = 0;
    int hits = 0;
    while (pos + nlen <= ram_size) {
        const uint8_t *hit = memmem(ram + pos, ram_size - pos, STOCK_NAME, nlen);
        if (!hit) break;
        uint64_t hoff = (uint64_t)(hit - ram);
        string_hits++;
        if (hits < 3)
            fprintf(stderr, "hengevm: device tree: product-name string at RAM +%llx\n", (unsigned long long)hoff);
        hits++;
        uint64_t floor = hoff > (1u << 20) ? hoff - (1u << 20) : 0;
        int found = 0;
        for (uint64_t b = hoff & ~3ull; b > floor; b -= 4) {
            const uint8_t *c = ram + b;
            if (c[0] != 0xd0 || c[1] != 0x0d || c[2] != 0xfe || c[3] != 0xed) continue;
            if (!is_dtb(c, ram_size - b) || b + be32(c + 4) <= hoff) continue;
            fprintf(stderr, "hengevm: device tree: the string sits in a tree at RAM +%llx (%u bytes)\n",
                    (unsigned long long)b, be32(c + 4));
            hv_dt_fixup_tree(b, be32(c + 4));
            found = 1;
            break;
        }
        if (found) return;
        if (patch_adt_containing(hoff)) return;
        if (hits <= 3)
            fprintf(stderr, "hengevm: device tree: no tree magic before the string at +%llx; patching the string\n",
                    (unsigned long long)hoff);
        patch_name_in_place(hoff);
        patch_mlb_near(hoff);
        patch_model_in_place();
        pos = hoff + nlen;
    }
    find_by_property();
}

static void scan_pass(void) {
    passes++;
    find_boot_args_tree();
    if (have_final) return;

    for (int i = 0; i < ntracked; i++) {
        if (tracked[i] + 40 > ram_size || !is_dtb(ram + tracked[i], ram_size - tracked[i])) continue;
        int n = hv_dt_fixup_blob(ram + tracked[i], ram_size - tracked[i]);
        if (n) {
            fprintf(stderr, "hengevm: device tree at RAM +%llx: rewrote %d string%s again\n",
                    (unsigned long long)tracked[i], n, n == 1 ? "" : "s");
            total_changed += n;
        }
    }
    for (uint64_t off = 0; off + 40 <= ram_size; off += 0x1000) {
        const uint8_t *b = ram + off;
        if (b[0] != 0xd0 || b[1] != 0x0d || b[2] != 0xfe || b[3] != 0xed) continue;
        magic_seen++;
        if (!is_dtb(b, ram_size - off)) {
            if (magic_logged < 5) {
                magic_logged++;
                fprintf(stderr, "hengevm: device tree: magic at RAM +%llx, header rejected (ver %u, total %u, struct@%u, strings@%u)\n",
                        (unsigned long long)off, be32(b + 20), be32(b + 4), be32(b + 8), be32(b + 12));
            }
            continue;
        }
        magic_valid++;
        consider(off, ram_size - off);
    }
    find_by_string();
}

void hv_dt_fixup_poll(void) {
    if (!atomic_load(&active)) return;
    double t = now();
    if (t - started > GIVE_UP) {
        fprintf(stderr, "hengevm: device tree: giving up after %.0f s (%d rewritten)\n", GIVE_UP, total_changed);
        atomic_store(&active, 0);
        return;
    }
    if (have_final) {
        int n = patch_final();
        if (n) {
            fprintf(stderr, "hengevm: device tree (final) at RAM +%llx: rewrote %d string%s\n",
                    (unsigned long long)final_off, n, n == 1 ? "" : "s");
            total_changed += n;
        }
        return;
    }
    if (t - last_pass < SCAN_EVERY) return;
    last_pass = t;
    scan_pass();
}

static void *scan_thread(void *arg) {
    (void)arg;
    while (atomic_load(&active)) {
        hv_dt_fixup_poll();
        usleep(500);
    }
    atomic_store(&scan_busy, 0);
    return NULL;
}

static void wait_thread_done(void) {
    while (atomic_load(&scan_busy)) usleep(1000);
}

void hv_dt_fixup_run(void) {
    wait_thread_done();
    pthread_t t;
    atomic_store(&scan_busy, 1);
    if (pthread_create(&t, NULL, scan_thread, NULL) != 0) atomic_store(&scan_busy, 0);
    else pthread_detach(t);
}

void hv_dt_fixup_stop(void) {
    int was_active = atomic_exchange(&active, 0);
    wait_thread_done();
    if (!was_active) return;
    fprintf(stderr, "hengevm: device tree: the GPU drew after %llu passes (%llu tree magic seen, %llu valid, %llu name strings); %d string%s rewritten%s\n",
            (unsigned long long)passes, (unsigned long long)magic_seen, (unsigned long long)magic_valid,
            (unsigned long long)string_hits, total_changed, total_changed == 1 ? "" : "s",
            total_changed ? "" : ", the guest keeps its own name");
    active = 0;
}
