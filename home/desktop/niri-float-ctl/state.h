#ifndef NIRI_FLOAT_CTL_STATE_H
#define NIRI_FLOAT_CTL_STATE_H

#include "ipc.h"

typedef struct {
    uint64_t id;
    uint64_t ws_id;
} parked_entry_t;

typedef struct {
    parked_entry_t *items;
    size_t len;
    size_t cap;
} parked_list_t;

typedef struct {
    id_list_t floated_ids;
    id_list_t hidden_ids;
    parked_list_t parked_floats;
} local_state_t;

typedef enum {
    STATE_LOAD_OK,
    STATE_LOAD_MISSING,
    STATE_LOAD_ERR,
} state_load_status_t;

void parked_list_free(parked_list_t *list);
bool parked_list_set(parked_list_t *list, uint64_t id, uint64_t ws_id);
void parked_list_remove(parked_list_t *list, uint64_t id);

int local_state_lock(const char *path);
void local_state_unlock(int lock_fd);
state_load_status_t local_state_load(const char *path, local_state_t *st);
bool local_state_save(const char *path, const local_state_t *st, const win_list_t *live_wins);
void local_state_free(local_state_t *st);

#endif
