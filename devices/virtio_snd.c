#include "virtio_snd.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#define CTLQ 0
#define EVENTQ 1
#define TXQ 2
#define RXQ 3

/* request codes */
#define R_JACK_INFO 1
#define R_JACK_REMAP 2
#define R_PCM_INFO 0x0100
#define R_PCM_SET_PARAMS 0x0101
#define R_PCM_PREPARE 0x0102
#define R_PCM_RELEASE 0x0103
#define R_PCM_START 0x0104
#define R_PCM_STOP 0x0105
#define R_CHMAP_INFO 0x0200
/* status codes */
#define S_OK 0x8000
#define S_BAD_MSG 0x8001
#define S_NOT_SUPP 0x8002

#define CHMAP_FL 3
#define CHMAP_FR 4

static int logging(void) {
    static int on = -1;
    if (on < 0) on = getenv("HV_SND_LOG") != NULL;
    return on;
}

static uint64_t now_ns(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000000000ull + (uint64_t)ts.tv_nsec;
}

static unsigned format_bytes(unsigned f) {
    return f == HV_VSND_FMT_S16 ? 2 : 4;
}

static uint32_t readable(const HvVirtqElem *e) {
    uint32_t n = 0;
    for (int i = 0; i < e->nseg; i++)
        if (!e->seg[i].write) n += e->seg[i].len;
    return n;
}

static void put32(uint8_t *p, uint32_t v) {
    memcpy(p, &v, 4);
}

/* ---- control queue ---- */

static uint32_t control(HvVirtioSnd *d, const HvVirtqElem *e) {
    HvVirtio *v = &d->vio;
    uint8_t req[32] = {0}, resp[4 + 64];
    uint32_t got = hv_virtq_read(v, e, 0, req, sizeof req);
    uint32_t code, status = S_OK, rlen = 4;
    memcpy(&code, req, 4);
    memset(resp, 0, sizeof resp);
    uint32_t start, count, size, stream;
    memcpy(&start, req + 4, 4);
    memcpy(&count, req + 8, 4);
    memcpy(&size, req + 12, 4);
    stream = start;
    if (got < 4) code = 0;
    switch (code) {
    case R_PCM_INFO:
    case R_CHMAP_INFO:
        if (start + count > 2 || count == 0 || size == 0 || size > 32) {
            status = S_BAD_MSG;
            break;
        }
        for (uint32_t idx = 0; idx < count; idx++) {
            uint32_t sid = start + idx;
            uint8_t *item = resp + 4 + idx * size;
            if (code == R_PCM_INFO) {
                uint64_t formats = 1ull << HV_VSND_FMT_S16 | 1ull << HV_VSND_FMT_S32 | 1ull << HV_VSND_FMT_FLOAT;
                uint64_t rates = 1ull << HV_VSND_RATE_44100 | 1ull << HV_VSND_RATE_48000;
                memcpy(item + 8, &formats, 8);
                memcpy(item + 16, &rates, 8);
                item[24] = (uint8_t)sid; /* 0 = output, 1 = input */
                item[25] = 1;            /* channels min */
                item[26] = 2;            /* channels max */
            } else {
                item[4] = (uint8_t)sid;  /* 0 = output, 1 = input */
                item[5] = 2;
                item[6] = CHMAP_FL;
                item[7] = CHMAP_FR;
            }
        }
        rlen = 4 + count * size;
        break;
    case R_JACK_INFO:
        if (start + count > 2 || count == 0 || size == 0 || size > 32) {
            status = S_BAD_MSG;
            break;
        }
        for (uint32_t idx = 0; idx < count; idx++) {
            uint32_t jid = start + idx;
            uint8_t *item = resp + 4 + idx * size;
            if (jid == 0) {
                put32(item + 8, 0x01014010); /* line out */
                put32(item + 12, 0x10);
            } else {
                put32(item + 8, 0x01a19020); /* built-in mic in */
                put32(item + 12, 0x20);
            }
            item[16] = 1; /* connected */
        }
        rlen = 4 + count * size;
        break;
    case R_JACK_REMAP:
        break;
    case R_PCM_SET_PARAMS: {
        uint32_t buffer_bytes, period_bytes;
        memcpy(&buffer_bytes, req + 8, 4);
        memcpy(&period_bytes, req + 12, 4);
        unsigned ch = req[20], fmt = req[21], rate = req[22];
        if (stream > 1 || ch < 1 || ch > 2 ||
            (fmt != HV_VSND_FMT_S16 && fmt != HV_VSND_FMT_S32 && fmt != HV_VSND_FMT_FLOAT) ||
            (rate != HV_VSND_RATE_44100 && rate != HV_VSND_RATE_48000)) {
            status = S_NOT_SUPP;
            break;
        }
        if (stream == 0) {
            if (d->running) { status = S_NOT_SUPP; break; }
            d->channels = ch;
            d->format = fmt;
            d->rate = rate;
            d->rate_hz = rate == HV_VSND_RATE_44100 ? 44100 : 48000;
            d->frame_bytes = ch * format_bytes(fmt);
            d->buffer_bytes = buffer_bytes;
            d->period_bytes = period_bytes;
        } else {
            if (d->rx_running) { status = S_NOT_SUPP; break; }
            d->rx_channels = ch;
            d->rx_format = fmt;
            d->rx_rate = rate;
            d->rx_rate_hz = rate == HV_VSND_RATE_44100 ? 44100 : 48000;
            d->rx_frame_bytes = ch * format_bytes(fmt);
            d->rx_buffer_bytes = buffer_bytes;
            d->rx_period_bytes = period_bytes;
        }
        break;
    }
    case R_PCM_PREPARE:
        if (stream == 0) {
            if (!d->frame_bytes) status = S_BAD_MSG;
            else d->prepared = 1;
        } else if (stream == 1) {
            if (!d->rx_frame_bytes) status = S_BAD_MSG;
            else d->rx_prepared = 1;
        } else {
            status = S_BAD_MSG;
        }
        break;
    case R_PCM_START:
        if (stream == 0) {
            if (!d->prepared) { status = S_BAD_MSG; break; }
            if (!d->running) {
                d->running = 1;
                d->clock_start_ns = now_ns();
                d->clock_start_consumed = atomic_load(&d->consumed);
                if (d->backend.start && d->backend.start(d->backend.opaque, d->channels, d->format, d->rate_hz) != 0)
                    d->backend.start = NULL;
            }
        } else if (stream == 1) {
            if (!d->rx_prepared) { status = S_BAD_MSG; break; }
            if (!d->rx_running) {
                atomic_store(&d->rx_consumed, atomic_load(&d->rx_written));
                d->rx_running = 1;
                d->rx_clock_start_ns = now_ns();
                d->rx_clock_start_written = atomic_load(&d->rx_written);
                if (d->rx_backend.start)
                    d->rx_backend.start(d->rx_backend.opaque, d->rx_channels, d->rx_format, d->rx_rate_hz);
            }
        } else {
            status = S_BAD_MSG;
        }
        break;
    case R_PCM_STOP:
        if (stream == 0) {
            if (d->running && d->backend.stop) d->backend.stop(d->backend.opaque);
            d->running = 0;
        } else if (stream == 1) {
            if (d->rx_running && d->rx_backend.stop) d->rx_backend.stop(d->rx_backend.opaque);
            d->rx_running = 0;
        } else {
            status = S_BAD_MSG;
        }
        break;
    case R_PCM_RELEASE:
        if (stream == 0) {
            if (d->running && d->backend.stop) d->backend.stop(d->backend.opaque);
            d->running = 0;
            d->prepared = 0;
            for (; d->pcopy != d->ptail; d->pcopy++) d->pending_end[d->pcopy % HV_VSND_PENDING] = atomic_load(&d->written);
            atomic_store(&d->consumed, atomic_load(&d->written));
        } else if (stream == 1) {
            if (d->rx_running && d->rx_backend.stop) d->rx_backend.stop(d->rx_backend.opaque);
            d->rx_running = 0;
            d->rx_prepared = 0;
            int any_rx = 0;
            while (d->rx_phead != d->rx_ptail) {
                HvVirtqElem *re = &d->rx_pending[d->rx_phead % HV_VSND_PENDING];
                uint8_t st[8] = {0};
                put32(st, S_OK);
                hv_virtq_write(v, re, 0, st, 8);
                hv_virtq_push(v, RXQ, re, 8);
                d->rx_phead++;
                any_rx = 1;
            }
            if (any_rx) hv_virtio_interrupt(v);
        } else {
            status = S_BAD_MSG;
        }
        break;
    default:
        status = S_NOT_SUPP;
        break;
    }
    if (logging())
        fprintf(stderr, "virtio-snd: request %#x [%u %u %u] -> %#x\n", code, start, count, size, status);
    put32(resp, status);
    return hv_virtq_write(v, e, 0, resp, rlen);
}

/* ---- transmit (playback) ---- */

static void fill_ring(HvVirtioSnd *d) {
    HvVirtio *v = &d->vio;
    while (d->pcopy != d->ptail) {
        HvVirtqElem *e = &d->pending[d->pcopy % HV_VSND_PENDING];
        uint32_t len = readable(e);
        len = len > 4 ? len - 4 : 0;
        uint64_t w = atomic_load(&d->written);
        if (len > HV_VSND_RING) len = HV_VSND_RING;
        if (w + len - atomic_load(&d->consumed) > HV_VSND_RING) return;
        uint32_t off = 0;
        while (off < len) {
            uint32_t at = (uint32_t)((w + off) % HV_VSND_RING), n = len - off;
            if (n > HV_VSND_RING - at) n = HV_VSND_RING - at;
            hv_virtq_read(v, e, 4 + off, d->ring + at, n);
            off += n;
        }
        atomic_store_explicit(&d->written, w + len, memory_order_release);
        d->pending_end[d->pcopy % HV_VSND_PENDING] = w + len;
        d->pcopy++;
        d->xfers++;
    }
}

static void take_tx(HvVirtioSnd *d) {
    HvVirtio *v = &d->vio;
    if (!(v->status & 4) || !v->q[TXQ].enabled) return;
    while (d->ptail - d->phead < HV_VSND_PENDING) {
        if (hv_virtq_pop(v, TXQ, &d->pending[d->ptail % HV_VSND_PENDING]) <= 0) break;
        d->ptail++;
    }
    fill_ring(d);
}

/* ---- receive (capture / microphone) ---- */

static void take_rx(HvVirtioSnd *d) {
    HvVirtio *v = &d->vio;
    if (!(v->status & 4) || !v->q[RXQ].enabled) return;
    while (d->rx_ptail - d->rx_phead < HV_VSND_PENDING) {
        HvVirtqElem e;
        if (hv_virtq_pop(v, RXQ, &e) <= 0) break;
        uint32_t wlen = hv_virtq_writable(&e);
        if (wlen <= 8) {
            uint8_t st[8] = {0};
            put32(st, S_BAD_MSG);
            hv_virtq_write(v, &e, 0, st, 8);
            hv_virtq_push(v, RXQ, &e, 8);
            hv_virtio_interrupt(v);
            continue;
        }
        d->rx_pending[d->rx_ptail % HV_VSND_PENDING] = e;
        d->rx_ptail++;
    }
}

uint32_t hv_virtio_snd_push(HvVirtioSnd *d, const void *buf, uint32_t len) {
    if (!d || !d->rx_ring || !buf || len == 0) return 0;
    if (!d->rx_running) return 0;
    if (len > HV_VSND_RING) {
        buf = (const uint8_t *)buf + (len - HV_VSND_RING);
        len = HV_VSND_RING;
    }
    uint64_t w = atomic_load_explicit(&d->rx_written, memory_order_relaxed);
    uint64_t c = atomic_load_explicit(&d->rx_consumed, memory_order_acquire);
    uint64_t used = w - c;
    if (used + len > HV_VSND_RING) {
        uint64_t drop = used + len - HV_VSND_RING;
        atomic_compare_exchange_strong(&d->rx_consumed, &c, c + drop);
        d->rx_overruns++;
    }
    uint32_t off = 0;
    while (off < len) {
        uint32_t at = (uint32_t)((w + off) % HV_VSND_RING);
        uint32_t k = len - off;
        if (k > HV_VSND_RING - at) k = HV_VSND_RING - at;
        memcpy(d->rx_ring + at, (const uint8_t *)buf + off, k);
        off += k;
    }
    atomic_store_explicit(&d->rx_written, w + len, memory_order_release);
    hv_machine_wake(d->vio.m);
    return len;
}

void hv_virtio_snd_poll(HvVirtioSnd *d) {
    if (!d) return;
    HvVirtio *v = &d->vio;
    /* Output pacing fallback when no host playback backend is active */
    if (d->running && !d->backend.start && d->frame_bytes) {
        uint64_t now = now_ns();
        uint64_t target = d->clock_start_consumed +
                          (now - d->clock_start_ns) * d->rate_hz / 1000000000ull * d->frame_bytes;
        uint64_t w = atomic_load(&d->written);
        if (target > w) {
            target = w;
            d->clock_start_ns = now;
            d->clock_start_consumed = w;
        }
        if (target > atomic_load(&d->consumed)) atomic_store(&d->consumed, target);
    }
    take_tx(d);
    uint64_t c = atomic_load_explicit(&d->consumed, memory_order_acquire);
    int any = 0;
    while (d->phead != d->pcopy && d->pending_end[d->phead % HV_VSND_PENDING] <= c) {
        HvVirtqElem *e = &d->pending[d->phead % HV_VSND_PENDING];
        uint8_t st[8] = {0};
        put32(st, S_OK);
        uint64_t queued = atomic_load(&d->written) - c;
        put32(st + 4, (uint32_t)queued);
        hv_virtq_write(v, e, 0, st, 8);
        hv_virtq_push(v, TXQ, e, 8);
        d->phead++;
        any = 1;
    }
    if (any) {
        hv_virtio_interrupt(v);
        take_tx(d);
    }

    /* Input (capture) completion */
    take_rx(d);
    if (d->rx_running && d->rx_phead != d->rx_ptail) {
        int any_rx = 0;
        while (d->rx_phead != d->rx_ptail) {
            HvVirtqElem *re = &d->rx_pending[d->rx_phead % HV_VSND_PENDING];
            uint32_t wlen = hv_virtq_writable(re);
            uint32_t cap = wlen > 8 ? wlen - 8 : 0;
            uint64_t rc = atomic_load_explicit(&d->rx_consumed, memory_order_relaxed);
            uint64_t rw = atomic_load_explicit(&d->rx_written, memory_order_acquire);
            if (rw - rc < cap) break;
            uint32_t off = 0;
            while (off < cap) {
                uint32_t at = (uint32_t)((rc + off) % HV_VSND_RING);
                uint32_t k = cap - off;
                if (k > HV_VSND_RING - at) k = HV_VSND_RING - at;
                hv_virtq_write(v, re, off, d->rx_ring + at, k);
                off += k;
            }
            atomic_store_explicit(&d->rx_consumed, rc + cap, memory_order_release);
            uint8_t st[8] = {0};
            put32(st, S_OK);
            uint64_t rem = rw - (rc + cap);
            put32(st + 4, (uint32_t)rem);
            hv_virtq_write(v, re, cap, st, 8);
            hv_virtq_push(v, RXQ, re, cap + 8);
            d->rx_phead++;
            d->rx_xfers++;
            any_rx = 1;
        }
        if (any_rx) {
            hv_virtio_interrupt(v);
            take_rx(d);
        }
    }
}

uint32_t hv_virtio_snd_pull(HvVirtioSnd *d, void *buf, uint32_t len) {
    uint64_t c = atomic_load_explicit(&d->consumed, memory_order_relaxed);
    uint64_t w = atomic_load_explicit(&d->written, memory_order_acquire);
    uint32_t n = w - c < len ? (uint32_t)(w - c) : len;
    uint32_t off = 0;
    while (off < n) {
        uint32_t at = (uint32_t)((c + off) % HV_VSND_RING), k = n - off;
        if (k > HV_VSND_RING - at) k = HV_VSND_RING - at;
        memcpy((uint8_t *)buf + off, d->ring + at, k);
        off += k;
    }
    if (n < len) {
        memset((uint8_t *)buf + n, 0, len - n);
        if (d->running) d->underruns++;
    }
    atomic_compare_exchange_strong(&d->consumed, &c, c + n);
    if (n) hv_machine_wake(d->vio.m);
    return n;
}

static void notify(HvVirtio *v, int q) {
    HvVirtioSnd *d = v->dev;
    static HvVirtqElem e;
    if (q == CTLQ) {
        int any = 0;
        while (hv_virtq_pop(v, q, &e) > 0) {
            hv_virtq_push(v, q, &e, control(d, &e));
            any = 1;
        }
        if (any) hv_virtio_interrupt(v);
        hv_virtio_snd_poll(d);
    } else if (q == TXQ) {
        take_tx(d);
    } else if (q == RXQ) {
        take_rx(d);
        hv_virtio_snd_poll(d);
    }
}

HvVirtioSnd *hv_virtio_snd_create(HvMachine *m, HvPcie *bus) {
    HvVirtioSnd *d = calloc(1, sizeof *d);
    HvVirtio *v = &d->vio;
    hv_virtio_init(v, m, 25, 0x040100, 4, 0);
    v->dev = d;
    v->notify = notify;
    uint32_t jacks = 2, streams = 2, chmaps = 2;
    memcpy(v->config, &jacks, 4);
    memcpy(v->config + 4, &streams, 4);
    memcpy(v->config + 8, &chmaps, 4);
    v->config_len = 12;
    d->ring = calloc(1, HV_VSND_RING);
    d->rx_ring = calloc(1, HV_VSND_RING);
    hv_pcie_attach(bus, &v->pci);
    return d;
}

void hv_virtio_snd_resume(HvVirtioSnd *d) {
    if (!d) return;
    d->clock_start_ns = now_ns();
    d->clock_start_consumed = atomic_load(&d->consumed);
    if (d->running && d->backend.start && d->backend.start(d->backend.opaque, d->channels, d->format, d->rate_hz) != 0)
        d->backend.start = NULL;
    if (d->rx_running && d->rx_backend.start)
        d->rx_backend.start(d->rx_backend.opaque, d->rx_channels, d->rx_format, d->rx_rate_hz);
}
