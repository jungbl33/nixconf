#ifndef NIRI_FLOAT_CTL_STATE_H
#define NIRI_FLOAT_CTL_STATE_H

#include "ipc.h"

typedef struct {
    id_list_t floated_ids;
    id_list_t hidden_ids;
    parked_list_t parked_floats;
} local_state_t;

void local_state_load(const char *path, local_state_t *st);
void local_state_save(const char *path, const local_state_t *st, const win_list_t *live_wins);
void local_state_free(local_state_t *st);

#endif
