#ifndef HENGEVM_AUDIO_MAC_H
#define HENGEVM_AUDIO_MAC_H

#include "virtio_snd.h"

void hv_audio_attach(HvVirtioSnd *d);
void hv_audio_detach(void);

typedef int (*hv_audio_mic_start_cb)(unsigned channels, unsigned format, unsigned rate_hz);
typedef void (*hv_audio_mic_stop_cb)(void);
void hv_audio_set_mic_callbacks(hv_audio_mic_start_cb start_cb, hv_audio_mic_stop_cb stop_cb);
uint32_t hv_audio_push_mic(const void *pcm, uint32_t len);

#endif
