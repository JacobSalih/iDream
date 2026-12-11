#ifndef HENGEVM_VIRTIO_SND_H
#define HENGEVM_VIRTIO_SND_H

#include <pthread.h>
#include <stdatomic.h>

#include "virtio.h"

#define HV_VSND_RING (1u << 18)   /* bytes: over a second of 48 kHz stereo 16-bit */
#define HV_VSND_PENDING 64

/* PCM formats and rates, as the spec numbers them (the ones this device offers). */
#define HV_VSND_FMT_S16 5
#define HV_VSND_FMT_S32 17
#define HV_VSND_FMT_FLOAT 19
#define HV_VSND_RATE_44100 6
#define HV_VSND_RATE_48000 7

typedef struct HvVirtioSndBackend {
    int (*start)(void *opaque, unsigned channels, unsigned format, unsigned rate_hz);
    void (*stop)(void *opaque);
    void *opaque;
} HvVirtioSndBackend;

typedef struct HvVirtioSnd {
    HvVirtio vio;
    HvVirtioSndBackend backend;
    HvVirtioSndBackend rx_backend;
    /* stream 0: output (playback) */
    unsigned channels, format, rate, frame_bytes, rate_hz;
    uint32_t buffer_bytes, period_bytes;
    int prepared, running;
    uint8_t *ring;
    _Atomic uint64_t written, consumed;
    uint64_t clock_start_ns, clock_start_consumed;
    HvVirtqElem pending[HV_VSND_PENDING];
    uint64_t pending_end[HV_VSND_PENDING];
    uint32_t phead, pcopy, ptail;
    uint64_t underruns, xfers;

    /* stream 1: input (capture / microphone) */
    unsigned rx_channels, rx_format, rx_rate, rx_frame_bytes, rx_rate_hz;
    uint32_t rx_buffer_bytes, rx_period_bytes;
    int rx_prepared, rx_running;
    uint8_t *rx_ring;
    _Atomic uint64_t rx_written, rx_consumed;
    uint64_t rx_clock_start_ns, rx_clock_start_written;
    HvVirtqElem rx_pending[HV_VSND_PENDING];
    uint32_t rx_phead, rx_ptail;
    uint64_t rx_overruns, rx_xfers;
} HvVirtioSnd;

HvVirtioSnd *hv_virtio_snd_create(HvMachine *m, HvPcie *bus);
void hv_virtio_snd_poll(HvVirtioSnd *d);
void hv_virtio_snd_resume(HvVirtioSnd *d);
uint32_t hv_virtio_snd_pull(HvVirtioSnd *d, void *buf, uint32_t len);
uint32_t hv_virtio_snd_push(HvVirtioSnd *d, const void *buf, uint32_t len);

#endif
