#ifndef NIRI_FLOAT_CTL_IPC_H
#define NIRI_FLOAT_CTL_IPC_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct {
    double w;
    double h;
} dims_t;

typedef struct {
    double x;
    double y;
} point_t;

typedef struct {
    uint64_t *items;
    size_t len;
    size_t cap;
} id_list_t;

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
    uint64_t id;
    bool has_ws;
    uint64_t ws_id;
    bool is_floating;
    bool is_pip;
    bool has_pos;
    point_t pos;
} win_info_t;

typedef struct {
    win_info_t *items;
    size_t len;
    size_t cap;
} win_list_t;

typedef struct {
    uint64_t id;
    int64_t idx;
    bool is_focused;
    bool has_output;
    char output[128];
} ws_info_t;

typedef struct {
    ws_info_t *items;
    size_t len;
    size_t cap;
} ws_list_t;

typedef enum {
    FOCUSED_WIN_ERR,
    FOCUSED_WIN_NONE,
    FOCUSED_WIN_INVALID,
    FOCUSED_WIN_OK,
} focused_win_status_t;

typedef struct {
    int fd;
    char *buf;
    size_t len;
    size_t cap;
} niri_conn_t;

void id_list_free(id_list_t *list);
bool id_list_contains(const id_list_t *list, uint64_t id);
bool id_list_push(id_list_t *list, uint64_t id);
void id_list_remove(id_list_t *list, uint64_t id);

void parked_list_free(parked_list_t *list);
bool parked_list_set(parked_list_t *list, uint64_t id, uint64_t ws_id);
void parked_list_remove(parked_list_t *list, uint64_t id);

void win_list_free(win_list_t *list);
const win_info_t *win_list_find(const win_list_t *list, uint64_t id);

void ws_list_free(ws_list_t *list);
bool ws_list_contains(const ws_list_t *list, uint64_t id);

bool niri_connect(const char *sock_path, niri_conn_t *out);
void niri_close(niri_conn_t *c);

focused_win_status_t niri_query_focused_window(niri_conn_t *c, win_info_t *out);
bool niri_query_windows(niri_conn_t *c, win_list_t *out);
bool niri_query_workspaces(niri_conn_t *c, ws_list_t *out);
dims_t niri_query_focused_output_size(niri_conn_t *c);

bool niri_focus_tiling(niri_conn_t *c);
bool niri_move_window_to_floating(niri_conn_t *c, uint64_t win_id);
bool niri_move_window_to_workspace(niri_conn_t *c, uint64_t win_id, uint64_t ws_id, bool focus);
bool niri_adjust_floating_pos(niri_conn_t *c, uint64_t win_id, point_t delta);
void niri_apply_default_float_geometry(niri_conn_t *c, uint64_t win_id);

bool nirius_sync_live_scratchpad(const char *sock_path, const win_list_t *wins, id_list_t *live_sp_out);
bool nirius_toggle_id(const char *sock_path, uint64_t id, bool no_move);
bool nirius_scratchpad_hide_all(const char *sock_path);
bool nirius_scratchpad_show_all(const char *sock_path);
bool nirius_list_parked_floats(const char *sock_path, parked_list_t *out);
bool nirius_float_park(const char *sock_path, uint64_t home_ws_id, const id_list_t *ids);
bool nirius_float_restore(const char *sock_path, uint64_t ws_id);

#endif
