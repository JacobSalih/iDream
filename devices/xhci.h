#ifndef HENGEVM_XHCI_H
#define HENGEVM_XHCI_H

#include <pthread.h>

#include "pcie.h"

/* An xHCI USB host controller (xHCI 1.0, one interrupter, 32-byte contexts,
   INTx) with two USB HID devices: a boot keyboard on port 1 and a Magic
   Trackpad 2 on port 2: what Virtualization.framework gives a macOS guest as
   its "Virtual USB Keyboard", plus Apple's multitouch pad, so the guest's
   own gesture engine sees a real trackpad. Changes come from the host UI on
   any thread (hv_xhci_key, hv_xhci_touch); the CPU thread delivers them
   (hv_xhci_poll). */
#define HV_XHCI_SLOTS 8
#define HV_XHCI_PORTS 5
#define HV_XHCI_DEVICES 5
#define HV_XHCI_INTRS 4
#define HV_XHCI_EPS 32 /* device context index 1..31 */
#define HV_XHCI_REPORTS 256

/* The Magic Trackpad 2's sensor, in its own units (a ~160 x 115 mm pad).
   hv_xhci_touch takes coordinates in these ranges. */
#define HV_TP_SENSOR_X 8134
#define HV_TP_SENSOR_Y 5206
#define HV_TS_FINGERS 5
#define HV_TS_REPORT_LEN 32
#define HV_TS_REPORTS 64
#define HV_TP_FINGERS 10
#define HV_TP_REPORTS 64
#define HV_TP_REPORT_LEN (12 + 9 * HV_TP_FINGERS) /* report ID 2: 12-byte prefix, N x 9-byte fingers */
#define HV_PT_CONTACTS 10
#define HV_PT_UNITS 32767
#define HV_PT_REPORT_LEN (4 + 6 * HV_PT_CONTACTS) /* report ID 0x0d */
enum { HV_XHCI_POINTER_TRACKPAD = 0, HV_XHCI_POINTER_TOUCHSCREEN = 1 };

typedef struct HvXhciRing {
    uint64_t dequeue; /* guest PA of the next TRB */
    int ccs;          /* consumer cycle state */
} HvXhciRing;

typedef struct HvXhci {
    HvPciDev pci;
    HvMachine *m;
    /* operational */
    uint32_t usbcmd, usbsts, dnctrl, config;
    uint64_t dcbaap;
    HvXhciRing cmd;
    int cmd_running;
    uint32_t portsc[HV_XHCI_PORTS];
    /* interrupters and their event rings (macOS's driver wants at least three) */
    struct HvXhciIntr {
        uint32_t iman, imod, erstsz;
        uint64_t erstba, erdp;
        uint64_t seg_base;  /* current event ring segment */
        uint32_t seg_size, seg_index, index;
        int pcs;
    } intr[HV_XHCI_INTRS];
    /* device slots: -1 until the device on the slot's port is addressed */
    int slot_used[HV_XHCI_SLOTS + 1];
    struct HvXhciSlot {
        int dev;         /* 0 keyboard, 1 trackpad, -1 none */
        int configured;
        HvXhciRing ep[HV_XHCI_EPS];
        int ep_running[HV_XHCI_EPS];
    } slots[HV_XHCI_SLOTS + 1];
    /* keyboard reports waiting for an IN transfer (8 bytes each) */
    pthread_mutex_t mu;
    uint8_t reports[HV_XHCI_REPORTS][8];
    uint32_t rhead, rtail;
    uint8_t state[8];      /* modifiers, reserved, six keys: the current report */
    uint64_t delivered;
    uint8_t abs_reports[HV_XHCI_REPORTS][5];
    uint32_t abs_head, abs_tail;
    uint8_t abs_state[5];
    /* Magic Trackpad 2: the fingers on the pad and their reports (Apple
       multitouch format, report ID 2: 12-byte prefix plus 9 bytes a finger). */
    struct HvTpFinger {
        int in;
        int id;        /* the report's 4-bit touch ID, 1..15 */
        int x, y;      /* sensor coordinates, 0..HV_TP_SENSOR_X/Y */
        uint8_t state; /* the report's 3-bit state: 0 none, 3 near, 4 contact, 7 stop */
    } tp_fingers[HV_TP_FINGERS];
    int tp_button;     /* the pad's full press (report byte 1, bit 0) */
    uint32_t tp_ts;    /* the report timestamp, one per report */
    uint8_t tp_reports[HV_TP_REPORTS][HV_TP_REPORT_LEN];
    uint8_t tp_rlen[HV_TP_REPORTS];
    uint8_t tp_scroll_moves;
    uint32_t tp_rhead, tp_rtail;
    int tp_mt;
    int pointer_mode;
    int native_touch;
    int pt_last_x, pt_last_y;         /* the guest switched us to multitouch mode (feature report 2) */
    uint64_t tp_delivered;
    uint32_t tp_reqs;   /* control requests logged, capped */
    uint32_t tp_db;     /* doorbells logged, capped */
    uint32_t tp_multi_logs; /* multi-finger deliveries logged, capped */
    uint8_t tp_f1[8];   /* feature report 1: the header for the selected sensor register */
    int tp_f1_len;
    int ts_enabled;
    int ts_connected, ts_wanted, ts_connection_pending;
    int ts_mapped, ts_unmanaged;
    uint32_t ts_ep0_waiting;
    uint64_t ts_deadline_ns;
    uint64_t ts_release_at_ns, ts_release_limit_ns;
    int ts_release_phase;
    uint8_t ts_reports[HV_TS_REPORTS][HV_TS_REPORT_LEN];
    uint8_t ts_state[HV_TS_REPORT_LEN];
    uint8_t ts_device_state[HV_TS_REPORT_LEN];
    uint32_t ts_rhead, ts_rtail, ts_reqs;
    uint64_t ts_delivered;
    int8_t pt_wheel;
    /* UVC 1.1 front camera (port 4, bulk IN MJPEG 640x480) */
    uint8_t uvc_probe[34];
    int uvc_streaming;
    uint8_t cam_fid;
    uint8_t *cam_buf;
    uint32_t cam_cap;
    uint32_t cam_len;
    uint32_t cam_off;
    uint32_t cam_pkt_rem;
    uint64_t cam_frames;
} HvXhci;

typedef void (*hv_xhci_cam_cb)(int active);
void hv_xhci_set_cam_callback(hv_xhci_cam_cb cb);
int hv_xhci_camera_push(HvXhci *x, const uint8_t *jpeg, uint32_t len);


HvXhci *hv_xhci_create(HvMachine *m, HvPcie *bus);
void hv_xhci_set_pointer_mode(HvXhci *x, int mode);
int hv_xhci_pointer_mode(HvXhci *x);
void hv_xhci_set_native_touch(HvXhci *x, int native);
/* Validate the saved input payload before publishing it to the live controller. */
int hv_xhci_input_state_valid(const HvXhci *x);
/* Any thread: a key went down or up (HID usage page 7 usage, e.g. 4 = A; 0xe0-0xe7 are modifiers). */
void hv_xhci_key(HvXhci *x, uint8_t usage, int down);
/* The same, by Linux input key code (what the host UI produces). */
void hv_xhci_key_linux(HvXhci *x, uint16_t code, int down);
/* Any thread: a Magic Trackpad 2 touch. phase: 0 down, 1 move, 2 up. id: a
   stable 1..15 for this touch; x, y in sensor units (HV_TP_SENSOR_*). Down and up
   report at once; a move only updates the finger, and hv_xhci_touch_frame commits
   one report for all the fingers that moved together. ts_ms is the touch sample's
   own clock (ms); the guest divides position deltas by timestamp deltas to get
   speed, so it must be the sample time, not the moment we happen to process it. */
void hv_xhci_touch(HvXhci *x, int id, int phase, int px, int py, uint32_t ts_ms);
/* Any thread: send one frame with every finger's current state (ends a move batch),
   stamped with the touch sample's own clock (ms). */
void hv_xhci_touch_frame(HvXhci *x, uint32_t ts_ms);
void hv_xhci_scroll_pair(HvXhci *x, int id, int phase, int left, int right, int y, uint32_t ts_ms);
/* Any thread: the pad's full press (a click), down or up. */
void hv_xhci_touch_button(HvXhci *x, int down);
/* Any thread: absolute USB HID pointer (0..32767 x 0..32767, button bitmask). */
int hv_xhci_absolute(HvXhci *x, int px, int py, unsigned buttons);
void hv_xhci_absolute_cancel(HvXhci *x);
int hv_xhci_touchscreen_report(HvXhci *x, const uint8_t report[HV_TS_REPORT_LEN]);
int hv_xhci_touchscreen_connect(HvXhci *x, int connected);
int hv_xhci_touchscreen_connected(HvXhci *x);
void hv_xhci_touchscreen_keepalive(HvXhci *x);
int hv_xhci_touchscreen_mapped(HvXhci *x);
#define HV_PTR_MAX 32767
void hv_xhci_pointer(HvXhci *x, int px, int py);
int hv_xhci_scroll_step(HvXhci *x, int dx, int dy);
/* CPU thread: hand waiting reports to the guest. */
void hv_xhci_poll(HvXhci *x);

#endif
