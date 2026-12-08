#ifndef HENGEVM_VM_H
#define HENGEVM_VM_H

#include <stddef.h>
#include <stdint.h>

#include "disk.h"
#include "vmapple.h"

/* The virtual Mac as a host app drives it: build it from files, run it, feed
   it input, stop it. The macOS command-line tool and the iOS app both use this;
   graphics are the host's own business (Mac: hv_pvg_attach before starting). */
typedef struct HvVmConfig {
    const char *rom;          /* AVPBooter.vmapple2.bin */
    const char *disk, *aux;   /* the root disk image and the auxiliary storage */
    uint64_t aux_offset;      /* where the aux image's data starts (16 KB) */
    uint64_t ecid, seed;      /* the machine identity the disk was installed with */
    uint64_t ram_mb;
    int ncpus;
    int log;                  /* m->log */
    int no_net, no_sound;
    int installer;            /* boot the ROM in DFU mode with the USB device port (installing macOS) */
    /* What the guest says it is (NULL: the vmapple defaults). serial, model and
       soc_name go through the config region; product_name and model_id are fixed
       up in the device tree while iBoot runs, which hardcodes them (dt_fixup.c).
       model_id changes hw.model: experimental. Not applied to installer boots. */
    const char *serial, *model, *soc_name;
    const char *product_name, *model_id;
    uint8_t mac_en0[6];
    int has_mac_en0;
    /* JIT memory the host already has (iOS: granted by a debugger), or NULL to map it here. */
    void *jit_rx, *jit_rw;
    size_t jit_bytes;         /* 0: 768 MB */
} HvVmConfig;

/* Returns 0, or -1 with a reason in err. */
int hv_vm_create(const HvVmConfig *cfg, char *err, size_t errlen);
/* After CPUs stop, detach backends and release the old machine. Borrowed iOS
   JIT memory stays owned by the app and can be attached to the next machine. */
void hv_vm_destroy(void);
HvMachine *hv_vm_machine(void);
HvVmapple *hv_vm_board(void);
HvCpu *hv_vm_cpu(int index);
extern void (*hv_prof_register)(void); /* debugging: each thread that will run guest code calls this */
/* Frames go to this CAMetalLayer, drawn by the GPU, instead of hv_vm_boot_display. */
void hv_vm_set_display_layer(void *layer);
uint64_t hv_vm_gpu_frames(void);
int hv_vm_ncpus(void);

typedef struct HvBootDisplay {
    const uint8_t *pixels;
    uint32_t width, height, stride;
} HvBootDisplay;
int hv_vm_boot_display(HvBootDisplay *d);

void hv_vm_set_poll(void (*poll)(void));

int hv_vm_start(int cpu0, void (*on_exit)(int reason, int sync_failed));
void hv_vm_prepare_cpu_thread(void);
void hv_vm_cpu_qos(void);
int hv_vm_run_cpu0(void);
void hv_vm_stop(void);
int hv_vm_pause(void);
int hv_vm_finish_pause(void);
int hv_vm_paused(void);
int hv_vm_continue(void);
int hv_vm_pause_clean(void);
uint64_t hv_vm_paused_counter(void);
uint64_t hv_vm_resume_counter(uint64_t counter, int64_t wall_ns);
int64_t hv_vm_paused_wall_ns(void);
void hv_vm_link_flap(void);
int hv_vm_flush_disks(void);
int hv_vm_disk_identity(char *out, size_t n);
const char *hv_vm_reason_name(int reason);

void hv_vm_key(uint16_t code, int down);
void hv_vm_key_hid(uint8_t usage, int down);
void hv_vm_mouse_move(int dx, int dy);
void hv_vm_mouse_button(int button, int down);
void hv_vm_mouse_wheel(int dy);
void hv_vm_mouse_hwheel(int dx);
void hv_vm_mouse_scroll(int dx, int dy);
void hv_vm_set_cursor_style(int scale, int sharp);
void hv_vm_touch(int id, int phase, int x, int y, uint32_t ts_ms);
void hv_vm_touch_frame(uint32_t ts_ms);
void hv_vm_touch_button(int down);
void hv_vm_absolute_pointer(int px, int py, int buttons);
void hv_vm_absolute_cancel(void);
int hv_vm_pointer(int *x, int *y);
int hv_vm_snapshot(uint8_t *bgra, int width, int height);

#endif
