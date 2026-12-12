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
#include <sys/un.h>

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
    const win_info_t *fw;
    const ws_info_t *focused_ws;
} desktop_snapshot_t;

/* --- Snapshot, geometry & shared domain rules --- */

static const dims_t DEFAULT_FLOAT_SIZE_PCT = {.w = 60.0, .h = 70.0};
static const point_t DEFAULT_FLOAT_POS_PCT = {.x = 20.0, .y = 15.0};

static bool is_eligible_float(const win_info_t *w) {
    return w != NULL && w->is_floating && !w->is_pip;
}

static void desktop_snapshot_free(desktop_snapshot_t *snap) {
    win_list_free(&snap->wins);
    ws_list_free(&snap->wss);
    memset(snap, 0, sizeof(*snap));
}

static bool desktop_snapshot_load(niri_conn_t *c, desktop_snapshot_t *snap) {
    for (int attempt = 0; attempt < 3; attempt++) {
        if (!niri_query_windows(c, &snap->wins) || !niri_query_workspaces(c, &snap->wss)) {
            return false;
        }
        for (size_t i = 0; i < snap->wins.len; i++) {
            if (snap->wins.items[i].is_focused) {
                snap->fw = &snap->wins.items[i];
                break;
            }
        }
        for (size_t i = 0; i < snap->wss.len; i++) {
            if (snap->wss.items[i].is_focused) {
                snap->focused_ws = &snap->wss.items[i];
                break;
            }
        }
        const ws_info_t *ws = snap->focused_ws;
        const win_info_t *fw = snap->fw;
        if (!fw || (ws && fw->has_ws && fw->ws_id == ws->id &&
                    (!ws->has_active_window || ws->active_window_id == fw->id))) {
            return true;
        }
        desktop_snapshot_free(snap);
    }
    fprintf(stderr, "niri-float-ctl: window and workspace focus disagree\n");
    return false;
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

    /* Pass 3: bounded integer grid sweep within clamped bounds */
    static const int MAX_GRID_STEPS = 64;
    int steps_x = (int)floor((2.0 * lim_x + 0.5) / STEP);
    int steps_y = (int)floor((2.0 * lim_y + 0.5) / STEP);
    if (steps_x > MAX_GRID_STEPS) {
        steps_x = MAX_GRID_STEPS;
    }
    if (steps_y > MAX_GRID_STEPS) {
        steps_y = MAX_GRID_STEPS;
    }
    for (int iy = 0; iy <= steps_y; iy++) {
        double dy = -lim_y + (double)iy * STEP;
        for (int ix = 0; ix <= steps_x; ix++) {
            double dx = -lim_x + (double)ix * STEP;
            if (!has_peer_collision((point_t){base.x + dx, base.y + dy}, peers)) {
                return (point_t){dx, dy};
            }
        }
    }

    double fb = (double)((peers->len % 5u) * 24u);
    return (point_t){fmin(fb, lim_x), fmin(fb, lim_y)};
}

static bool nudge_window_away_from_peers(
    niri_conn_t *c,
    uint64_t win_id,
    point_t *pos,
    dims_t out,
    const point_list_t *peers
) {
    point_t delta = choose_cascade_offset(*pos, out, peers);
    if (fabs(delta.x) <= 0.5 && fabs(delta.y) <= 0.5) {
        return true;
    }
    if (!niri_adjust_floating_pos(c, win_id, delta)) {
        return false;
    }
    pos->x += delta.x;
    pos->y += delta.y;
    return true;
}

static bool deoverlap_floating_windows_in(
    niri_conn_t *c,
    const win_list_t *wins,
    uint64_t focused_ws_id,
    const id_list_t *target_ids
) {
    dims_t out;
    if (!niri_query_focused_output_size(c, &out)) {
        return false;
    }
    point_list_t peers = {0};
    bool ok = false;

    /* Collect positions of remaining floating peers on the target workspace. */
    for (size_t i = 0; i < wins->len; i++) {
        const win_info_t *w = &wins->items[i];
        if (w->has_ws && w->ws_id == focused_ws_id &&
            is_eligible_float(w) && w->has_pos &&
            !id_list_contains(target_ids, w->id) && !point_list_push(&peers, w->pos)) {
            goto cleanup;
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
        point_t pos = w->pos;
        if (!nudge_window_away_from_peers(c, w->id, &pos, out, &peers) ||
            !point_list_push(&peers, pos)) {
            goto cleanup;
        }
    }
    ok = true;

cleanup:
    point_list_free(&peers);
    return ok;
}

static bool deoverlap_floating_windows(
    niri_conn_t *c,
    uint64_t focused_ws_id,
    const id_list_t *target_ids
) {
    win_list_t wins = {0};
    bool ok = niri_query_windows(c, &wins) &&
        deoverlap_floating_windows_in(c, &wins, focused_ws_id, target_ids);
    win_list_free(&wins);
    return ok;
}

static bool collect_visible_ordinary_floats(
    const win_list_t *wins,
    const id_list_t *scratchpad,
    uint64_t ws_id,
    id_list_t *out
) {
    for (size_t i = 0; i < wins->len; i++) {
        const win_info_t *w = &wins->items[i];
        if (is_eligible_float(w) && w->has_ws && w->ws_id == ws_id &&
            !id_list_contains(scratchpad, w->id) && !id_list_push(out, w->id)) {
            return false;
        }
    }
    return true;
}

/* --- Command implementations --- */

static bool float_window(
    niri_conn_t *c,
    const ctl_config_t *cfg,
    local_state_t *st,
    uint64_t id
) {
    bool first = !id_list_contains(&st->floated_ids, id);
    if (first && !id_list_push(&st->floated_ids, id)) {
        return false;
    }
    if (!niri_move_window_to_floating(c, id)) {
        return false;
    }
    if (!first) {
        return true;
    }
    return niri_set_float_geometry_pct(c, id, DEFAULT_FLOAT_SIZE_PCT, DEFAULT_FLOAT_POS_PCT) &&
        (!cfg->has_state_path || local_state_save(cfg->state_path, st));
}

static bool cmd_float(
    niri_conn_t *c,
    const ctl_config_t *cfg,
    const desktop_snapshot_t *snap,
    local_state_t *st
) {
    const win_info_t *fw = snap->fw;
    if (!fw || fw->is_floating) {
        return true;
    }
    if (fw->is_pip) {
        return niri_move_window_to_floating(c, fw->id);
    }
    dims_t out;
    if (!niri_query_focused_output_size(c, &out)) {
        return false;
    }
    point_list_t peers = {0};
    bool ok = false;
    for (size_t i = 0; i < snap->wins.len; i++) {
        const win_info_t *p = &snap->wins.items[i];
        if (is_eligible_float(p) && p->has_pos && p->has_ws && p->ws_id == fw->ws_id &&
            !point_list_push(&peers, p->pos)) {
            goto cleanup;
        }
    }
    bool first = !id_list_contains(&st->floated_ids, fw->id);
    if (!float_window(c, cfg, st, fw->id)) {
        goto cleanup;
    }
    win_info_t after;
    focused_win_status_t status = niri_query_focused_window(c, &after);
    if (status == FOCUSED_WIN_ERR || status == FOCUSED_WIN_INVALID) {
        goto cleanup;
    }
    if (status == FOCUSED_WIN_OK && after.id == fw->id && after.has_pos) {
        ok = nudge_window_away_from_peers(c, fw->id, &after.pos, out, &peers);
    } else if (first) {
        point_t pos = {
            .x = out.w * (DEFAULT_FLOAT_POS_PCT.x / 100.0),
            .y = out.h * (DEFAULT_FLOAT_POS_PCT.y / 100.0),
        };
        ok = nudge_window_away_from_peers(c, fw->id, &pos, out, &peers);
    } else {
        ok = true;
    }

cleanup:
    point_list_free(&peers);
    return ok;
}

static uint64_t parked_home(const parked_list_t *parked, uint64_t id) {
    for (size_t i = 0; i < parked->len; i++) {
        if (parked->items[i].id == id) {
            return parked->items[i].ws_id;
        }
    }
    return 0;
}

/* Reserve one recovery record before each move. A lost reply is ambiguous:
 * only an explicit compositor rejection allows undoing the reservation. */
static bool stash_window(
    niri_conn_t *c,
    const char *path,
    local_state_t *st,
    uint64_t id,
    uint64_t bottom,
    uint64_t home,
    bool scratchpad
) {
    uint64_t previous = parked_home(&st->parked_floats, id);
    if (scratchpad) {
        if (!id_list_push(&st->hidden_ids, id)) {
            return false;
        }
        parked_list_remove(&st->parked_floats, id);
    } else if (!parked_list_set(&st->parked_floats, id, home)) {
        return false;
    }
    if (!local_state_save(path, st)) {
        return false;
    }
    move_result_t result = niri_move_window_to_workspace(c, id, bottom, false);
    if (result == MOVE_REJECTED) {
        id_list_remove(&st->hidden_ids, id);
        parked_list_remove(&st->parked_floats, id);
        if ((previous && !parked_list_set(&st->parked_floats, id, previous)) ||
            !local_state_save(path, st)) {
            fprintf(stderr, "niri-float-ctl: failed to roll back recovery record\n");
        }
    }
    return result == MOVE_HANDLED;
}

static bool restore_local_floats(
    niri_conn_t *c,
    const char *path,
    const desktop_snapshot_t *snap,
    local_state_t *st
) {
    uint64_t ws_id = snap->focused_ws->id;
    parked_list_t *parked = &st->parked_floats;
    id_list_t targets = {0};
    bool ok = false;
    bool matching = false;
    for (size_t i = 0; i < parked->len; i++) {
        if (parked->items[i].ws_id == ws_id) {
            matching = true;
            break;
        }
    }
    for (size_t i = 0; i < parked->len; i++) {
        parked_entry_t entry = parked->items[i];
        bool restore = matching ? entry.ws_id == ws_id : !ws_list_contains(&snap->wss, entry.ws_id);
        if (restore && !id_list_push(&targets, entry.id)) {
            goto cleanup;
        }
    }
    for (size_t i = 0; i < targets.len; i++) {
        uint64_t id = targets.items[i];
        if (niri_move_window_to_workspace(c, id, ws_id, i + 1 == targets.len) != MOVE_HANDLED) {
            goto cleanup;
        }
        parked_list_remove(parked, id);
        if (!local_state_save(path, st)) {
            goto cleanup;
        }
    }
    ok = !targets.len || deoverlap_floating_windows(c, ws_id, &targets);

cleanup:
    id_list_free(&targets);
    return ok;
}

static bool cmd_float_hide(
    niri_conn_t *c,
    const ctl_config_t *cfg,
    const desktop_snapshot_t *snap,
    local_state_t *st,
    const id_list_t *scratchpad
) {
    uint64_t ws_id = snap->focused_ws->id;
    id_list_t visible = {0};
    bool ok = collect_visible_ordinary_floats(&snap->wins, scratchpad, ws_id, &visible);
    if (!ok) {
        goto cleanup;
    }
    if (visible.len) {
        if (st->nirius_owned) {
            ok = nirius_float_park(cfg->nirius_sock, ws_id, &visible);
        } else {
            uint64_t bottom;
            if (!find_bottom_workspace(&snap->wss, snap->focused_ws, &bottom)) {
                goto cleanup;
            }
            for (size_t i = 0; i < visible.len; i++) {
                if (!stash_window(c, cfg->state_path, st, visible.items[i], bottom, ws_id, false)) {
                    ok = false;
                    goto cleanup;
                }
            }
        }
        if (ok && snap->fw && id_list_contains(&visible, snap->fw->id)) {
            ok = niri_focus_tiling(c);
        }
    } else if (!st->nirius_owned) {
        ok = restore_local_floats(c, cfg->state_path, snap, st);
    } else {
        win_list_t after = {0};
        ok = nirius_float_restore(cfg->nirius_sock, ws_id) &&
            niri_query_windows(c, &after) &&
            collect_visible_ordinary_floats(&after, scratchpad, ws_id, &visible);
        if (ok && visible.len) {
            ok = deoverlap_floating_windows_in(c, &after, ws_id, &visible);
        }
        win_list_free(&after);
    }

cleanup:
    id_list_free(&visible);
    return ok;
}

static bool cmd_scratchpad_toggle(
    niri_conn_t *c,
    const ctl_config_t *cfg,
    const desktop_snapshot_t *snap,
    local_state_t *st,
    const id_list_t *scratchpad
) {
    uint64_t id = snap->fw->id;
    if (id_list_contains(scratchpad, id)) {
        if (st->nirius_owned) {
            return nirius_toggle_id(cfg->nirius_sock, id, true);
        }
        id_list_remove(&st->hidden_ids, id);
        return local_state_save(cfg->state_path, st);
    }

    if (!snap->fw->is_floating && !float_window(c, cfg, st, id)) {
        return false;
    }
    if (st->nirius_owned) {
        return nirius_toggle_id(cfg->nirius_sock, id, false) && niri_focus_tiling(c);
    }
    uint64_t bottom;
    if (!find_bottom_workspace(&snap->wss, snap->focused_ws, &bottom)) {
        return true;
    }
    return stash_window(c, cfg->state_path, st, id, bottom, snap->focused_ws->id, true) &&
        niri_focus_tiling(c);
}

static bool cmd_scratchpad_hide(
    niri_conn_t *c,
    const ctl_config_t *cfg,
    const desktop_snapshot_t *snap,
    const local_state_t *st,
    const id_list_t *scratchpad
) {
    if (!scratchpad->len) {
        return true;
    }
    uint64_t ws_id = snap->focused_ws->id;
    id_list_t visible = {0};
    bool ok = true;
    for (size_t i = 0; i < scratchpad->len; i++) {
        const win_info_t *w = win_list_find(&snap->wins, scratchpad->items[i]);
        if (w && w->has_ws && w->ws_id == ws_id && !id_list_push(&visible, w->id)) {
            ok = false;
            goto cleanup;
        }
    }

    if (st->nirius_owned) {
        ok = visible.len ? nirius_scratchpad_hide_all(cfg->nirius_sock)
                         : nirius_scratchpad_show_all(cfg->nirius_sock);
    } else {
        uint64_t destination = ws_id;
        if (visible.len && !find_bottom_workspace(&snap->wss, snap->focused_ws, &destination)) {
            goto cleanup;
        }
        /* Membership is already durable and survives both hide and show. */
        const id_list_t *targets = visible.len ? &visible : scratchpad;
        for (size_t i = 0; i < targets->len; i++) {
            bool focus = !visible.len && i + 1 == targets->len;
            if (niri_move_window_to_workspace(c, targets->items[i], destination, focus) != MOVE_HANDLED) {
                ok = false;
                goto cleanup;
            }
        }
    }
    if (ok && !visible.len) {
        ok = deoverlap_floating_windows(c, ws_id, scratchpad);
    } else if (ok && snap->fw && id_list_contains(&visible, snap->fw->id)) {
        ok = niri_focus_tiling(c);
    }

cleanup:
    id_list_free(&visible);
    return ok;
}

/* Only a complete desktop snapshot can retire stale recovery records. */
static bool prune_local_state(local_state_t *st, const win_list_t *wins) {
    bool changed = false;
    for (size_t i = st->floated_ids.len; i > 0; i--) {
        uint64_t id = st->floated_ids.items[i - 1];
        if (!win_list_find(wins, id)) {
            id_list_remove(&st->floated_ids, id);
            changed = true;
        }
    }
    for (size_t i = st->hidden_ids.len; i > 0; i--) {
        uint64_t id = st->hidden_ids.items[i - 1];
        if (!is_eligible_float(win_list_find(wins, id))) {
            id_list_remove(&st->hidden_ids, id);
            changed = true;
        }
    }
    for (size_t i = st->parked_floats.len; i > 0; i--) {
        uint64_t id = st->parked_floats.items[i - 1].id;
        if (!is_eligible_float(win_list_find(wins, id)) || id_list_contains(&st->hidden_ids, id)) {
            parked_list_remove(&st->parked_floats, id);
            changed = true;
        }
    }
    return changed;
}

static bool run_command(
    ctl_command_t cmd,
    niri_conn_t *c,
    const ctl_config_t *cfg,
    const desktop_snapshot_t *snap,
    local_state_t *st
) {
    if (cmd == CMD_FLOAT) {
        prune_local_state(st, &snap->wins);
        return cmd_float(c, cfg, snap, st);
    }
    if (!snap->focused_ws ||
        (cmd == CMD_SCRATCHPAD_TOGGLE && (!snap->fw || snap->fw->is_pip))) {
        return true;
    }

    bool ok = false;
    bool dirty = prune_local_state(st, &snap->wins);
    id_list_t daemon_ids = {0};
    if (st->hidden_ids.len || st->parked_floats.len) {
        /* An arriving daemon has no knowledge of local windows. */
        st->nirius_owned = false;
    } else {
        nirius_status_t status = cfg->has_nirius_sock
            ? nirius_list_scratchpad(cfg->nirius_sock, &daemon_ids) : NIRIUS_UNAVAILABLE;
        if (status == NIRIUS_ERR) {
            goto cleanup;
        }
        if (status == NIRIUS_UNAVAILABLE && st->nirius_owned) {
            fprintf(stderr, "niri-float-ctl: nirius is unavailable; cannot recover daemon-owned windows\n");
            goto cleanup;
        }
        if (status == NIRIUS_OK && !st->nirius_owned) {
            st->nirius_owned = true;
            dirty = true;
        }
    }
    if (!st->nirius_owned && !cfg->has_state_path) {
        fprintf(stderr, "niri-float-ctl: nirius is unavailable and no local state path is configured\n");
        goto cleanup;
    }
    if (dirty && cfg->has_state_path && !local_state_save(cfg->state_path, st)) {
        goto cleanup;
    }

    for (size_t i = daemon_ids.len; i > 0; i--) {
        uint64_t id = daemon_ids.items[i - 1];
        if (!is_eligible_float(win_list_find(&snap->wins, id))) {
            if (!nirius_scratchpad_remove(cfg->nirius_sock, id)) {
                goto cleanup;
            }
            id_list_remove(&daemon_ids, id);
        }
    }
    const id_list_t *scratchpad = st->nirius_owned ? &daemon_ids : &st->hidden_ids;
    switch (cmd) {
        case CMD_FLOAT_HIDE:
            ok = cmd_float_hide(c, cfg, snap, st, scratchpad);
            break;
        case CMD_SCRATCHPAD_TOGGLE:
            ok = cmd_scratchpad_toggle(c, cfg, snap, st, scratchpad);
            break;
        case CMD_SCRATCHPAD_HIDE:
            ok = cmd_scratchpad_hide(c, cfg, snap, st, scratchpad);
            break;
        case CMD_FLOAT:
            break;
    }
cleanup:
    id_list_free(&daemon_ids);
    return ok;
}

/* --- Startup configuration & dispatch --- */

static void print_usage(FILE *stream) {
    fprintf(stream, "Usage: niri-float-ctl [--state PATH] <float | float-hide | scratchpad-toggle | scratchpad-hide>\n");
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

static bool load_config(ctl_config_t *cfg, const char *state_path) {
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

    const size_t max_sun_path = sizeof(((struct sockaddr_un *)0)->sun_path);
    const char *nirius_override = getenv("NIRI_FLOAT_CTL_NIRIUS_SOCK");
    if (nirius_override && nirius_override[0] != '\0') {
        size_t len = strlen(nirius_override);
        if (len >= max_sun_path || len >= sizeof(cfg->nirius_sock)) {
            fprintf(
                stderr,
                "niri-float-ctl: NIRI_FLOAT_CTL_NIRIUS_SOCK exceeds UNIX socket path limit (%zu bytes)\n",
                max_sun_path - 1
            );
            return false;
        }
        memcpy(cfg->nirius_sock, nirius_override, len + 1);
        cfg->has_nirius_sock = true;
    } else if (has_runtime_dir) {
        int n_nirius = snprintf(
            cfg->nirius_sock,
            sizeof(cfg->nirius_sock),
            "%s/nirius-%s.sock",
            runtime_dir,
            wayland_display
        );
        cfg->has_nirius_sock =
            n_nirius > 0 && (size_t)n_nirius < sizeof(cfg->nirius_sock) && (size_t)n_nirius < max_sun_path;
    }

    const char *state_override = state_path ? state_path : getenv("NIRI_FLOAT_CTL_STATE");
    if (state_override && state_override[0] != '\0') {
        size_t len = strlen(state_override);
        if (len >= sizeof(cfg->state_path)) {
            fprintf(stderr, "niri-float-ctl: NIRI_FLOAT_CTL_STATE exceeds PATH_MAX\n");
            return false;
        }
        memcpy(cfg->state_path, state_override, len + 1);
        cfg->has_state_path = true;
    } else if (has_runtime_dir) {
        // Hex encodes the full socket path without path separators or basename collisions.
        static const char hex[] = "0123456789abcdef";
        char session[2 * sizeof(((struct sockaddr_un *)0)->sun_path) + 1];
        size_t len = strlen(niri_sock);
        if (len >= max_sun_path) {
            fprintf(stderr, "niri-float-ctl: NIRI_SOCKET exceeds UNIX socket path limit\n");
            return false;
        }
        for (size_t i = 0; i < len; i++) {
            unsigned char byte = (unsigned char)niri_sock[i];
            session[2 * i] = hex[byte >> 4];
            session[2 * i + 1] = hex[byte & 15];
        }
        session[2 * len] = '\0';
        int n = snprintf(cfg->state_path, sizeof(cfg->state_path),
                         "%s/niri-float-ctl-%s.json", runtime_dir, session);
        if (n <= 0 || (size_t)n >= sizeof(cfg->state_path)) {
            fprintf(stderr, "niri-float-ctl: state path exceeds PATH_MAX\n");
            return false;
        }
        cfg->has_state_path = true;
    }
    return true;
}

int main(int argc, char **argv) {
    const char *state_path = NULL;
    const char *command = NULL;
    if (argc == 2) {
        command = argv[1];
    } else if (argc == 4 && strcmp(argv[1], "--state") == 0) {
        state_path = argv[2];
        command = argv[3];
    } else if (argc == 4 && strcmp(argv[2], "--state") == 0) {
        state_path = argv[3];
        command = argv[1];
    }
    if (!command || (state_path && !*state_path)) {
        print_usage(stderr);
        return 2;
    }
    if (strcmp(command, "--help") == 0 || strcmp(command, "-h") == 0) {
        print_usage(stdout);
        return 0;
    }
    ctl_command_t cmd;
    if (!parse_command(command, &cmd)) {
        fprintf(stderr, "niri-float-ctl: unknown command: %s\n", command);
        print_usage(stderr);
        return 2;
    }

    ctl_config_t cfg;
    if (!load_config(&cfg, state_path)) {
        return 1;
    }

    int rc = 1;
    int lock_fd = -1;
    local_state_t state = {0};
    desktop_snapshot_t snap = {0};
    niri_conn_t conn = {.fd = -1};
    if (cfg.has_state_path) {
        lock_fd = local_state_lock(cfg.state_path);
        if (lock_fd < 0 || local_state_load(cfg.state_path, &state) == STATE_LOAD_ERR) {
            goto cleanup;
        }
    }
    if (!niri_connect(cfg.niri_sock, &conn)) {
        fprintf(stderr, "niri-float-ctl: failed to connect to NIRI_SOCKET (%s)\n", cfg.niri_sock);
        goto cleanup;
    }
    if (desktop_snapshot_load(&conn, &snap) && run_command(cmd, &conn, &cfg, &snap, &state)) {
        rc = 0;
    }

cleanup:
    niri_close(&conn);
    desktop_snapshot_free(&snap);
    local_state_free(&state);
    local_state_unlock(lock_fd);
    return rc;
}
