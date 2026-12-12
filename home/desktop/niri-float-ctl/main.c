#define _POSIX_C_SOURCE 200809L

#include "ipc.h"
#include "state.h"

#include <limits.h>
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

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
    point_t *items;
    size_t len;
    size_t cap;
} point_list_t;

typedef struct {
    win_list_t wins;
    ws_list_t wss;
    focused_win_status_t fw_status;
    win_info_t fw;
    bool has_focused_ws;
    ws_info_t focused_ws;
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

/* --- Snapshot, geometry & shared domain rules --- */

static const dims_t DEFAULT_FLOAT_SIZE_PCT = {.w = 60.0, .h = 70.0};
static const point_t DEFAULT_FLOAT_POS_PCT = {.x = 20.0, .y = 15.0};

static bool is_eligible_float(const win_info_t *w) {
    return w != NULL && w->is_floating && !w->is_pip;
}

static void apply_default_float_geometry(niri_conn_t *c, uint64_t win_id) {
    niri_set_float_geometry_pct(c, win_id, DEFAULT_FLOAT_SIZE_PCT, DEFAULT_FLOAT_POS_PCT);
}

static bool sync_live_scratchpad(const char *sock_path, const win_list_t *wins, id_list_t *live_sp_out) {
    id_list_t raw_sp = {0};
    if (!nirius_list_scratchpad(sock_path, &raw_sp)) {
        return false;
    }
    for (size_t i = 0; i < raw_sp.len; i++) {
        uint64_t id = raw_sp.items[i];
        const win_info_t *w = win_list_find(wins, id);
        if (!is_eligible_float(w)) {
            (void)nirius_scratchpad_remove(sock_path, id);
        } else {
            (void)id_list_push(live_sp_out, id);
        }
    }
    id_list_free(&raw_sp);
    return true;
}

static void desktop_snapshot_free(desktop_snapshot_t *snap) {
    win_list_free(&snap->wins);
    ws_list_free(&snap->wss);
    memset(snap, 0, sizeof(*snap));
}

static bool desktop_snapshot_load(niri_conn_t *c, desktop_snapshot_t *snap) {
    memset(snap, 0, sizeof(*snap));
    bool got_wins = niri_query_windows(c, &snap->wins);
    bool got_wss = niri_query_workspaces(c, &snap->wss);
    snap->fw_status = niri_query_focused_window(c, &snap->fw);
    if (!got_wins || !got_wss || snap->fw_status == FOCUSED_WIN_ERR) {
        desktop_snapshot_free(snap);
        return false;
    }

    for (size_t i = 0; i < snap->wss.len; i++) {
        if (snap->wss.items[i].is_focused) {
            snap->focused_ws = snap->wss.items[i];
            snap->has_focused_ws = true;
            break;
        }
    }
    return true;
}

static bool find_bottom_workspace(
    const ws_list_t *wss,
    const ws_info_t *focused_ws,
    uint64_t *bottom_ws_out
) {
    bool has_bottom = false;
    int64_t max_idx = -1;
    for (size_t i = 0; i < wss->len; i++) {
        const ws_info_t *ws = &wss->items[i];
        if (focused_ws->has_output &&
            (!ws->has_output || strcmp(ws->output, focused_ws->output) != 0)) {
            continue;
        }
        if (ws->id != focused_ws->id && ws->idx > max_idx) {
            max_idx = ws->idx;
            *bottom_ws_out = ws->id;
            has_bottom = true;
        }
    }
    return has_bottom;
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
    niri_conn_t *c,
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

static void deoverlap_floating_windows_in(
    niri_conn_t *c,
    const win_list_t *wins,
    uint64_t focused_ws_id,
    const id_list_t *target_ids
) {
    dims_t out = niri_query_focused_output_size(c);
    point_list_t peers = {0};

    /* Collect positions of remaining floating peers on the target workspace. */
    for (size_t i = 0; i < wins->len; i++) {
        const win_info_t *w = &wins->items[i];
        if (w->has_ws && w->ws_id == focused_ws_id &&
            is_eligible_float(w) && w->has_pos &&
            !id_list_contains(target_ids, w->id)) {
            (void)point_list_push(&peers, w->pos);
        }
    }

    /* Nudge restored windows away from fixed peers and each other. */
    for (size_t i = 0; i < wins->len; i++) {
        const win_info_t *w = &wins->items[i];
        if (!w->has_ws || w->ws_id != focused_ws_id ||
            !is_eligible_float(w) || !w->has_pos ||
            !id_list_contains(target_ids, w->id)) {
            continue;
        }
        point_t pos = nudge_window_away_from_peers(c, w->id, w->pos, out, &peers);
        (void)point_list_push(&peers, pos);
    }

    point_list_free(&peers);
}

static void deoverlap_floating_windows(
    niri_conn_t *c,
    uint64_t focused_ws_id,
    const id_list_t *target_ids
) {
    win_list_t wins = {0};
    if (!niri_query_windows(c, &wins)) {
        return;
    }
    deoverlap_floating_windows_in(c, &wins, focused_ws_id, target_ids);
    win_list_free(&wins);
}

static void collect_visible_ordinary_floats(
    const win_list_t *wins,
    const id_list_t *excluded_ids,
    uint64_t focused_ws_id,
    id_list_t *out
) {
    for (size_t i = 0; i < wins->len; i++) {
        const win_info_t *w = &wins->items[i];
        if (!is_eligible_float(w) || !w->has_ws || w->ws_id != focused_ws_id) {
            continue;
        }
        if (excluded_ids && id_list_contains(excluded_ids, w->id)) {
            continue;
        }
        (void)id_list_push(out, w->id);
    }
}

static void select_parked_floats_to_restore(
    const parked_list_t *parked,
    const win_list_t *wins,
    const id_list_t *excluded_ids,
    const ws_list_t *wss,
    uint64_t focused_ws_id,
    parked_list_t *live_parked_out,
    id_list_t *to_restore_out
) {
    id_list_t matching = {0};
    id_list_t orphans = {0};
    for (size_t i = 0; i < parked->len; i++) {
        uint64_t eid = parked->items[i].id;
        uint64_t ews = parked->items[i].ws_id;
        const win_info_t *w = win_list_find(wins, eid);
        if (!is_eligible_float(w) ||
            (excluded_ids && id_list_contains(excluded_ids, eid))) {
            continue;
        }
        (void)parked_list_set(live_parked_out, eid, ews);
        if (ews == focused_ws_id) {
            (void)id_list_push(&matching, eid);
        } else if (!ws_list_contains(wss, ews)) {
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

static float_init_t float_for_scratchpad(niri_conn_t *c, uint64_t win_id, id_list_t *floated_ids) {
    if (!niri_move_window_to_floating(c, win_id)) {
        return FLOAT_INIT_ERROR;
    }
    if (!id_list_contains(floated_ids, win_id)) {
        apply_default_float_geometry(c, win_id);
        (void)id_list_push(floated_ids, win_id);
        return FLOAT_INIT_NEW;
    }
    return FLOAT_INIT_REUSED;
}

/* --- Command implementations --- */

static int cmd_float(niri_conn_t *c, const ctl_config_t *cfg) {
    win_info_t fw;
    focused_win_status_t fw_status = niri_query_focused_window(c, &fw);
    if (fw_status == FOCUSED_WIN_ERR || fw_status == FOCUSED_WIN_INVALID) {
        return 1;
    }
    if (fw_status == FOCUSED_WIN_NONE || fw.is_floating) {
        return 0;
    }

    win_list_t wins = {0};
    if (!niri_query_windows(c, &wins)) {
        return 1;
    }
    dims_t out = niri_query_focused_output_size(c);

    point_list_t peers = {0};
    for (size_t i = 0; i < wins.len; i++) {
        const win_info_t *p = &wins.items[i];
        if (p->id == fw.id || !is_eligible_float(p) || !p->has_pos) {
            continue;
        }
        if (fw.has_ws && (!p->has_ws || p->ws_id != fw.ws_id)) {
            continue;
        }
        (void)point_list_push(&peers, p->pos);
    }

    local_state_t st = {0};
    if (cfg->has_state_path) {
        local_state_load(cfg->state_path, &st);
    }
    bool already_floated = id_list_contains(&st.floated_ids, fw.id);

    int rc = 0;
    if (!niri_move_window_to_floating(c, fw.id)) {
        rc = 1;
        goto cleanup;
    }

    if (!fw.is_pip) {
        if (!already_floated) {
            apply_default_float_geometry(c, fw.id);

            point_t pos = {
                .x = out.w * (DEFAULT_FLOAT_POS_PCT.x / 100.0),
                .y = out.h * (DEFAULT_FLOAT_POS_PCT.y / 100.0),
            };
            win_info_t fw_after;
            if (niri_query_focused_window(c, &fw_after) == FOCUSED_WIN_OK && fw_after.has_pos) {
                pos = fw_after.pos;
            }
            (void)nudge_window_away_from_peers(c, fw.id, pos, out, &peers);

            (void)id_list_push(&st.floated_ids, fw.id);
            if (cfg->has_state_path) {
                local_state_save(cfg->state_path, &st, &wins);
            }
        } else {
            win_info_t fw_after;
            if (niri_query_focused_window(c, &fw_after) == FOCUSED_WIN_OK && fw_after.has_pos) {
                (void)nudge_window_away_from_peers(c, fw.id, fw_after.pos, out, &peers);
            }
        }
    }

cleanup:
    local_state_free(&st);
    point_list_free(&peers);
    win_list_free(&wins);
    return rc;
}

static nirius_outcome_t float_hide_via_nirius(
    niri_conn_t *c,
    const ctl_config_t *cfg,
    const desktop_snapshot_t *snap
) {
    if (!cfg->has_nirius_sock) {
        return NIRIUS_FALLBACK;
    }

    id_list_t live_sp = {0};
    if (!sync_live_scratchpad(cfg->nirius_sock, &snap->wins, &live_sp)) {
        return NIRIUS_FALLBACK;
    }

    nirius_outcome_t res = NIRIUS_ERROR;
    id_list_t visible_ordinary = {0};
    collect_visible_ordinary_floats(&snap->wins, &live_sp, snap->focused_ws.id, &visible_ordinary);

    if (visible_ordinary.len > 0) {
        bool focused_was_ordinary =
            snap->fw_status == FOCUSED_WIN_OK && id_list_contains(&visible_ordinary, snap->fw.id);
        if (nirius_float_park(cfg->nirius_sock, snap->focused_ws.id, &visible_ordinary)) {
            res = NIRIUS_HANDLED;
            if (focused_was_ordinary) {
                (void)niri_focus_tiling(c);
            }
        }
    } else if (nirius_float_restore(cfg->nirius_sock, snap->focused_ws.id)) {
        res = NIRIUS_HANDLED;
        win_list_t after_wins = {0};
        if (niri_query_windows(c, &after_wins)) {
            id_list_t restored = {0};
            collect_visible_ordinary_floats(&after_wins, &live_sp, snap->focused_ws.id, &restored);
            if (restored.len > 0) {
                deoverlap_floating_windows_in(c, &after_wins, snap->focused_ws.id, &restored);
            }
            id_list_free(&restored);
            win_list_free(&after_wins);
        }
    }

    id_list_free(&visible_ordinary);
    id_list_free(&live_sp);
    return res;
}

static void float_hide_via_state(
    niri_conn_t *c,
    const ctl_config_t *cfg,
    const desktop_snapshot_t *snap
) {
    if (!cfg->has_state_path) {
        return;
    }

    local_state_t st = {0};
    local_state_load(cfg->state_path, &st);

    id_list_t visible_ordinary = {0};
    collect_visible_ordinary_floats(&snap->wins, &st.hidden_ids, snap->focused_ws.id, &visible_ordinary);

    if (visible_ordinary.len > 0) {
        bool focused_was_ordinary =
            snap->fw_status == FOCUSED_WIN_OK && id_list_contains(&visible_ordinary, snap->fw.id);
        uint64_t bottom_ws_id = 0;
        if (find_bottom_workspace(&snap->wss, &snap->focused_ws, &bottom_ws_id)) {
            for (size_t i = 0; i < visible_ordinary.len; i++) {
                uint64_t wid = visible_ordinary.items[i];
                if (niri_move_window_to_workspace(c, wid, bottom_ws_id, false)) {
                    (void)parked_list_set(&st.parked_floats, wid, snap->focused_ws.id);
                }
            }
            local_state_save(cfg->state_path, &st, &snap->wins);
            if (focused_was_ordinary) {
                (void)niri_focus_tiling(c);
            }
        }
    } else {
        parked_list_t live_parked = {0};
        id_list_t to_restore = {0};
        select_parked_floats_to_restore(
            &st.parked_floats,
            &snap->wins,
            &st.hidden_ids,
            &snap->wss,
            snap->focused_ws.id,
            &live_parked,
            &to_restore
        );
        bool dirty = (live_parked.len != st.parked_floats.len);
        for (size_t i = 0; i < to_restore.len; i++) {
            uint64_t wid = to_restore.items[i];
            bool focus_last = (i + 1 == to_restore.len);
            if (niri_move_window_to_workspace(c, wid, snap->focused_ws.id, focus_last)) {
                parked_list_remove(&live_parked, wid);
                dirty = true;
            }
        }
        if (dirty) {
            parked_list_free(&st.parked_floats);
            st.parked_floats = live_parked;
            local_state_save(cfg->state_path, &st, &snap->wins);
        } else {
            parked_list_free(&live_parked);
        }
        if (to_restore.len > 0) {
            deoverlap_floating_windows(c, snap->focused_ws.id, &to_restore);
        }
        id_list_free(&to_restore);
    }

    id_list_free(&visible_ordinary);
    local_state_free(&st);
}

static int cmd_float_hide(niri_conn_t *c, const ctl_config_t *cfg) {
    desktop_snapshot_t snap;
    if (!desktop_snapshot_load(c, &snap)) {
        return 1;
    }
    int rc = 0;
    if (snap.has_focused_ws) {
        nirius_outcome_t nirius_res = float_hide_via_nirius(c, cfg, &snap);
        if (nirius_res == NIRIUS_ERROR) {
            rc = 1;
        } else if (nirius_res == NIRIUS_FALLBACK) {
            float_hide_via_state(c, cfg, &snap);
        }
    }
    desktop_snapshot_free(&snap);
    return rc;
}

static nirius_outcome_t scratchpad_toggle_via_nirius(
    niri_conn_t *c,
    const ctl_config_t *cfg,
    const desktop_snapshot_t *snap,
    bool *is_floating
) {
    if (!cfg->has_nirius_sock) {
        return NIRIUS_FALLBACK;
    }

    id_list_t live_sp = {0};
    if (!sync_live_scratchpad(cfg->nirius_sock, &snap->wins, &live_sp)) {
        return NIRIUS_FALLBACK;
    }

    nirius_outcome_t res = NIRIUS_ERROR;
    uint64_t win_id = snap->fw.id;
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
            local_state_save(cfg->state_path, &st, &snap->wins);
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
    niri_conn_t *c,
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
    uint64_t win_id = snap->fw.id;
    if (id_list_contains(&st.hidden_ids, win_id)) {
        id_list_remove(&st.hidden_ids, win_id);
        parked_list_remove(&st.parked_floats, win_id);
        local_state_save(cfg->state_path, &st, &snap->wins);
        goto cleanup;
    }

    if (!is_floating && float_for_scratchpad(c, win_id, &st.floated_ids) == FLOAT_INIT_ERROR) {
        rc = 1;
        goto cleanup;
    }

    uint64_t bottom_ws_id = 0;
    if (snap->has_focused_ws &&
        find_bottom_workspace(&snap->wss, &snap->focused_ws, &bottom_ws_id)) {
        if (niri_move_window_to_workspace(c, win_id, bottom_ws_id, false)) {
            (void)id_list_push(&st.hidden_ids, win_id);
            parked_list_remove(&st.parked_floats, win_id);
            local_state_save(cfg->state_path, &st, &snap->wins);
            (void)niri_focus_tiling(c);
        }
    }

cleanup:
    local_state_free(&st);
    return rc;
}

static int cmd_scratchpad_toggle(niri_conn_t *c, const ctl_config_t *cfg) {
    desktop_snapshot_t snap;
    if (!desktop_snapshot_load(c, &snap)) {
        return 1;
    }

    int rc = 0;
    if (snap.fw_status == FOCUSED_WIN_INVALID) {
        rc = 1;
        goto cleanup;
    }
    if (snap.fw_status == FOCUSED_WIN_NONE || snap.fw.is_pip) {
        goto cleanup;
    }

    bool is_floating = snap.fw.is_floating;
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

static nirius_outcome_t scratchpad_hide_via_nirius(
    niri_conn_t *c,
    const ctl_config_t *cfg,
    const desktop_snapshot_t *snap
) {
    if (!cfg->has_nirius_sock) {
        return NIRIUS_FALLBACK;
    }

    id_list_t live_sp = {0};
    if (!sync_live_scratchpad(cfg->nirius_sock, &snap->wins, &live_sp)) {
        return NIRIUS_FALLBACK;
    }

    id_list_t visible_sp = {0};
    for (size_t i = 0; i < live_sp.len; i++) {
        const win_info_t *w = win_list_find(&snap->wins, live_sp.items[i]);
        if (w && w->has_ws && w->ws_id == snap->focused_ws.id) {
            (void)id_list_push(&visible_sp, w->id);
        }
    }
    bool focused_was_sp =
        snap->fw_status == FOCUSED_WIN_OK && id_list_contains(&visible_sp, snap->fw.id);

    nirius_outcome_t res = NIRIUS_ERROR;
    if (visible_sp.len > 0) {
        if (nirius_scratchpad_hide_all(cfg->nirius_sock)) {
            res = NIRIUS_HANDLED;
            if (focused_was_sp) {
                (void)niri_focus_tiling(c);
            }
        }
    } else if (live_sp.len > 0) {
        if (nirius_scratchpad_show_all(cfg->nirius_sock)) {
            res = NIRIUS_HANDLED;
            deoverlap_floating_windows(c, snap->focused_ws.id, &live_sp);
        }
    } else {
        res = NIRIUS_HANDLED;
    }

    id_list_free(&visible_sp);
    id_list_free(&live_sp);
    return res;
}

static void scratchpad_hide_via_state(
    niri_conn_t *c,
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
        const win_info_t *w = win_list_find(&snap->wins, st.hidden_ids.items[i]);
        if (!is_eligible_float(w)) {
            continue;
        }
        (void)id_list_push(&live_sp, w->id);
        if (w->has_ws && w->ws_id == snap->focused_ws.id) {
            (void)id_list_push(&visible_sp, w->id);
        } else {
            (void)id_list_push(&stashed_sp, w->id);
        }
    }
    bool focused_was_sp =
        snap->fw_status == FOCUSED_WIN_OK && id_list_contains(&visible_sp, snap->fw.id);

    bool dirty = (live_sp.len != st.hidden_ids.len);
    bool focus_tiling = false;
    if (visible_sp.len > 0) {
        uint64_t bottom_ws_id = 0;
        if (find_bottom_workspace(&snap->wss, &snap->focused_ws, &bottom_ws_id)) {
            for (size_t i = 0; i < visible_sp.len; i++) {
                (void)niri_move_window_to_workspace(c, visible_sp.items[i], bottom_ws_id, false);
            }
            dirty = true;
            focus_tiling = focused_was_sp;
        }
    } else if (stashed_sp.len > 0) {
        for (size_t i = 0; i < stashed_sp.len; i++) {
            bool focus_last = (i + 1 == stashed_sp.len);
            (void)niri_move_window_to_workspace(c, stashed_sp.items[i], snap->focused_ws.id, focus_last);
        }
        dirty = true;
    }

    if (dirty) {
        id_list_free(&st.hidden_ids);
        st.hidden_ids = live_sp;
        live_sp = (id_list_t){0};
        local_state_save(cfg->state_path, &st, &snap->wins);
    }
    if (focus_tiling) {
        (void)niri_focus_tiling(c);
    } else if (visible_sp.len == 0 && stashed_sp.len > 0) {
        deoverlap_floating_windows(c, snap->focused_ws.id, &st.hidden_ids);
    }

    id_list_free(&visible_sp);
    id_list_free(&stashed_sp);
    id_list_free(&live_sp);
    local_state_free(&st);
}

static int cmd_scratchpad_hide(niri_conn_t *c, const ctl_config_t *cfg) {
    desktop_snapshot_t snap;
    if (!desktop_snapshot_load(c, &snap)) {
        return 1;
    }
    int rc = 0;
    if (snap.has_focused_ws) {
        nirius_outcome_t nirius_res = scratchpad_hide_via_nirius(c, cfg, &snap);
        if (nirius_res == NIRIUS_ERROR) {
            rc = 1;
        } else if (nirius_res == NIRIUS_FALLBACK) {
            scratchpad_hide_via_state(c, cfg, &snap);
        }
    }
    desktop_snapshot_free(&snap);
    return rc;
}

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
    bool has_runtime_dir = runtime_dir && runtime_dir[0] != '\0';
    const char *wayland_display = getenv("WAYLAND_DISPLAY");
    if (!wayland_display || wayland_display[0] == '\0') {
        wayland_display = "unknown";
    }

    const char *nirius_override = getenv("NIRI_FLOAT_CTL_NIRIUS_SOCK");
    if (nirius_override && nirius_override[0] != '\0') {
        int n_nirius = snprintf(cfg->nirius_sock, sizeof(cfg->nirius_sock), "%s", nirius_override);
        cfg->has_nirius_sock = n_nirius > 0 && (size_t)n_nirius < sizeof(cfg->nirius_sock);
    } else if (has_runtime_dir) {
        int n_nirius = snprintf(
            cfg->nirius_sock,
            sizeof(cfg->nirius_sock),
            "%s/nirius-%s.sock",
            runtime_dir,
            wayland_display
        );
        cfg->has_nirius_sock = n_nirius > 0 && (size_t)n_nirius < sizeof(cfg->nirius_sock);
    }

    const char *state_override = getenv("NIRI_FLOAT_CTL_STATE");
    if (state_override && state_override[0] != '\0') {
        int n_state = snprintf(cfg->state_path, sizeof(cfg->state_path), "%s", state_override);
        cfg->has_state_path = n_state > 0 && (size_t)n_state < sizeof(cfg->state_path);
    } else if (has_runtime_dir) {
        int n_state = snprintf(
            cfg->state_path,
            sizeof(cfg->state_path),
            "%s/niri-float-ctl-state.json",
            runtime_dir
        );
        cfg->has_state_path = n_state > 0 && (size_t)n_state < sizeof(cfg->state_path);
    }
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

    niri_conn_t conn;
    if (!niri_connect(cfg.niri_sock, &conn)) {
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
    niri_close(&conn);
    return rc;
}
