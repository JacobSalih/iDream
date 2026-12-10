#ifndef HENGEVM_DT_FIXUP_H
#define HENGEVM_DT_FIXUP_H

#include <stdint.h>

int hv_dt_fixup_start(uint8_t *ram, uint64_t ram_size, uint64_t ram_base, const char *product_name,
                      const char *model_id, const char *serial, const char *mlb);
void hv_dt_fixup_run(void);
void hv_dt_fixup_poll(void);
int hv_dt_fixup_tree(uint64_t offset, uint64_t len);
void hv_dt_fixup_stop(void);
int hv_dt_fixup_blob(uint8_t *blob, uint64_t avail);

#endif
