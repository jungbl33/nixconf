#define _POSIX_C_SOURCE 200809L

#include <errno.h>
#include <jansson.h>
#include <limits.h>
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <sys/un.h>
#include <unistd.h>

typedef enum {
    CMD_FLOAT,
    CMD_FLOAT_HIDE,
    CMD_SCRATCHPAD_TOGGLE,
    CMD_SCRATCHPAD_HIDE,
} ctl_command_t;

typedef struct {
    const char *niri_sock;
    char nirius_sock[PATH_MAX];
    bool has_nirius_sock;
    char state_path[PATH_MAX];
    bool has_state_path;
} ctl_config_t;

typedef struct {
    int fd;
    char *buf;
    size_t len;
    size_t cap;
} line_conn_t;

typedef struct {
    uint64_t *items;
    size_t len;
    size_t cap;
} id_list_t;

typedef struct {
    double w;
    double h;
} dims_t;

typedef struct {
    double x;
    double y;
} point_t;

typedef struct {
    point_t *items;
    size_t len;
    size_t cap;
} point_list_t;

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

typedef struct {
    json_t *wins_resp;
    json_t *wss_resp;
    json_t *fw_resp;
    json_t *wins;
    json_t *wss;
    json_t *fw;
    id_list_t live_ids;
    id_list_t live_ws_ids;
    id_list_t floating_non_pip_ids;
    bool has_focused_ws;
    uint64_t focused_ws_id;
    const char *focused_output;
    bool has_focused_win;
    uint64_t focused_win_id;
    bool focused_win_floating;
    bool focused_win_pip;
} desktop_snapshot_t;

typedef enum {
    NIRIUS_HANDLED,
    NIRIUS_FALLBACK,
    NIRIUS_ERROR,
} nirius_outcome_t;

typedef enum {
    FLOAT_INIT_ERROR,
    FLOAT_INIT_REUSED,
    FLOAT_INIT_NEW,
} float_init_t;

static const char *const MATCH_OPTS_JSON =
    "{\"app_id\":null,\"title\":null,\"pid\":null,\"focused_workspace\":false,"
    "\"active_workspace\":false,\"workspace_id\":null,\"workspace_index\":null,"
    "\"workspace_name\":null,\"urgent\":false,\"floating\":false,"
    "\"tiled\":false,\"marked\":null,\"scratchpad\":false}";

static int cmd_float(line_conn_t *c, const ctl_config_t *cfg);
static int cmd_float_hide(line_conn_t *c, const ctl_config_t *cfg);
static int cmd_scratchpad_toggle(line_conn_t *c, const ctl_config_t *cfg);
static int cmd_scratchpad_hide(line_conn_t *c, const ctl_config_t *cfg);

static int connect_unix_socket(const char *path, int timeout_sec);
static void conn_close(line_conn_t *c);
static json_t *niri_request(line_conn_t *c, const char *json_payload);
static bool niri_focus_tiling(line_conn_t *c);
static bool niri_move_window_to_floating(line_conn_t *c, uint64_t win_id);
static bool niri_move_window_to_workspace(
    line_conn_t *c,
    uint64_t win_id,
    uint64_t ws_id,
    bool focus
);
static bool niri_adjust_floating_pos(line_conn_t *c, uint64_t win_id, point_t delta);
static void niri_apply_default_float_geometry(line_conn_t *c, uint64_t win_id);

static bool nirius_request(const char *sock_path, const char *json_payload, char **ok_text_out);
static bool nirius_sync_live_scratchpad(
    const char *sock_path,
    const id_list_t *floating_non_pip_ids,
    id_list_t *live_sp_out
);
static bool nirius_toggle_id(const char *sock_path, uint64_t id, bool no_move);
static bool nirius_list_parked_floats(const char *sock_path, parked_list_t *out);
static bool nirius_float_park(const char *sock_path, uint64_t home_ws_id, const id_list_t *ids);
static bool nirius_float_restore(const char *sock_path, uint64_t ws_id);

static bool desktop_snapshot_load(line_conn_t *c, desktop_snapshot_t *snap);
static void desktop_snapshot_free(desktop_snapshot_t *snap);
static void local_state_load(const char *path, local_state_t *st);
static void local_state_save(const char *path, const local_state_t *st, const id_list_t *live_ids);
static void local_state_free(local_state_t *st);

static dims_t query_focused_output_size(line_conn_t *c);
static bool query_focused_window_pos(line_conn_t *c, point_t *out);
static bool window_read_pos(json_t *win, point_t *out);
static bool window_is_pip(json_t *win);
static bool window_on_workspace(json_t *wins, uint64_t win_id, uint64_t ws_id);
static void collect_live_ids(json_t *items, id_list_t *out);
static bool find_bottom_workspace(
    json_t *wss,
    uint64_t focused_ws_id,
    const char *focused_output,
    uint64_t *bottom_ws_out
);
static bool has_peer_collision(point_t pos, const point_list_t *peers);
static point_t nudge_window_away_from_peers(
    line_conn_t *c,
    uint64_t win_id,
    point_t pos,
    dims_t out,
    const point_list_t *peers
);
static void deoverlap_floating_windows(
    line_conn_t *c,
    uint64_t focused_ws_id,
    const id_list_t *target_ids
);

static void id_list_free(id_list_t *list);
static bool id_list_contains(const id_list_t *list, uint64_t id);
static bool id_list_push(id_list_t *list, uint64_t id);
static void id_list_remove(id_list_t *list, uint64_t id);
static void point_list_free(point_list_t *list);
static bool point_list_push(point_list_t *list, point_t pt);
static void parked_list_free(parked_list_t *list);
static bool parked_list_set(parked_list_t *list, uint64_t id, uint64_t ws_id);
static void parked_list_remove(parked_list_t *list, uint64_t id);

/* --- Startup configuration & dispatch --- */

static void print_usage(FILE *stream) {
    fprintf(stream, "Usage: niri-float-ctl <float | float-hide | scratchpad-toggle | scratchpad-hide>\n");
}

static bool parse_command(const char *arg, ctl_command_t *out) {
    static const struct {
        const char *name;
        ctl_command_t cmd;
    } commands[] = {
        {"float", CMD_FLOAT},
        {"float-hide", CMD_FLOAT_HIDE},
        {"scratchpad-toggle", CMD_SCRATCHPAD_TOGGLE},
        {"scratchpad-hide", CMD_SCRATCHPAD_HIDE},
    };
    for (size_t i = 0; i < sizeof(commands) / sizeof(commands[0]); i++) {
        if (strcmp(arg, commands[i].name) == 0) {
            *out = commands[i].cmd;
            return true;
        }
    }
    return false;
}

static bool load_config(ctl_config_t *cfg) {
    memset(cfg, 0, sizeof(*cfg));

    const char *niri_sock = getenv("NIRI_SOCKET");
    if (!niri_sock || niri_sock[0] == '\0') {
        fprintf(stderr, "niri-float-ctl: NIRI_SOCKET is not set\n");
        return false;
    }
    cfg->niri_sock = niri_sock;

    const char *runtime_dir = getenv("XDG_RUNTIME_DIR");
    if (!runtime_dir || runtime_dir[0] == '\0') {
        runtime_dir = "/tmp";
    }
    const char *wayland_display = getenv("WAYLAND_DISPLAY");
    if (!wayland_display || wayland_display[0] == '\0') {
        wayland_display = "unknown";
    }

    const char *nirius_override = getenv("NIRI_FLOAT_CTL_NIRIUS_SOCK");
    int n_nirius = (nirius_override && nirius_override[0] != '\0')
                       ? snprintf(cfg->nirius_sock, sizeof(cfg->nirius_sock), "%s", nirius_override)
                       : snprintf(
                             cfg->nirius_sock,
                             sizeof(cfg->nirius_sock),
                             "%s/nirius-%s.sock",
                             runtime_dir,
                             wayland_display
                         );
    cfg->has_nirius_sock = n_nirius > 0 && (size_t)n_nirius < sizeof(cfg->nirius_sock);

    const char *state_override = getenv("NIRI_FLOAT_CTL_STATE");
    int n_state = (state_override && state_override[0] != '\0')
                      ? snprintf(cfg->state_path, sizeof(cfg->state_path), "%s", state_override)
                      : snprintf(
                            cfg->state_path,
                            sizeof(cfg->state_path),
                            "%s/niri-float-ctl-state.json",
                            runtime_dir
                        );
    cfg->has_state_path = n_state > 0 && (size_t)n_state < sizeof(cfg->state_path);
    return true;
}

int main(int argc, char **argv) {
    if (argc != 2) {
        print_usage(stderr);
        return 2;
    }
    if (strcmp(argv[1], "--help") == 0 || strcmp(argv[1], "-h") == 0) {
        print_usage(stdout);
        return 0;
    }

    ctl_command_t cmd;
    if (!parse_command(argv[1], &cmd)) {
        fprintf(stderr, "niri-float-ctl: unknown command: %s\n", argv[1]);
        print_usage(stderr);
        return 2;
    }

    ctl_config_t cfg;
    if (!load_config(&cfg)) {
        return 1;
    }

    line_conn_t conn = {.fd = connect_unix_socket(cfg.niri_sock, 2), .buf = NULL, .len = 0, .cap = 0};
    if (conn.fd < 0) {
        fprintf(stderr, "niri-float-ctl: failed to connect to NIRI_SOCKET (%s)\n", cfg.niri_sock);
        return 1;
    }

    int rc = 1;
    switch (cmd) {
        case CMD_FLOAT:
            rc = cmd_float(&conn, &cfg);
            break;
        case CMD_FLOAT_HIDE:
            rc = cmd_float_hide(&conn, &cfg);
            break;
        case CMD_SCRATCHPAD_TOGGLE:
            rc = cmd_scratchpad_toggle(&conn, &cfg);
            break;
        case CMD_SCRATCHPAD_HIDE:
            rc = cmd_scratchpad_hide(&conn, &cfg);
            break;
    }
    conn_close(&conn);
    return rc;
}

/* --- Shared floating/parked rules & command workflows --- */

static void collect_visible_ordinary_floats(
    json_t *wins,
    const id_list_t *floating_non_pip_ids,
    const id_list_t *excluded_ids,
    uint64_t focused_ws_id,
    id_list_t *out
) {
    for (size_t i = 0; i < floating_non_pip_ids->len; i++) {
        uint64_t wid = floating_non_pip_ids->items[i];
        if (excluded_ids && id_list_contains(excluded_ids, wid)) {
            continue;
        }
        if (window_on_workspace(wins, wid, focused_ws_id)) {
            (void)id_list_push(out, wid);
        }
    }
}

static void select_parked_floats_to_restore(
    const parked_list_t *parked,
    const id_list_t *floating_non_pip_ids,
    const id_list_t *excluded_ids,
    const id_list_t *live_ws_ids,
    uint64_t focused_ws_id,
    parked_list_t *live_parked_out,
    id_list_t *to_restore_out
) {
    id_list_t matching = {0};
    id_list_t orphans = {0};
    for (size_t i = 0; i < parked->len; i++) {
        uint64_t eid = parked->items[i].id;
        uint64_t ews = parked->items[i].ws_id;
        if (!id_list_contains(floating_non_pip_ids, eid) ||
            (excluded_ids && id_list_contains(excluded_ids, eid))) {
            continue;
        }
        if (live_parked_out) {
            (void)parked_list_set(live_parked_out, eid, ews);
        }
        if (ews == focused_ws_id) {
            (void)id_list_push(&matching, eid);
        } else if (!id_list_contains(live_ws_ids, ews)) {
            (void)id_list_push(&orphans, eid);
        }
    }
    if (matching.len > 0) {
        *to_restore_out = matching;
        id_list_free(&orphans);
    } else {
        *to_restore_out = orphans;
        id_list_free(&matching);
    }
}

static float_init_t float_for_scratchpad(
    line_conn_t *c,
    uint64_t win_id,
    id_list_t *floated_ids
) {
    if (!niri_move_window_to_floating(c, win_id)) {
        return FLOAT_INIT_ERROR;
    }
    if (!id_list_contains(floated_ids, win_id)) {
        niri_apply_default_float_geometry(c, win_id);
        (void)id_list_push(floated_ids, win_id);
        return FLOAT_INIT_NEW;
    }
    return FLOAT_INIT_REUSED;
}

static int cmd_float(line_conn_t *c, const ctl_config_t *cfg) {
    json_t *fw_resp = niri_request(c, "\"FocusedWindow\"");
    if (!fw_resp) {
        return 1;
    }
    json_t *fw = json_object_get(fw_resp, "FocusedWindow");
    if (!json_is_object(fw) || json_is_true(json_object_get(fw, "is_floating"))) {
        json_decref(fw_resp);
        return 0;
    }

    json_t *jid = json_object_get(fw, "id");
    if (!json_is_integer(jid) || json_integer_value(jid) < 0) {
        json_decref(fw_resp);
        return 1;
    }
    uint64_t win_id = (uint64_t)json_integer_value(jid);
    json_t *jws = json_object_get(fw, "workspace_id");
    bool has_ws = json_is_integer(jws);
    json_int_t ws_id = has_ws ? json_integer_value(jws) : -1;
    bool pip = window_is_pip(fw);
    json_decref(fw_resp);

    json_t *wins_resp = niri_request(c, "\"Windows\"");
    if (!wins_resp) {
        return 1;
    }
    json_t *wins = json_object_get(wins_resp, "Windows");
    if (!json_is_array(wins)) {
        json_decref(wins_resp);
        return 1;
    }

    dims_t out = query_focused_output_size(c);
    id_list_t live_ids = {0};
    collect_live_ids(wins, &live_ids);

    point_list_t peers = {0};
    size_t idx;
    json_t *win;
    json_array_foreach(wins, idx, win) {
        json_t *jpeer_id = json_object_get(win, "id");
        json_t *jpeer_ws = json_object_get(win, "workspace_id");
        if (!json_is_integer(jpeer_id) || (uint64_t)json_integer_value(jpeer_id) == win_id) {
            continue;
        }
        if (!json_is_true(json_object_get(win, "is_floating")) || window_is_pip(win)) {
            continue;
        }
        if (has_ws && (!json_is_integer(jpeer_ws) || json_integer_value(jpeer_ws) != ws_id)) {
            continue;
        }
        point_t pt;
        if (window_read_pos(win, &pt)) {
            (void)point_list_push(&peers, pt);
        }
    }
    json_decref(wins_resp);

    local_state_t st = {0};
    if (cfg->has_state_path) {
        local_state_load(cfg->state_path, &st);
    }
    bool already_floated = id_list_contains(&st.floated_ids, win_id);

    int rc = 0;
    if (!niri_move_window_to_floating(c, win_id)) {
        rc = 1;
        goto cleanup;
    }

    if (!pip) {
        if (!already_floated) {
            niri_apply_default_float_geometry(c, win_id);

            point_t pos = {.x = out.w * 0.20, .y = out.h * 0.15};
            (void)query_focused_window_pos(c, &pos);
            (void)nudge_window_away_from_peers(c, win_id, pos, out, &peers);

            (void)id_list_push(&st.floated_ids, win_id);
            if (cfg->has_state_path) {
                local_state_save(cfg->state_path, &st, &live_ids);
            }
        } else {
            point_t pos;
            if (query_focused_window_pos(c, &pos) && has_peer_collision(pos, &peers)) {
                (void)nudge_window_away_from_peers(c, win_id, pos, out, &peers);
            }
        }
    }

cleanup:
    local_state_free(&st);
    id_list_free(&live_ids);
    point_list_free(&peers);
    return rc;
}

static bool float_hide_via_nirius(
    line_conn_t *c,
    const ctl_config_t *cfg,
    const desktop_snapshot_t *snap
) {
    if (!cfg->has_nirius_sock) {
        return false;
    }

    id_list_t live_sp = {0};
    if (!nirius_sync_live_scratchpad(cfg->nirius_sock, &snap->floating_non_pip_ids, &live_sp)) {
        return false;
    }

    bool handled = false;
    id_list_t visible_ordinary = {0};
    collect_visible_ordinary_floats(
        snap->wins, &snap->floating_non_pip_ids, &live_sp, snap->focused_ws_id, &visible_ordinary
    );

    if (visible_ordinary.len > 0) {
        bool focused_was_ordinary =
            snap->has_focused_win && id_list_contains(&visible_ordinary, snap->focused_win_id);
        if (nirius_float_park(cfg->nirius_sock, snap->focused_ws_id, &visible_ordinary)) {
            handled = true;
            if (focused_was_ordinary) {
                (void)niri_focus_tiling(c);
            }
        }
    } else {
        parked_list_t parked = {0};
        if (nirius_list_parked_floats(cfg->nirius_sock, &parked)) {
            id_list_t to_restore = {0};
            select_parked_floats_to_restore(
                &parked,
                &snap->floating_non_pip_ids,
                &live_sp,
                &snap->live_ws_ids,
                snap->focused_ws_id,
                NULL,
                &to_restore
            );
            if (to_restore.len == 0) {
                handled = true;
            } else if (nirius_float_restore(cfg->nirius_sock, snap->focused_ws_id)) {
                handled = true;
                deoverlap_floating_windows(c, snap->focused_ws_id, &to_restore);
            }
            id_list_free(&to_restore);
        }
        parked_list_free(&parked);
    }

    id_list_free(&visible_ordinary);
    id_list_free(&live_sp);
    return handled;
}

static void float_hide_via_state(
    line_conn_t *c,
    const ctl_config_t *cfg,
    const desktop_snapshot_t *snap
) {
    if (!cfg->has_state_path) {
        return;
    }

    local_state_t st = {0};
    local_state_load(cfg->state_path, &st);

    id_list_t visible_ordinary = {0};
    collect_visible_ordinary_floats(
        snap->wins, &snap->floating_non_pip_ids, &st.hidden_ids, snap->focused_ws_id, &visible_ordinary
    );

    if (visible_ordinary.len > 0) {
        bool focused_was_ordinary =
            snap->has_focused_win && id_list_contains(&visible_ordinary, snap->focused_win_id);
        uint64_t bottom_ws_id = 0;
        if (find_bottom_workspace(snap->wss, snap->focused_ws_id, snap->focused_output, &bottom_ws_id)) {
            for (size_t i = 0; i < visible_ordinary.len; i++) {
                uint64_t wid = visible_ordinary.items[i];
                if (niri_move_window_to_workspace(c, wid, bottom_ws_id, false)) {
                    (void)parked_list_set(&st.parked_floats, wid, snap->focused_ws_id);
                }
            }
            local_state_save(cfg->state_path, &st, &snap->live_ids);
            if (focused_was_ordinary) {
                (void)niri_focus_tiling(c);
            }
        }
    } else {
        parked_list_t live_parked = {0};
        id_list_t to_restore = {0};
        select_parked_floats_to_restore(
            &st.parked_floats,
            &snap->floating_non_pip_ids,
            &st.hidden_ids,
            &snap->live_ws_ids,
            snap->focused_ws_id,
            &live_parked,
            &to_restore
        );
        if (to_restore.len > 0) {
            for (size_t i = 0; i < to_restore.len; i++) {
                uint64_t wid = to_restore.items[i];
                bool focus_last = (i + 1 == to_restore.len);
                if (niri_move_window_to_workspace(c, wid, snap->focused_ws_id, focus_last)) {
                    parked_list_remove(&live_parked, wid);
                }
            }
            parked_list_free(&st.parked_floats);
            st.parked_floats = live_parked;
            local_state_save(cfg->state_path, &st, &snap->live_ids);
            deoverlap_floating_windows(c, snap->focused_ws_id, &to_restore);
        } else if (live_parked.len != st.parked_floats.len) {
            parked_list_free(&st.parked_floats);
            st.parked_floats = live_parked;
            local_state_save(cfg->state_path, &st, &snap->live_ids);
        } else {
            parked_list_free(&live_parked);
        }
        id_list_free(&to_restore);
    }

    id_list_free(&visible_ordinary);
    local_state_free(&st);
}

static int cmd_float_hide(line_conn_t *c, const ctl_config_t *cfg) {
    desktop_snapshot_t snap;
    if (!desktop_snapshot_load(c, &snap)) {
        return 1;
    }
    if (snap.has_focused_ws && !float_hide_via_nirius(c, cfg, &snap)) {
        float_hide_via_state(c, cfg, &snap);
    }
    desktop_snapshot_free(&snap);
    return 0;
}

static nirius_outcome_t scratchpad_toggle_via_nirius(
    line_conn_t *c,
    const ctl_config_t *cfg,
    const desktop_snapshot_t *snap,
    bool *is_floating
) {
    if (!cfg->has_nirius_sock) {
        return NIRIUS_FALLBACK;
    }

    id_list_t live_sp = {0};
    if (!nirius_sync_live_scratchpad(cfg->nirius_sock, &snap->floating_non_pip_ids, &live_sp)) {
        return NIRIUS_FALLBACK;
    }

    nirius_outcome_t res = NIRIUS_FALLBACK;
    uint64_t win_id = snap->focused_win_id;
    if (id_list_contains(&live_sp, win_id)) {
        if (nirius_toggle_id(cfg->nirius_sock, win_id, true)) {
            res = NIRIUS_HANDLED;
        }
        goto cleanup;
    }

    if (!*is_floating) {
        local_state_t st = {0};
        if (cfg->has_state_path) {
            local_state_load(cfg->state_path, &st);
        }
        float_init_t init = float_for_scratchpad(c, win_id, &st.floated_ids);
        if (init == FLOAT_INIT_ERROR) {
            local_state_free(&st);
            res = NIRIUS_ERROR;
            goto cleanup;
        }
        *is_floating = true;
        if (init == FLOAT_INIT_NEW && cfg->has_state_path) {
            local_state_save(cfg->state_path, &st, &snap->live_ids);
        }
        local_state_free(&st);
    }

    if (nirius_toggle_id(cfg->nirius_sock, win_id, false)) {
        res = NIRIUS_HANDLED;
        (void)niri_focus_tiling(c);
    }

cleanup:
    id_list_free(&live_sp);
    return res;
}

static int scratchpad_toggle_via_state(
    line_conn_t *c,
    const ctl_config_t *cfg,
    const desktop_snapshot_t *snap,
    bool is_floating
) {
    if (!cfg->has_state_path) {
        return 0;
    }

    local_state_t st = {0};
    local_state_load(cfg->state_path, &st);

    int rc = 0;
    uint64_t win_id = snap->focused_win_id;
    if (id_list_contains(&st.hidden_ids, win_id)) {
        id_list_remove(&st.hidden_ids, win_id);
        parked_list_remove(&st.parked_floats, win_id);
        local_state_save(cfg->state_path, &st, &snap->live_ids);
        goto cleanup;
    }

    if (!is_floating && float_for_scratchpad(c, win_id, &st.floated_ids) == FLOAT_INIT_ERROR) {
        rc = 1;
        goto cleanup;
    }

    uint64_t bottom_ws_id = 0;
    if (snap->has_focused_ws &&
        find_bottom_workspace(snap->wss, snap->focused_ws_id, snap->focused_output, &bottom_ws_id)) {
        if (niri_move_window_to_workspace(c, win_id, bottom_ws_id, false)) {
            (void)id_list_push(&st.hidden_ids, win_id);
            parked_list_remove(&st.parked_floats, win_id);
            local_state_save(cfg->state_path, &st, &snap->live_ids);
            (void)niri_focus_tiling(c);
        }
    }

cleanup:
    local_state_free(&st);
    return rc;
}

static int cmd_scratchpad_toggle(line_conn_t *c, const ctl_config_t *cfg) {
    desktop_snapshot_t snap;
    if (!desktop_snapshot_load(c, &snap)) {
        return 1;
    }

    int rc = 0;
    if (!json_is_object(snap.fw) || snap.focused_win_pip) {
        goto cleanup;
    }
    if (!snap.has_focused_win) {
        rc = 1;
        goto cleanup;
    }

    bool is_floating = snap.focused_win_floating;
    nirius_outcome_t nirius_res = scratchpad_toggle_via_nirius(c, cfg, &snap, &is_floating);
    if (nirius_res == NIRIUS_ERROR) {
        rc = 1;
    } else if (nirius_res == NIRIUS_FALLBACK) {
        rc = scratchpad_toggle_via_state(c, cfg, &snap, is_floating);
    }

cleanup:
    desktop_snapshot_free(&snap);
    return rc;
}

static bool scratchpad_hide_via_nirius(
    line_conn_t *c,
    const ctl_config_t *cfg,
    const desktop_snapshot_t *snap
) {
    if (!cfg->has_nirius_sock) {
        return false;
    }

    id_list_t live_sp = {0};
    if (!nirius_sync_live_scratchpad(cfg->nirius_sock, &snap->floating_non_pip_ids, &live_sp)) {
        return false;
    }

    id_list_t visible_sp = {0};
    for (size_t i = 0; i < live_sp.len; i++) {
        if (window_on_workspace(snap->wins, live_sp.items[i], snap->focused_ws_id)) {
            (void)id_list_push(&visible_sp, live_sp.items[i]);
        }
    }
    bool focused_was_sp = snap->has_focused_win && id_list_contains(&visible_sp, snap->focused_win_id);

    bool handled = false;
    if (visible_sp.len > 0) {
        if (nirius_request(cfg->nirius_sock, "\"ScratchpadHideAll\"", NULL)) {
            handled = true;
            if (focused_was_sp) {
                (void)niri_focus_tiling(c);
            }
        }
    } else if (live_sp.len > 0) {
        if (nirius_request(cfg->nirius_sock, "\"ScratchpadShowAll\"", NULL)) {
            handled = true;
            deoverlap_floating_windows(c, snap->focused_ws_id, &live_sp);
        }
    } else {
        handled = true;
    }

    id_list_free(&visible_sp);
    id_list_free(&live_sp);
    return handled;
}

static void scratchpad_hide_via_state(
    line_conn_t *c,
    const ctl_config_t *cfg,
    const desktop_snapshot_t *snap
) {
    if (!cfg->has_state_path) {
        return;
    }

    local_state_t st = {0};
    local_state_load(cfg->state_path, &st);

    id_list_t live_sp = {0};
    id_list_t visible_sp = {0};
    id_list_t stashed_sp = {0};
    for (size_t i = 0; i < st.hidden_ids.len; i++) {
        uint64_t wid = st.hidden_ids.items[i];
        if (!id_list_contains(&snap->floating_non_pip_ids, wid)) {
            continue;
        }
        (void)id_list_push(&live_sp, wid);
        if (window_on_workspace(snap->wins, wid, snap->focused_ws_id)) {
            (void)id_list_push(&visible_sp, wid);
        } else {
            (void)id_list_push(&stashed_sp, wid);
        }
    }
    bool focused_was_sp = snap->has_focused_win && id_list_contains(&visible_sp, snap->focused_win_id);

    if (visible_sp.len > 0) {
        uint64_t bottom_ws_id = 0;
        if (find_bottom_workspace(snap->wss, snap->focused_ws_id, snap->focused_output, &bottom_ws_id)) {
            for (size_t i = 0; i < visible_sp.len; i++) {
                (void)niri_move_window_to_workspace(c, visible_sp.items[i], bottom_ws_id, false);
            }
            id_list_free(&st.hidden_ids);
            st.hidden_ids = live_sp;
            live_sp = (id_list_t){0};
            local_state_save(cfg->state_path, &st, &snap->live_ids);
            if (focused_was_sp) {
                (void)niri_focus_tiling(c);
            }
        }
    } else if (stashed_sp.len > 0) {
        for (size_t i = 0; i < stashed_sp.len; i++) {
            bool focus_last = (i + 1 == stashed_sp.len);
            (void)niri_move_window_to_workspace(c, stashed_sp.items[i], snap->focused_ws_id, focus_last);
        }
        id_list_free(&st.hidden_ids);
        st.hidden_ids = live_sp;
        live_sp = (id_list_t){0};
        local_state_save(cfg->state_path, &st, &snap->live_ids);
        deoverlap_floating_windows(c, snap->focused_ws_id, &st.hidden_ids);
    } else if (live_sp.len != st.hidden_ids.len) {
        id_list_free(&st.hidden_ids);
        st.hidden_ids = live_sp;
        live_sp = (id_list_t){0};
        local_state_save(cfg->state_path, &st, &snap->live_ids);
    }

    id_list_free(&visible_sp);
    id_list_free(&stashed_sp);
    id_list_free(&live_sp);
    local_state_free(&st);
}

static int cmd_scratchpad_hide(line_conn_t *c, const ctl_config_t *cfg) {
    desktop_snapshot_t snap;
    if (!desktop_snapshot_load(c, &snap)) {
        return 1;
    }
    if (snap.has_focused_ws && !scratchpad_hide_via_nirius(c, cfg, &snap)) {
        scratchpad_hide_via_state(c, cfg, &snap);
    }
    desktop_snapshot_free(&snap);
    return 0;
}

/* --- Desktop snapshot & local state storage --- */

static void desktop_snapshot_free(desktop_snapshot_t *snap) {
    id_list_free(&snap->live_ids);
    id_list_free(&snap->live_ws_ids);
    id_list_free(&snap->floating_non_pip_ids);
    if (snap->wins_resp) json_decref(snap->wins_resp);
    if (snap->wss_resp) json_decref(snap->wss_resp);
    if (snap->fw_resp) json_decref(snap->fw_resp);
    memset(snap, 0, sizeof(*snap));
}

static bool extract_focused_workspace(json_t *wss, uint64_t *ws_id_out, const char **output_out) {
    size_t idx;
    json_t *ws;
    json_array_foreach(wss, idx, ws) {
        if (json_is_true(json_object_get(ws, "is_focused"))) {
            json_t *jid = json_object_get(ws, "id");
            if (json_is_integer(jid) && json_integer_value(jid) >= 0) {
                *ws_id_out = (uint64_t)json_integer_value(jid);
                *output_out = json_string_value(json_object_get(ws, "output"));
                return true;
            }
        }
    }
    return false;
}

static void collect_live_ids(json_t *items, id_list_t *out) {
    size_t idx;
    json_t *item;
    json_array_foreach(items, idx, item) {
        json_t *jid = json_object_get(item, "id");
        if (json_is_integer(jid) && json_integer_value(jid) >= 0) {
            (void)id_list_push(out, (uint64_t)json_integer_value(jid));
        }
    }
}

static void collect_floating_non_pip_ids(json_t *windows, id_list_t *out) {
    size_t idx;
    json_t *win;
    json_array_foreach(windows, idx, win) {
        json_t *jid = json_object_get(win, "id");
        if (!json_is_integer(jid) || json_integer_value(jid) < 0) {
            continue;
        }
        if (!json_is_true(json_object_get(win, "is_floating")) || window_is_pip(win)) {
            continue;
        }
        (void)id_list_push(out, (uint64_t)json_integer_value(jid));
    }
}

static bool desktop_snapshot_load(line_conn_t *c, desktop_snapshot_t *snap) {
    memset(snap, 0, sizeof(*snap));
    snap->wins_resp = niri_request(c, "\"Windows\"");
    snap->wss_resp = niri_request(c, "\"Workspaces\"");
    snap->fw_resp = niri_request(c, "\"FocusedWindow\"");
    if (!snap->wins_resp || !snap->wss_resp || !snap->fw_resp) {
        desktop_snapshot_free(snap);
        return false;
    }

    snap->wins = json_object_get(snap->wins_resp, "Windows");
    snap->wss = json_object_get(snap->wss_resp, "Workspaces");
    snap->fw = json_object_get(snap->fw_resp, "FocusedWindow");
    if (!json_is_array(snap->wins) || !json_is_array(snap->wss)) {
        desktop_snapshot_free(snap);
        return false;
    }

    collect_live_ids(snap->wins, &snap->live_ids);
    collect_live_ids(snap->wss, &snap->live_ws_ids);
    collect_floating_non_pip_ids(snap->wins, &snap->floating_non_pip_ids);
    snap->has_focused_ws =
        extract_focused_workspace(snap->wss, &snap->focused_ws_id, &snap->focused_output);

    if (json_is_object(snap->fw)) {
        snap->focused_win_pip = window_is_pip(snap->fw);
        snap->focused_win_floating = json_is_true(json_object_get(snap->fw, "is_floating"));
        json_t *jid = json_object_get(snap->fw, "id");
        if (json_is_integer(jid) && json_integer_value(jid) >= 0) {
            snap->has_focused_win = true;
            snap->focused_win_id = (uint64_t)json_integer_value(jid);
        }
    }
    return true;
}

static void load_id_array(json_t *obj, const char *key, id_list_t *out) {
    json_t *arr = json_object_get(obj, key);
    if (!json_is_array(arr)) {
        return;
    }
    size_t idx;
    json_t *val;
    json_array_foreach(arr, idx, val) {
        if (json_is_integer(val) && json_integer_value(val) >= 0) {
            (void)id_list_push(out, (uint64_t)json_integer_value(val));
        }
    }
}

static void load_parked_array(json_t *obj, parked_list_t *out) {
    json_t *arr = json_object_get(obj, "parked_floats");
    if (!json_is_array(arr)) {
        return;
    }
    size_t idx;
    json_t *entry;
    json_array_foreach(arr, idx, entry) {
        if (!json_is_object(entry)) {
            continue;
        }
        json_t *jid = json_object_get(entry, "id");
        json_t *jws = json_object_get(entry, "ws");
        if (json_is_integer(jid) && json_is_integer(jws)) {
            json_int_t idv = json_integer_value(jid);
            json_int_t wsv = json_integer_value(jws);
            if (idv >= 0 && wsv >= 0) {
                (void)parked_list_set(out, (uint64_t)idv, (uint64_t)wsv);
            }
        }
    }
}

static void local_state_load(const char *path, local_state_t *st) {
    memset(st, 0, sizeof(*st));
    json_error_t jerr;
    json_t *root = json_load_file(path, 0, &jerr);
    if (!root) {
        return;
    }
    if (json_is_object(root)) {
        load_id_array(root, "floated_ids", &st->floated_ids);
        load_id_array(root, "hidden_ids", &st->hidden_ids);
        load_parked_array(root, &st->parked_floats);
    }
    json_decref(root);
}

static json_t *build_pruned_id_array(const id_list_t *src, const id_list_t *live_ids) {
    json_t *arr = json_array();
    if (!arr) {
        return NULL;
    }
    for (size_t i = 0; i < src->len; i++) {
        if (!live_ids || id_list_contains(live_ids, src->items[i])) {
            json_t *num = json_integer((json_int_t)src->items[i]);
            if (!num || json_array_append_new(arr, num) != 0) {
                json_decref(arr);
                return NULL;
            }
        }
    }
    return arr;
}

static json_t *build_pruned_parked_array(const parked_list_t *src, const id_list_t *live_ids) {
    json_t *arr = json_array();
    if (!arr) {
        return NULL;
    }
    for (size_t i = 0; i < src->len; i++) {
        if (!live_ids || id_list_contains(live_ids, src->items[i].id)) {
            json_t *entry = json_object();
            json_t *jid = json_integer((json_int_t)src->items[i].id);
            json_t *jws = json_integer((json_int_t)src->items[i].ws_id);
            if (!entry || !jid || !jws) {
                if (entry) json_decref(entry);
                if (jid) json_decref(jid);
                if (jws) json_decref(jws);
                json_decref(arr);
                return NULL;
            }
            json_object_set_new(entry, "id", jid);
            json_object_set_new(entry, "ws", jws);
            if (json_array_append_new(arr, entry) != 0) {
                json_decref(arr);
                return NULL;
            }
        }
    }
    return arr;
}

static void local_state_save(const char *path, const local_state_t *st, const id_list_t *live_ids) {
    char tmp_path[PATH_MAX];
    int n = snprintf(tmp_path, sizeof(tmp_path), "%s.tmp.%ld", path, (long)getpid());
    if (n <= 0 || (size_t)n >= sizeof(tmp_path)) {
        return;
    }

    json_t *root = json_object();
    json_t *jfloated = build_pruned_id_array(&st->floated_ids, live_ids);
    json_t *jhidden = build_pruned_id_array(&st->hidden_ids, live_ids);
    json_t *jparked = build_pruned_parked_array(&st->parked_floats, live_ids);
    if (!root || !jfloated || !jhidden || !jparked) {
        if (root) json_decref(root);
        if (jfloated) json_decref(jfloated);
        if (jhidden) json_decref(jhidden);
        if (jparked) json_decref(jparked);
        return;
    }

    json_object_set_new(root, "floated_ids", jfloated);
    json_object_set_new(root, "hidden_ids", jhidden);
    json_object_set_new(root, "parked_floats", jparked);

    int rc = json_dump_file(root, tmp_path, JSON_COMPACT);
    json_decref(root);
    if (rc == 0) {
        if (rename(tmp_path, path) != 0) {
            (void)unlink(tmp_path);
        }
    } else {
        (void)unlink(tmp_path);
    }
}

static void local_state_free(local_state_t *st) {
    id_list_free(&st->floated_ids);
    id_list_free(&st->hidden_ids);
    parked_list_free(&st->parked_floats);
}

/* --- Window predicates, geometry & cascade placement --- */

static bool ends_with(const char *s, const char *suffix) {
    if (!s || !suffix) {
        return false;
    }
    size_t slen = strlen(s);
    size_t suflen = strlen(suffix);
    return slen >= suflen && strcmp(s + slen - suflen, suffix) == 0;
}

static bool window_is_pip(json_t *win) {
    const char *app_id = json_string_value(json_object_get(win, "app_id"));
    const char *title = json_string_value(json_object_get(win, "title"));
    if (!app_id || !title) {
        return false;
    }
    if (!ends_with(app_id, "firefox") && !ends_with(app_id, "zen")) {
        return false;
    }
    return strcmp(title, "Picture-in-Picture") == 0 || strcmp(title, "화면 속 화면") == 0;
}

static bool window_on_workspace(json_t *wins, uint64_t win_id, uint64_t ws_id) {
    size_t idx;
    json_t *win;
    json_array_foreach(wins, idx, win) {
        json_t *jid = json_object_get(win, "id");
        json_t *jws = json_object_get(win, "workspace_id");
        if (json_is_integer(jid) && (uint64_t)json_integer_value(jid) == win_id) {
            return json_is_integer(jws) && (uint64_t)json_integer_value(jws) == ws_id;
        }
    }
    return false;
}

static bool window_is_workspace_float(json_t *win, uint64_t ws_id, uint64_t *id_out) {
    json_t *jid = json_object_get(win, "id");
    json_t *jws = json_object_get(win, "workspace_id");
    if (!json_is_integer(jid) || json_integer_value(jid) < 0 || !json_is_integer(jws)) {
        return false;
    }
    if ((uint64_t)json_integer_value(jws) != ws_id) {
        return false;
    }
    if (!json_is_true(json_object_get(win, "is_floating")) || window_is_pip(win)) {
        return false;
    }
    *id_out = (uint64_t)json_integer_value(jid);
    return true;
}

static bool window_read_pos(json_t *win, point_t *out) {
    json_t *layout = json_object_get(win, "layout");
    if (!json_is_object(layout)) {
        return false;
    }
    json_t *pos = json_object_get(layout, "tile_pos_in_workspace_view");
    if (!json_is_array(pos) || json_array_size(pos) < 2) {
        return false;
    }
    json_t *jx = json_array_get(pos, 0);
    json_t *jy = json_array_get(pos, 1);
    if (!json_is_number(jx) || !json_is_number(jy)) {
        return false;
    }
    out->x = json_number_value(jx);
    out->y = json_number_value(jy);
    return true;
}

static dims_t query_focused_output_size(line_conn_t *c) {
    dims_t out = {.w = 1920.0, .h = 1080.0};
    json_t *resp = niri_request(c, "\"FocusedOutput\"");
    if (!resp) {
        return out;
    }
    json_t *fout = json_object_get(resp, "FocusedOutput");
    json_t *logical = json_is_object(fout) ? json_object_get(fout, "logical") : NULL;
    if (json_is_object(logical)) {
        double lw = json_number_value(json_object_get(logical, "width"));
        double lh = json_number_value(json_object_get(logical, "height"));
        if (lw > 0.0 && lh > 0.0) {
            out.w = lw;
            out.h = lh;
        }
    }
    json_decref(resp);
    return out;
}

static bool query_focused_window_pos(line_conn_t *c, point_t *out) {
    json_t *resp = niri_request(c, "\"FocusedWindow\"");
    if (!resp) {
        return false;
    }
    json_t *fw = json_object_get(resp, "FocusedWindow");
    bool ok = json_is_object(fw) && window_read_pos(fw, out);
    json_decref(resp);
    return ok;
}

static bool find_bottom_workspace(
    json_t *wss,
    uint64_t focused_ws_id,
    const char *focused_output,
    uint64_t *bottom_ws_out
) {
    bool has_bottom = false;
    json_int_t max_idx = -1;
    size_t idx;
    json_t *ws;
    json_array_foreach(wss, idx, ws) {
        const char *out = json_string_value(json_object_get(ws, "output"));
        if (focused_output && (!out || strcmp(out, focused_output) != 0)) {
            continue;
        }
        json_t *jid = json_object_get(ws, "id");
        json_t *jidx = json_object_get(ws, "idx");
        if (!json_is_integer(jid) || json_integer_value(jid) < 0 || !json_is_integer(jidx)) {
            continue;
        }
        uint64_t wid = (uint64_t)json_integer_value(jid);
        json_int_t widx = json_integer_value(jidx);
        if (wid != focused_ws_id && widx > max_idx) {
            max_idx = widx;
            *bottom_ws_out = wid;
            has_bottom = true;
        }
    }
    return has_bottom;
}

static bool has_peer_collision(point_t pos, const point_list_t *peers) {
    for (size_t i = 0; i < peers->len; i++) {
        if (fabs(pos.x - peers->items[i].x) < 36.0 && fabs(pos.y - peers->items[i].y) < 36.0) {
            return true;
        }
    }
    return false;
}

static point_t choose_cascade_offset(point_t base, dims_t out, const point_list_t *peers) {
    static const double STEP = 44.0;
    double lim_x = fmax(44.0, out.w * 0.18);
    double lim_y = fmax(44.0, out.h * 0.13);

    if (!has_peer_collision(base, peers)) {
        return (point_t){0.0, 0.0};
    }

    /* Pass 1: balanced center diagonal */
    for (int k = 1; k <= 8; k++) {
        double d = k * STEP;
        if (d <= lim_x && d <= lim_y) {
            if (!has_peer_collision((point_t){base.x + d, base.y + d}, peers)) {
                return (point_t){d, d};
            }
            if (!has_peer_collision((point_t){base.x - d, base.y - d}, peers)) {
                return (point_t){-d, -d};
            }
        }
    }

    /* Pass 2: horizontal & edge-shifted */
    for (int k = 1; k <= 8; k++) {
        double d = k * STEP;
        point_t candidates[4] = {
            {d, 0.0},
            {-d, 0.0},
            {d, -lim_y},
            {-d, lim_y},
        };
        for (int i = 0; i < 4; i++) {
            point_t c = candidates[i];
            if (fabs(c.x) <= lim_x + 0.5 && fabs(c.y) <= lim_y + 0.5 &&
                !has_peer_collision((point_t){base.x + c.x, base.y + c.y}, peers)) {
                return c;
            }
        }
    }

    /* Pass 3: full grid sweep within clamped bounds */
    for (double dy = -lim_y; dy <= lim_y + 0.5; dy += STEP) {
        for (double dx = -lim_x; dx <= lim_x + 0.5; dx += STEP) {
            if (!has_peer_collision((point_t){base.x + dx, base.y + dy}, peers)) {
                return (point_t){dx, dy};
            }
        }
    }

    double fb = (double)((peers->len % 5u) * 24u);
    return (point_t){fmin(fb, lim_x), fmin(fb, lim_y)};
}

static point_t nudge_window_away_from_peers(
    line_conn_t *c,
    uint64_t win_id,
    point_t pos,
    dims_t out,
    const point_list_t *peers
) {
    point_t delta = choose_cascade_offset(pos, out, peers);
    if ((fabs(delta.x) > 0.5 || fabs(delta.y) > 0.5) &&
        niri_adjust_floating_pos(c, win_id, delta)) {
        return (point_t){pos.x + delta.x, pos.y + delta.y};
    }
    return pos;
}

static void deoverlap_floating_windows(
    line_conn_t *c,
    uint64_t focused_ws_id,
    const id_list_t *target_ids
) {
    json_t *wins_resp = niri_request(c, "\"Windows\"");
    if (!wins_resp) {
        return;
    }
    json_t *wins = json_object_get(wins_resp, "Windows");
    if (!json_is_array(wins)) {
        json_decref(wins_resp);
        return;
    }

    dims_t out = query_focused_output_size(c);
    point_list_t peers = {0};
    size_t idx;
    json_t *win;

    /* Collect positions of remaining floating peers on the target workspace. */
    json_array_foreach(wins, idx, win) {
        uint64_t wid = 0;
        point_t pt;
        if (window_is_workspace_float(win, focused_ws_id, &wid) &&
            !id_list_contains(target_ids, wid) &&
            window_read_pos(win, &pt)) {
            (void)point_list_push(&peers, pt);
        }
    }

    /* Nudge restored windows away from fixed peers and each other. */
    json_array_foreach(wins, idx, win) {
        uint64_t wid = 0;
        point_t pos;
        if (!window_is_workspace_float(win, focused_ws_id, &wid) ||
            !id_list_contains(target_ids, wid) ||
            !window_read_pos(win, &pos)) {
            continue;
        }
        if (has_peer_collision(pos, &peers)) {
            pos = nudge_window_away_from_peers(c, wid, pos, out, &peers);
        }
        (void)point_list_push(&peers, pos);
    }

    point_list_free(&peers);
    json_decref(wins_resp);
}

/* --- Niri & Nirius IPC --- */

static bool niri_action(line_conn_t *c, const char *json_payload) {
    json_t *res = niri_request(c, json_payload);
    if (!res) {
        return false;
    }
    json_decref(res);
    return true;
}

static bool niri_focus_tiling(line_conn_t *c) {
    return niri_action(c, "{\"Action\":{\"FocusTiling\":{}}}");
}

static bool niri_move_window_to_floating(line_conn_t *c, uint64_t win_id) {
    char cmd[256];
    snprintf(
        cmd,
        sizeof(cmd),
        "{\"Action\":{\"MoveWindowToFloating\":{\"id\":%llu}}}",
        (unsigned long long)win_id
    );
    return niri_action(c, cmd);
}

static bool niri_move_window_to_workspace(
    line_conn_t *c,
    uint64_t win_id,
    uint64_t ws_id,
    bool focus
) {
    char cmd[256];
    snprintf(
        cmd,
        sizeof(cmd),
        "{\"Action\":{\"MoveWindowToWorkspace\":{\"window_id\":%llu,\"reference\":{\"Id\":%llu},\"focus\":%s}}}",
        (unsigned long long)win_id,
        (unsigned long long)ws_id,
        focus ? "true" : "false"
    );
    return niri_action(c, cmd);
}

static bool niri_adjust_floating_pos(line_conn_t *c, uint64_t win_id, point_t delta) {
    char cmd[256];
    int n = snprintf(
        cmd,
        sizeof(cmd),
        "{\"Action\":{\"MoveFloatingWindow\":{\"id\":%llu,\"x\":{\"AdjustFixed\":%.3f},\"y\":{\"AdjustFixed\":%.3f}}}}",
        (unsigned long long)win_id,
        delta.x,
        delta.y
    );
    if (n <= 0 || (size_t)n >= sizeof(cmd)) {
        return false;
    }
    return niri_action(c, cmd);
}

static void niri_apply_default_float_geometry(line_conn_t *c, uint64_t win_id) {
    char cmd[256];
    snprintf(
        cmd,
        sizeof(cmd),
        "{\"Action\":{\"SetWindowWidth\":{\"id\":%llu,\"change\":{\"SetProportion\":60.0}}}}",
        (unsigned long long)win_id
    );
    (void)niri_action(c, cmd);

    snprintf(
        cmd,
        sizeof(cmd),
        "{\"Action\":{\"SetWindowHeight\":{\"id\":%llu,\"change\":{\"SetProportion\":70.0}}}}",
        (unsigned long long)win_id
    );
    (void)niri_action(c, cmd);

    snprintf(
        cmd,
        sizeof(cmd),
        "{\"Action\":{\"MoveFloatingWindow\":{\"id\":%llu,\"x\":{\"SetProportion\":20.0},\"y\":{\"SetProportion\":15.0}}}}",
        (unsigned long long)win_id
    );
    (void)niri_action(c, cmd);
}

static bool nirius_sync_live_scratchpad(
    const char *sock_path,
    const id_list_t *floating_non_pip_ids,
    id_list_t *live_sp_out
) {
    char *text = NULL;
    if (!nirius_request(sock_path, "\"ListScratchpad\"", &text)) {
        return false;
    }

    id_list_t raw_sp = {0};
    const char *p = text;
    while (p && *p != '\0') {
        if (strncmp(p, "id: ", 4) == 0) {
            char *end = NULL;
            unsigned long long id = strtoull(p + 4, &end, 10);
            if (end != p + 4) {
                (void)id_list_push(&raw_sp, (uint64_t)id);
            }
        }
        const char *nl = strchr(p, '\n');
        p = nl ? nl + 1 : NULL;
    }
    free(text);

    for (size_t i = 0; i < raw_sp.len; i++) {
        uint64_t id = raw_sp.items[i];
        if (!id_list_contains(floating_non_pip_ids, id)) {
            (void)nirius_toggle_id(sock_path, id, true);
        } else {
            (void)id_list_push(live_sp_out, id);
        }
    }
    id_list_free(&raw_sp);
    return true;
}

static bool nirius_toggle_id(const char *sock_path, uint64_t id, bool no_move) {
    char payload[512];
    int n = snprintf(
        payload,
        sizeof(payload),
        "{\"ScratchpadToggle\":{\"match_opts\":%s,\"no_move\":%s,\"id\":%llu}}",
        MATCH_OPTS_JSON,
        no_move ? "true" : "false",
        (unsigned long long)id
    );
    if (n <= 0 || (size_t)n >= sizeof(payload)) {
        return false;
    }
    return nirius_request(sock_path, payload, NULL);
}

static bool nirius_list_parked_floats(const char *sock_path, parked_list_t *out) {
    char *text = NULL;
    if (!nirius_request(sock_path, "\"ListParkedFloats\"", &text)) {
        return false;
    }
    const char *p = text;
    while (p && *p != '\0') {
        if (strncmp(p, "id: ", 4) == 0) {
            char *end = NULL;
            unsigned long long id = strtoull(p + 4, &end, 10);
            if (end != p + 4 && strncmp(end, ", home-workspace: ", 18) == 0) {
                char *ws_end = NULL;
                unsigned long long ws_id = strtoull(end + 18, &ws_end, 10);
                if (ws_end != end + 18) {
                    (void)parked_list_set(out, (uint64_t)id, (uint64_t)ws_id);
                }
            }
        }
        const char *nl = strchr(p, '\n');
        p = nl ? nl + 1 : NULL;
    }
    free(text);
    return true;
}

static bool nirius_float_park(const char *sock_path, uint64_t home_ws_id, const id_list_t *ids) {
    json_t *root = json_object();
    json_t *inner = json_object();
    json_t *arr = json_array();
    if (!root || !inner || !arr) {
        if (root) json_decref(root);
        if (inner) json_decref(inner);
        if (arr) json_decref(arr);
        return false;
    }
    for (size_t i = 0; i < ids->len; i++) {
        json_array_append_new(arr, json_integer((json_int_t)ids->items[i]));
    }
    json_object_set_new(inner, "home_ws_id", json_integer((json_int_t)home_ws_id));
    json_object_set_new(inner, "ids", arr);
    json_object_set_new(root, "FloatPark", inner);
    char *payload = json_dumps(root, JSON_COMPACT);
    json_decref(root);
    if (!payload) {
        return false;
    }
    bool ok = nirius_request(sock_path, payload, NULL);
    free(payload);
    return ok;
}

static bool nirius_float_restore(const char *sock_path, uint64_t ws_id) {
    char payload[128];
    int n = snprintf(
        payload,
        sizeof(payload),
        "{\"FloatRestore\":{\"ws_id\":%llu}}",
        (unsigned long long)ws_id
    );
    if (n <= 0 || (size_t)n >= sizeof(payload)) {
        return false;
    }
    return nirius_request(sock_path, payload, NULL);
}

/* --- Dynamic containers & UNIX socket I/O --- */

static void id_list_free(id_list_t *list) {
    free(list->items);
    list->items = NULL;
    list->len = 0;
    list->cap = 0;
}

static bool id_list_contains(const id_list_t *list, uint64_t id) {
    for (size_t i = 0; i < list->len; i++) {
        if (list->items[i] == id) {
            return true;
        }
    }
    return false;
}

static bool id_list_push(id_list_t *list, uint64_t id) {
    if (id_list_contains(list, id)) {
        return true;
    }
    if (list->len == list->cap) {
        size_t next_cap = list->cap ? list->cap * 2 : 16;
        uint64_t *next = realloc(list->items, next_cap * sizeof(uint64_t));
        if (!next) {
            return false;
        }
        list->items = next;
        list->cap = next_cap;
    }
    list->items[list->len++] = id;
    return true;
}

static void id_list_remove(id_list_t *list, uint64_t id) {
    for (size_t i = 0; i < list->len; i++) {
        if (list->items[i] == id) {
            for (size_t j = i + 1; j < list->len; j++) {
                list->items[j - 1] = list->items[j];
            }
            list->len--;
            return;
        }
    }
}

static void point_list_free(point_list_t *list) {
    free(list->items);
    list->items = NULL;
    list->len = 0;
    list->cap = 0;
}

static bool point_list_push(point_list_t *list, point_t pt) {
    if (list->len == list->cap) {
        size_t next_cap = list->cap ? list->cap * 2 : 16;
        point_t *next = realloc(list->items, next_cap * sizeof(point_t));
        if (!next) {
            return false;
        }
        list->items = next;
        list->cap = next_cap;
    }
    list->items[list->len++] = pt;
    return true;
}

static void parked_list_free(parked_list_t *list) {
    free(list->items);
    list->items = NULL;
    list->len = 0;
    list->cap = 0;
}

static bool parked_list_set(parked_list_t *list, uint64_t id, uint64_t ws_id) {
    for (size_t i = 0; i < list->len; i++) {
        if (list->items[i].id == id) {
            list->items[i].ws_id = ws_id;
            return true;
        }
    }
    if (list->len == list->cap) {
        size_t next_cap = list->cap ? list->cap * 2 : 16;
        parked_entry_t *next = realloc(list->items, next_cap * sizeof(parked_entry_t));
        if (!next) {
            return false;
        }
        list->items = next;
        list->cap = next_cap;
    }
    list->items[list->len++] = (parked_entry_t){.id = id, .ws_id = ws_id};
    return true;
}

static void parked_list_remove(parked_list_t *list, uint64_t id) {
    for (size_t i = 0; i < list->len; i++) {
        if (list->items[i].id == id) {
            for (size_t j = i + 1; j < list->len; j++) {
                list->items[j - 1] = list->items[j];
            }
            list->len--;
            return;
        }
    }
}

static int connect_unix_socket(const char *path, int timeout_sec) {
    if (!path || path[0] == '\0') {
        return -1;
    }
    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    if (strlen(path) >= sizeof(addr.sun_path)) {
        errno = ENAMETOOLONG;
        return -1;
    }
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) {
        return -1;
    }
    struct timeval tv = {.tv_sec = timeout_sec, .tv_usec = 0};
    (void)setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    (void)setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));

    addr.sun_family = AF_UNIX;
    strcpy(addr.sun_path, path);
    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        close(fd);
        return -1;
    }
    return fd;
}

static bool write_all(int fd, const char *buf, size_t len) {
    size_t sent = 0;
    while (sent < len) {
        ssize_t n = write(fd, buf + sent, len - sent);
        if (n < 0) {
            if (errno == EINTR) {
                continue;
            }
            return false;
        }
        sent += (size_t)n;
    }
    return true;
}

static void conn_close(line_conn_t *c) {
    if (c->fd >= 0) {
        close(c->fd);
        c->fd = -1;
    }
    free(c->buf);
    c->buf = NULL;
    c->len = 0;
    c->cap = 0;
}

static char *conn_read_line(line_conn_t *c) {
    static const size_t MAX_LINE = 16u * 1024u * 1024u;
    for (;;) {
        void *nl = c->len > 0 ? memchr(c->buf, '\n', c->len) : NULL;
        if (nl) {
            size_t line_len = (size_t)((char *)nl - c->buf);
            char *line = malloc(line_len + 1);
            if (!line) {
                return NULL;
            }
            memcpy(line, c->buf, line_len);
            line[line_len] = '\0';
            size_t rest = c->len - (line_len + 1);
            if (rest > 0) {
                memmove(c->buf, c->buf + line_len + 1, rest);
            }
            c->len = rest;
            return line;
        }
        if (c->len >= MAX_LINE) {
            return NULL;
        }
        if (c->cap - c->len < 4096) {
            size_t next_cap = c->cap ? c->cap * 2 : 8192;
            if (next_cap > MAX_LINE) {
                next_cap = MAX_LINE;
            }
            char *next = realloc(c->buf, next_cap);
            if (!next) {
                return NULL;
            }
            c->buf = next;
            c->cap = next_cap;
        }
        ssize_t n = read(c->fd, c->buf + c->len, c->cap - c->len);
        if (n < 0) {
            if (errno == EINTR) {
                continue;
            }
            return NULL;
        }
        if (n == 0) {
            return NULL;
        }
        c->len += (size_t)n;
    }
}

static json_t *niri_request(line_conn_t *c, const char *json_payload) {
    size_t plen = strlen(json_payload);
    char *wire = malloc(plen + 2);
    if (!wire) {
        return NULL;
    }
    memcpy(wire, json_payload, plen);
    wire[plen] = '\n';
    wire[plen + 1] = '\0';
    bool ok = write_all(c->fd, wire, plen + 1);
    free(wire);
    if (!ok) {
        return NULL;
    }

    char *line = conn_read_line(c);
    if (!line) {
        return NULL;
    }
    json_error_t jerr;
    json_t *root = json_loads(line, 0, &jerr);
    free(line);
    if (!root) {
        return NULL;
    }
    json_t *ok_val = json_object_get(root, "Ok");
    if (!ok_val) {
        json_decref(root);
        return NULL;
    }
    json_incref(ok_val);
    json_decref(root);
    return ok_val;
}

static char *read_until_eof(int fd) {
    static const size_t MAX_RESP = 4u * 1024u * 1024u;
    size_t cap = 4096;
    size_t len = 0;
    char *buf = malloc(cap);
    if (!buf) {
        return NULL;
    }
    for (;;) {
        if (cap - len < 1024) {
            if (cap >= MAX_RESP) {
                free(buf);
                return NULL;
            }
            size_t next_cap = cap * 2;
            char *next = realloc(buf, next_cap);
            if (!next) {
                free(buf);
                return NULL;
            }
            buf = next;
            cap = next_cap;
        }
        ssize_t n = read(fd, buf + len, cap - len - 1);
        if (n < 0) {
            if (errno == EINTR) {
                continue;
            }
            free(buf);
            return NULL;
        }
        if (n == 0) {
            break;
        }
        len += (size_t)n;
    }
    buf[len] = '\0';
    return buf;
}

static bool nirius_request(const char *sock_path, const char *json_payload, char **ok_text_out) {
    if (ok_text_out) {
        *ok_text_out = NULL;
    }
    int fd = connect_unix_socket(sock_path, 1);
    if (fd < 0) {
        return false;
    }
    if (!write_all(fd, json_payload, strlen(json_payload))) {
        close(fd);
        return false;
    }
    (void)shutdown(fd, SHUT_WR);
    char *raw = read_until_eof(fd);
    close(fd);
    if (!raw) {
        return false;
    }

    json_error_t jerr;
    json_t *root = json_loads(raw, 0, &jerr);
    free(raw);
    if (!root) {
        return false;
    }
    json_t *ok_val = json_object_get(root, "Ok");
    if (!ok_val || !json_is_string(ok_val)) {
        json_decref(root);
        return false;
    }
    if (ok_text_out) {
        const char *s = json_string_value(ok_val);
        size_t slen = strlen(s);
        *ok_text_out = malloc(slen + 1);
        if (!*ok_text_out) {
            json_decref(root);
            return false;
        }
        memcpy(*ok_text_out, s, slen + 1);
    }
    json_decref(root);
    return true;
}
