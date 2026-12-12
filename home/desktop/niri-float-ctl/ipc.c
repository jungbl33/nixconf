#define _POSIX_C_SOURCE 200809L

#include "ipc.h"

#include <errno.h>
#include <jansson.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <sys/un.h>
#include <unistd.h>

static const char *const MATCH_OPTS_JSON =
    "{\"app_id\":null,\"title\":null,\"pid\":null,\"focused_workspace\":false,"
    "\"active_workspace\":false,\"workspace_id\":null,\"workspace_index\":null,"
    "\"workspace_name\":null,\"urgent\":false,\"floating\":false,"
    "\"tiled\":false,\"marked\":null,\"scratchpad\":false}";

/* --- Domain containers --- */

void id_list_free(id_list_t *list) {
    free(list->items);
    list->items = NULL;
    list->len = 0;
    list->cap = 0;
}

bool id_list_contains(const id_list_t *list, uint64_t id) {
    for (size_t i = 0; i < list->len; i++) {
        if (list->items[i] == id) {
            return true;
        }
    }
    return false;
}

bool id_list_push(id_list_t *list, uint64_t id) {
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

void id_list_remove(id_list_t *list, uint64_t id) {
    for (size_t i = 0; i < list->len; i++) {
        if (list->items[i] == id) {
            if (i + 1 < list->len) {
                memmove(&list->items[i], &list->items[i + 1], (list->len - i - 1) * sizeof(list->items[0]));
            }
            list->len--;
            return;
        }
    }
}

void win_list_free(win_list_t *list) {
    free(list->items);
    list->items = NULL;
    list->len = 0;
    list->cap = 0;
}

static bool win_list_push(win_list_t *list, win_info_t win) {
    if (list->len == list->cap) {
        size_t next_cap = list->cap ? list->cap * 2 : 16;
        win_info_t *next = realloc(list->items, next_cap * sizeof(win_info_t));
        if (!next) {
            return false;
        }
        list->items = next;
        list->cap = next_cap;
    }
    list->items[list->len++] = win;
    return true;
}

const win_info_t *win_list_find(const win_list_t *list, uint64_t id) {
    for (size_t i = 0; i < list->len; i++) {
        if (list->items[i].id == id) {
            return &list->items[i];
        }
    }
    return NULL;
}

void ws_list_free(ws_list_t *list) {
    free(list->items);
    list->items = NULL;
    list->len = 0;
    list->cap = 0;
}

static bool ws_list_push(ws_list_t *list, ws_info_t ws) {
    if (list->len == list->cap) {
        size_t next_cap = list->cap ? list->cap * 2 : 16;
        ws_info_t *next = realloc(list->items, next_cap * sizeof(ws_info_t));
        if (!next) {
            return false;
        }
        list->items = next;
        list->cap = next_cap;
    }
    list->items[list->len++] = ws;
    return true;
}

bool ws_list_contains(const ws_list_t *list, uint64_t id) {
    for (size_t i = 0; i < list->len; i++) {
        if (list->items[i].id == id) {
            return true;
        }
    }
    return false;
}

/* --- Low-level UNIX socket framing --- */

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
        int saved_errno = errno;
        close(fd);
        errno = saved_errno;
        return -1;
    }
    return fd;
}

static bool write_all(int fd, const char *buf, size_t len) {
    size_t sent = 0;
    while (sent < len) {
        ssize_t n = send(fd, buf + sent, len - sent, MSG_NOSIGNAL);
        if (n < 0) {
            if (errno == EINTR) {
                continue;
            }
            return false;
        }
        if (n == 0) {
            return false;
        }
        sent += (size_t)n;
    }
    return true;
}

static char *conn_read_line(niri_conn_t *c) {
    static const size_t MAX_LINE = 16u * 1024u * 1024u;
    for (;;) {
        void *nl = c->len > 0 ? memchr(c->buf, '\n', c->len) : NULL;
        if (nl) {
            size_t line_len = (size_t)((char *)nl - c->buf);
            if (memchr(c->buf, '\0', line_len)) {
                errno = EPROTO;
                return NULL;
            }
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
            errno = EMSGSIZE;
            return NULL;
        }
        if (c->cap < MAX_LINE && c->cap - c->len < 4096) {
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
            errno = EPIPE;
            return NULL;
        }
        c->len += (size_t)n;
    }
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
                errno = EMSGSIZE;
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
        if (memchr(buf + len, '\0', (size_t)n)) {
            free(buf);
            errno = EPROTO;
            return NULL;
        }
        len += (size_t)n;
    }
    buf[len] = '\0';
    return buf;
}

/* --- Niri JSON wire parsing & actions --- */

static bool ends_with(const char *s, const char *suffix) {
    if (!s || !suffix) {
        return false;
    }
    size_t slen = strlen(s);
    size_t suflen = strlen(suffix);
    return slen >= suflen && strcmp(s + slen - suflen, suffix) == 0;
}

static bool wire_window_is_pip(json_t *win) {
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

static bool parse_id(json_t *value, uint64_t *id) {
    if (!json_is_integer(value) || json_integer_value(value) <= 0) {
        return false;
    }
    *id = (uint64_t)json_integer_value(value);
    return true;
}

static bool parse_window(json_t *win, win_info_t *out) {
    memset(out, 0, sizeof(*out));
    json_t *ws = json_object_get(win, "workspace_id");
    json_t *floating = json_object_get(win, "is_floating");
    json_t *focused = json_object_get(win, "is_focused");
    json_t *app_id = json_object_get(win, "app_id");
    json_t *title = json_object_get(win, "title");
    if (!parse_id(json_object_get(win, "id"), &out->id) ||
        (!json_is_null(ws) && !parse_id(ws, &out->ws_id)) ||
        !json_is_boolean(floating) || !json_is_boolean(focused) ||
        (!json_is_null(app_id) && !json_is_string(app_id)) ||
        (!json_is_null(title) && !json_is_string(title))) {
        return false;
    }
    out->has_ws = !json_is_null(ws);
    out->is_floating = json_is_true(floating);
    out->is_focused = json_is_true(focused);
    out->is_pip = wire_window_is_pip(win);

    json_t *layout = json_object_get(win, "layout");
    if (!json_is_object(layout)) {
        return false;
    }
    json_t *pos = json_object_get(layout, "tile_pos_in_workspace_view");
    if (!json_is_null(pos)) {
        if (json_array_size(pos) != 2 || !json_is_number(json_array_get(pos, 0)) ||
            !json_is_number(json_array_get(pos, 1))) {
            return false;
        }
        out->has_pos = true;
        out->pos.x = json_number_value(json_array_get(pos, 0));
        out->pos.y = json_number_value(json_array_get(pos, 1));
    }
    return true;
}

static bool parse_workspace(json_t *ws, ws_info_t *out) {
    memset(out, 0, sizeof(*out));
    json_t *idx = json_object_get(ws, "idx");
    json_t *focused = json_object_get(ws, "is_focused");
    json_t *active = json_object_get(ws, "active_window_id");
    json_t *output = json_object_get(ws, "output");
    if (!parse_id(json_object_get(ws, "id"), &out->id) ||
        !json_is_integer(idx) || json_integer_value(idx) < 1 || json_integer_value(idx) > UINT8_MAX ||
        !json_is_boolean(focused) ||
        (active && !json_is_null(active) && !parse_id(active, &out->active_window_id)) ||
        (!json_is_null(output) && (!json_is_string(output) || json_string_length(output) == 0 ||
                                   json_string_length(output) >= sizeof(out->output)))) {
        return false;
    }
    out->idx = (int64_t)json_integer_value(idx);
    out->is_focused = json_is_true(focused);
    out->has_active_window = active && !json_is_null(active);
    if (json_is_string(output)) {
        strcpy(out->output, json_string_value(output));
        out->has_output = true;
    }
    return true;
}

static json_t *niri_request(niri_conn_t *c, const char *json_payload, bool *rejected) {
    if (c->fd < 0) {
        return NULL;
    }
    size_t plen = strlen(json_payload);
    char *wire = malloc(plen + 2);
    if (!wire) {
        return NULL;
    }
    memcpy(wire, json_payload, plen);
    wire[plen] = '\n';
    wire[plen + 1] = '\0';
    bool ok = write_all(c->fd, wire, plen + 1);
    int saved_errno = errno;
    free(wire);
    if (!ok) {
        fprintf(stderr, "niri-float-ctl: niri IPC write failed: %s\n", strerror(saved_errno));
        niri_close(c);
        return NULL;
    }

    char *line = conn_read_line(c);
    if (!line) {
        saved_errno = errno;
        fprintf(stderr, "niri-float-ctl: niri IPC read failed: %s\n", strerror(saved_errno));
        niri_close(c);
        return NULL;
    }
    json_error_t jerr;
    json_t *root = json_loads(line, JSON_REJECT_DUPLICATES, &jerr);
    free(line);
    if (!root) {
        fprintf(stderr, "niri-float-ctl: invalid niri IPC JSON: %s\n", jerr.text);
        return NULL;
    }
    json_t *ok_val = json_object_get(root, "Ok");
    if (json_object_size(root) != 1 || !ok_val) {
        json_t *err_val = json_object_get(root, "Err");
        if (json_object_size(root) == 1 && json_is_string(err_val)) {
            if (rejected) {
                *rejected = true;
            }
            fprintf(stderr, "niri-float-ctl: niri IPC error: %s\n", json_string_value(err_val));
        } else {
            fprintf(stderr, "niri-float-ctl: niri IPC returned an error response\n");
        }
        json_decref(root);
        return NULL;
    }
    json_incref(ok_val);
    json_decref(root);
    return ok_val;
}

static move_result_t niri_action(niri_conn_t *c, const char *json_payload) {
    bool rejected = false;
    json_t *res = niri_request(c, json_payload, &rejected);
    if (!res) {
        return rejected ? MOVE_REJECTED : MOVE_UNKNOWN;
    }
    bool handled = json_is_string(res) && strcmp(json_string_value(res), "Handled") == 0;
    json_decref(res);
    if (!handled) {
        fprintf(stderr, "niri-float-ctl: expected Handled for niri action\n");
        return MOVE_UNKNOWN;
    }
    return MOVE_HANDLED;
}

static json_t *niri_query(niri_conn_t *c, const char *request, const char *variant) {
    json_t *res = niri_request(c, request, NULL);
    if (!res) {
        return NULL;
    }
    json_t *value = json_object_get(res, variant);
    if (json_object_size(res) != 1 || !value) {
        fprintf(stderr, "niri-float-ctl: invalid %s payload\n", variant);
        json_decref(res);
        return NULL;
    }
    json_incref(value);
    json_decref(res);
    return value;
}

bool niri_connect(const char *sock_path, niri_conn_t *out) {
    memset(out, 0, sizeof(*out));
    out->fd = connect_unix_socket(sock_path, 2);
    return out->fd >= 0;
}

void niri_close(niri_conn_t *c) {
    if (c->fd >= 0) {
        close(c->fd);
        c->fd = -1;
    }
    free(c->buf);
    c->buf = NULL;
    c->len = 0;
    c->cap = 0;
}

focused_win_status_t niri_query_focused_window(niri_conn_t *c, win_info_t *out) {
    memset(out, 0, sizeof(*out));
    json_t *fw = niri_query(c, "\"FocusedWindow\"", "FocusedWindow");
    if (!fw) {
        return FOCUSED_WIN_ERR;
    }
    focused_win_status_t status;
    if (json_is_null(fw)) {
        status = FOCUSED_WIN_NONE;
    } else if (!json_is_object(fw) || !parse_window(fw, out)) {
        fprintf(stderr, "niri-float-ctl: invalid FocusedWindow payload\n");
        status = FOCUSED_WIN_INVALID;
    } else {
        status = FOCUSED_WIN_OK;
    }
    json_decref(fw);
    return status;
}

bool niri_query_windows(niri_conn_t *c, win_list_t *out) {
    json_t *arr = niri_query(c, "\"Windows\"", "Windows");
    if (!arr) {
        return false;
    }
    win_list_t parsed = {0};
    bool has_focus = false;
    if (!json_is_array(arr)) {
        goto invalid;
    }
    size_t idx;
    json_t *elem;
    json_array_foreach(arr, idx, elem) {
        win_info_t item;
        if (!parse_window(elem, &item) || win_list_find(&parsed, item.id) ||
            (item.is_focused && has_focus) || !win_list_push(&parsed, item)) {
            goto invalid;
        }
        has_focus |= item.is_focused;
    }
    json_decref(arr);
    *out = parsed;
    return true;

invalid:
    fprintf(stderr, "niri-float-ctl: invalid or incomplete Windows payload\n");
    win_list_free(&parsed);
    json_decref(arr);
    return false;
}

bool niri_query_workspaces(niri_conn_t *c, ws_list_t *out) {
    json_t *arr = niri_query(c, "\"Workspaces\"", "Workspaces");
    if (!arr) {
        return false;
    }
    ws_list_t parsed = {0};
    bool has_focus = false;
    if (!json_is_array(arr)) {
        goto invalid;
    }
    size_t idx;
    json_t *elem;
    json_array_foreach(arr, idx, elem) {
        ws_info_t item;
        if (!parse_workspace(elem, &item) || ws_list_contains(&parsed, item.id) ||
            (item.is_focused && has_focus) || !ws_list_push(&parsed, item)) {
            goto invalid;
        }
        has_focus |= item.is_focused;
    }
    json_decref(arr);
    *out = parsed;
    return true;

invalid:
    fprintf(stderr, "niri-float-ctl: invalid or incomplete Workspaces payload\n");
    ws_list_free(&parsed);
    json_decref(arr);
    return false;
}

bool niri_query_focused_output_size(niri_conn_t *c, dims_t *out) {
    *out = (dims_t){.w = 1920.0, .h = 1080.0};
    json_t *fout = niri_query(c, "\"FocusedOutput\"", "FocusedOutput");
    if (!fout || (!json_is_object(fout) && !json_is_null(fout))) {
        json_decref(fout);
        return false;
    }
    json_t *logical = json_is_object(fout) ? json_object_get(fout, "logical") : NULL;
    if (json_is_object(logical)) {
        double lw = json_number_value(json_object_get(logical, "width"));
        double lh = json_number_value(json_object_get(logical, "height"));
        if (isfinite(lw) && isfinite(lh) && lw > 0.0 && lh > 0.0 && lw <= 32768.0 && lh <= 32768.0) {
            out->w = lw;
            out->h = lh;
        }
    }
    json_decref(fout);
    return true;
}

bool niri_focus_tiling(niri_conn_t *c) {
    return niri_action(c, "{\"Action\":{\"FocusTiling\":{}}}") == MOVE_HANDLED;
}

bool niri_move_window_to_floating(niri_conn_t *c, uint64_t win_id) {
    char cmd[256];
    snprintf(
        cmd,
        sizeof(cmd),
        "{\"Action\":{\"MoveWindowToFloating\":{\"id\":%llu}}}",
        (unsigned long long)win_id
    );
    return niri_action(c, cmd) == MOVE_HANDLED;
}

move_result_t niri_move_window_to_workspace(niri_conn_t *c, uint64_t win_id, uint64_t ws_id, bool focus) {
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

bool niri_adjust_floating_pos(niri_conn_t *c, uint64_t win_id, point_t delta) {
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
    return niri_action(c, cmd) == MOVE_HANDLED;
}

bool niri_set_float_geometry_pct(niri_conn_t *c, uint64_t win_id, dims_t size_pct, point_t pos_pct) {
    char cmd[256];
    int n = snprintf(
        cmd,
        sizeof(cmd),
        "{\"Action\":{\"SetWindowWidth\":{\"id\":%llu,\"change\":{\"SetProportion\":%.3f}}}}",
        (unsigned long long)win_id,
        size_pct.w
    );
    if (n <= 0 || (size_t)n >= sizeof(cmd) || niri_action(c, cmd) != MOVE_HANDLED) {
        return false;
    }

    n = snprintf(
        cmd,
        sizeof(cmd),
        "{\"Action\":{\"SetWindowHeight\":{\"id\":%llu,\"change\":{\"SetProportion\":%.3f}}}}",
        (unsigned long long)win_id,
        size_pct.h
    );
    if (n <= 0 || (size_t)n >= sizeof(cmd) || niri_action(c, cmd) != MOVE_HANDLED) {
        return false;
    }

    n = snprintf(
        cmd,
        sizeof(cmd),
        "{\"Action\":{\"MoveFloatingWindow\":{\"id\":%llu,\"x\":{\"SetProportion\":%.3f},\"y\":{\"SetProportion\":%.3f}}}}",
        (unsigned long long)win_id,
        pos_pct.x,
        pos_pct.y
    );
    if (n <= 0 || (size_t)n >= sizeof(cmd)) {
        return false;
    }
    return niri_action(c, cmd) == MOVE_HANDLED;
}

/* --- Nirius IPC --- */

static nirius_status_t nirius_request(const char *sock_path, const char *json_payload, char **ok_text_out) {
    if (ok_text_out) {
        *ok_text_out = NULL;
    }
    int fd = connect_unix_socket(sock_path, 1);
    if (fd < 0) {
        if (errno == ENOENT || errno == ECONNREFUSED) {
            return NIRIUS_UNAVAILABLE;
        }
        fprintf(stderr, "niri-float-ctl: failed to connect to nirius socket %s: %s\n", sock_path, strerror(errno));
        return NIRIUS_ERR;
    }
    if (!write_all(fd, json_payload, strlen(json_payload))) {
        fprintf(stderr, "niri-float-ctl: nirius IPC write failed: %s\n", strerror(errno));
        close(fd);
        return NIRIUS_ERR;
    }
    (void)shutdown(fd, SHUT_WR);
    char *raw = read_until_eof(fd);
    int saved_errno = errno;
    close(fd);
    if (!raw) {
        fprintf(stderr, "niri-float-ctl: nirius IPC read failed: %s\n", strerror(saved_errno));
        return NIRIUS_ERR;
    }

    json_error_t jerr;
    json_t *root = json_loads(raw, JSON_REJECT_DUPLICATES, &jerr);
    free(raw);
    if (!root) {
        fprintf(stderr, "niri-float-ctl: invalid nirius IPC JSON: %s\n", jerr.text);
        return NIRIUS_ERR;
    }
    json_t *ok_val = json_object_get(root, "Ok");
    if (json_object_size(root) != 1 || !json_is_string(ok_val)) {
        json_t *err_val = json_object_get(root, "Err");
        if (json_is_string(err_val)) {
            fprintf(stderr, "niri-float-ctl: nirius IPC error: %s\n", json_string_value(err_val));
        } else {
            fprintf(stderr, "niri-float-ctl: nirius IPC returned an error response\n");
        }
        json_decref(root);
        return NIRIUS_ERR;
    }
    if (ok_text_out) {
        const char *s = json_string_value(ok_val);
        size_t slen = strlen(s);
        *ok_text_out = malloc(slen + 1);
        if (!*ok_text_out) {
            json_decref(root);
            return NIRIUS_ERR;
        }
        memcpy(*ok_text_out, s, slen + 1);
    }
    json_decref(root);
    return NIRIUS_OK;
}

static bool nirius_action(const char *sock_path, const char *json_payload) {
    nirius_status_t st = nirius_request(sock_path, json_payload, NULL);
    if (st == NIRIUS_UNAVAILABLE) {
        fprintf(stderr, "niri-float-ctl: nirius socket %s became unavailable during command\n", sock_path);
    }
    return st == NIRIUS_OK;
}

bool nirius_toggle_id(const char *sock_path, uint64_t id, bool no_move) {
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
    return nirius_action(sock_path, payload);
}

bool nirius_scratchpad_remove(const char *sock_path, uint64_t id) {
    char payload[128];
    int n = snprintf(
        payload,
        sizeof(payload),
        "{\"ScratchpadRemove\":{\"id\":%llu}}",
        (unsigned long long)id
    );
    if (n <= 0 || (size_t)n >= sizeof(payload)) {
        return false;
    }
    return nirius_action(sock_path, payload);
}

static bool read_id(const char **cursor, uint64_t *id) {
    if (**cursor < '1' || **cursor > '9') {
        return false;
    }
    errno = 0;
    char *end;
    unsigned long long value = strtoull(*cursor, &end, 10);
    if (errno || value > INT64_MAX) {
        return false;
    }
    *id = value;
    *cursor = end;
    return true;
}

static bool consume(const char **cursor, const char *literal) {
    size_t n = strlen(literal);
    if (strncmp(*cursor, literal, n) != 0) {
        return false;
    }
    *cursor += n;
    return true;
}

/* Nirius list_windows renders app-id and title with Rust Option<String> Debug.
 * Escaped quotes and commas inside the text are not field boundaries. */
static bool read_optional_text(const char **cursor) {
    if (consume(cursor, "None")) {
        return true;
    }
    if (!consume(cursor, "Some(\"")) {
        return false;
    }
    while (**cursor && **cursor != '"') {
        if (**cursor == '\\') {
            (*cursor)++;
            if (!**cursor) {
                return false;
            }
        }
        (*cursor)++;
    }
    return consume(cursor, "\")");
}

static bool parse_scratchpad_row(const char *line, uint64_t *id) {
    uint64_t ws;
    return consume(&line, "id: ") && read_id(&line, id) &&
        consume(&line, ", app-id: ") && read_optional_text(&line) &&
        consume(&line, ", title: ") && read_optional_text(&line) &&
        consume(&line, ", on workspace: ") &&
        (consume(&line, "None") ||
         (consume(&line, "Some(") && read_id(&line, &ws) && consume(&line, ")"))) &&
        !*line;
}

nirius_status_t nirius_list_scratchpad(const char *sock_path, id_list_t *ids_out) {
    char *text = NULL;
    nirius_status_t st = nirius_request(sock_path, "\"ListScratchpad\"", &text);
    if (st != NIRIUS_OK) {
        return st;
    }

    id_list_t parsed = {0};
    for (char *line = text; *line;) {
        char *next = strchr(line, '\n');
        if (next) {
            *next++ = '\0';
        }
        uint64_t id;
        if (!parse_scratchpad_row(line, &id) || id_list_contains(&parsed, id) ||
            !id_list_push(&parsed, id)) {
            goto invalid;
        }
        if (!next) {
            break;
        }
        line = next;
    }
    free(text);
    *ids_out = parsed;
    return NIRIUS_OK;

invalid:
    fprintf(stderr, "niri-float-ctl: invalid or incomplete ListScratchpad response\n");
    free(text);
    id_list_free(&parsed);
    return NIRIUS_ERR;
}

bool nirius_scratchpad_hide_all(const char *sock_path) {
    return nirius_action(sock_path, "\"ScratchpadHideAll\"");
}

bool nirius_scratchpad_show_all(const char *sock_path) {
    return nirius_action(sock_path, "\"ScratchpadShowAll\"");
}

bool nirius_float_park(const char *sock_path, uint64_t home_ws_id, const id_list_t *ids) {
    json_t *root = json_object();
    json_t *inner = json_object();
    json_t *arr = json_array();
    json_t *jhome = json_integer((json_int_t)home_ws_id);
    if (!root || !inner || !arr || !jhome) {
        if (root) json_decref(root);
        if (inner) json_decref(inner);
        if (arr) json_decref(arr);
        if (jhome) json_decref(jhome);
        return false;
    }
    for (size_t i = 0; i < ids->len; i++) {
        json_t *jid = json_integer((json_int_t)ids->items[i]);
        if (!jid || json_array_append_new(arr, jid) != 0) {
            json_decref(root);
            json_decref(inner);
            json_decref(arr);
            json_decref(jhome);
            return false;
        }
    }
    if (json_object_set_new(inner, "home_ws_id", jhome) != 0) {
        json_decref(arr);
        json_decref(inner);
        json_decref(root);
        return false;
    }
    if (json_object_set_new(inner, "ids", arr) != 0) {
        json_decref(inner);
        json_decref(root);
        return false;
    }
    if (json_object_set_new(root, "FloatPark", inner) != 0) {
        json_decref(root);
        return false;
    }
    char *payload = json_dumps(root, JSON_COMPACT);
    json_decref(root);
    if (!payload) {
        return false;
    }
    bool ok = nirius_action(sock_path, payload);
    free(payload);
    return ok;
}

bool nirius_float_restore(const char *sock_path, uint64_t ws_id) {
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
    return nirius_action(sock_path, payload);
}
