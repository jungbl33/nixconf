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

static const char *MATCH_OPTS_JSON =
    "{\"app_id\":null,\"title\":null,\"pid\":null,\"focused_workspace\":false,"
    "\"active_workspace\":false,\"workspace_id\":null,\"workspace_index\":null,"
    "\"workspace_name\":null,\"urgent\":false,\"floating\":false,"
    "\"tiled\":false,\"marked\":null,\"scratchpad\":false}";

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

static bool point_list_push(point_list_t *list, double x, double y) {
    if (list->len == list->cap) {
        size_t next_cap = list->cap ? list->cap * 2 : 16;
        point_t *next = realloc(list->items, next_cap * sizeof(point_t));
        if (!next) {
            return false;
        }
        list->items = next;
        list->cap = next_cap;
    }
    list->items[list->len++] = (point_t){.x = x, .y = y};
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

static bool niri_action(line_conn_t *c, const char *json_payload) {
    json_t *res = niri_request(c, json_payload);
    if (!res) {
        return false;
    }
    json_decref(res);
    return true;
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

static bool get_nirius_socket_path(char *out, size_t out_sz) {
    const char *override_sock = getenv("NIRI_FLOAT_CTL_NIRIUS_SOCK");
    if (override_sock && override_sock[0] != '\0') {
        int n = snprintf(out, out_sz, "%s", override_sock);
        return n > 0 && (size_t)n < out_sz;
    }
    const char *runtime_dir = getenv("XDG_RUNTIME_DIR");
    const char *wayland_display = getenv("WAYLAND_DISPLAY");
    if (!runtime_dir || runtime_dir[0] == '\0') {
        runtime_dir = "/tmp";
    }
    if (!wayland_display || wayland_display[0] == '\0') {
        wayland_display = "unknown";
    }
    int n = snprintf(out, out_sz, "%s/nirius-%s.sock", runtime_dir, wayland_display);
    return n > 0 && (size_t)n < out_sz;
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

static bool nirius_list_scratchpad(const char *sock_path, id_list_t *ids_out) {
    char *text = NULL;
    if (!nirius_request(sock_path, "\"ListScratchpad\"", &text)) {
        return false;
    }
    const char *p = text;
    while (p && *p != '\0') {
        if (strncmp(p, "id: ", 4) == 0) {
            char *end = NULL;
            unsigned long long id = strtoull(p + 4, &end, 10);
            if (end != p + 4) {
                (void)id_list_push(ids_out, (uint64_t)id);
            }
        }
        const char *nl = strchr(p, '\n');
        p = nl ? nl + 1 : NULL;
    }
    free(text);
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

static size_t nirius_prune_non_floating(
    const char *sock_path,
    const id_list_t *sp_ids,
    const id_list_t *floating_non_pip_ids,
    id_list_t *live_sp_out
) {
    size_t remaining = 0;
    for (size_t i = 0; i < sp_ids->len; i++) {
        uint64_t id = sp_ids->items[i];
        if (!id_list_contains(floating_non_pip_ids, id)) {
            (void)nirius_toggle_id(sock_path, id, true);
        } else {
            if (live_sp_out) {
                (void)id_list_push(live_sp_out, id);
            }
            remaining++;
        }
    }
    return remaining;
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

static bool nirius_float_park(
    const char *sock_path,
    uint64_t home_ws_id,
    const id_list_t *ids
) {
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

static bool ends_with(const char *s, const char *suffix) {
    if (!s || !suffix) {
        return false;
    }
    size_t slen = strlen(s);
    size_t suflen = strlen(suffix);
    if (slen < suflen) {
        return false;
    }
    return strcmp(s + slen - suflen, suffix) == 0;
}

static bool is_pip_window(const char *app_id, const char *title) {
    if (!app_id || !title) {
        return false;
    }
    if (!ends_with(app_id, "firefox") && !ends_with(app_id, "zen")) {
        return false;
    }
    return strcmp(title, "Picture-in-Picture") == 0 || strcmp(title, "화면 속 화면") == 0;
}

static bool window_is_pip(json_t *win) {
    const char *app_id = json_string_value(json_object_get(win, "app_id"));
    const char *title = json_string_value(json_object_get(win, "title"));
    return is_pip_window(app_id, title);
}

static bool window_read_pos(json_t *win, double *x_out, double *y_out) {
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
    *x_out = json_number_value(jx);
    *y_out = json_number_value(jy);
    return true;
}

static bool get_state_path(char *out, size_t out_sz) {
    const char *override_path = getenv("NIRI_FLOAT_CTL_STATE");
    if (override_path && override_path[0] != '\0') {
        int n = snprintf(out, out_sz, "%s", override_path);
        return n > 0 && (size_t)n < out_sz;
    }
    const char *runtime_dir = getenv("XDG_RUNTIME_DIR");
    if (!runtime_dir || runtime_dir[0] == '\0') {
        runtime_dir = "/tmp";
    }
    int n = snprintf(out, out_sz, "%s/niri-float-ctl-state.json", runtime_dir);
    return n > 0 && (size_t)n < out_sz;
}

static void load_id_array(json_t *obj, const char *key, id_list_t *out) {
    json_t *arr = json_object_get(obj, key);
    if (!json_is_array(arr)) {
        return;
    }
    size_t idx;
    json_t *val;
    json_array_foreach(arr, idx, val) {
        if (json_is_integer(val)) {
            json_int_t v = json_integer_value(val);
            if (v >= 0) {
                (void)id_list_push(out, (uint64_t)v);
            }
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

static void state_load(
    const char *path,
    id_list_t *floated,
    id_list_t *hidden,
    parked_list_t *parked
) {
    json_error_t jerr;
    json_t *root = json_load_file(path, 0, &jerr);
    if (!root) {
        return;
    }
    if (json_is_object(root)) {
        if (floated) load_id_array(root, "floated_ids", floated);
        if (hidden) load_id_array(root, "hidden_ids", hidden);
        if (parked) load_parked_array(root, parked);
    }
    json_decref(root);
}

static json_t *build_pruned_id_array(const id_list_t *src, const id_list_t *live_ids) {
    json_t *arr = json_array();
    if (!arr) {
        return NULL;
    }
    if (!src) {
        return arr;
    }
    for (size_t i = 0; i < src->len; i++) {
        if (!live_ids || id_list_contains(live_ids, src->items[i])) {
            json_array_append_new(arr, json_integer((json_int_t)src->items[i]));
        }
    }
    return arr;
}

static json_t *build_pruned_parked_array(const parked_list_t *src, const id_list_t *live_ids) {
    json_t *arr = json_array();
    if (!arr) {
        return NULL;
    }
    if (!src) {
        return arr;
    }
    for (size_t i = 0; i < src->len; i++) {
        if (!live_ids || id_list_contains(live_ids, src->items[i].id)) {
            json_t *entry = json_object();
            if (entry) {
                json_object_set_new(entry, "id", json_integer((json_int_t)src->items[i].id));
                json_object_set_new(entry, "ws", json_integer((json_int_t)src->items[i].ws_id));
                json_array_append_new(arr, entry);
            }
        }
    }
    return arr;
}

static void state_save(
    const char *path,
    const id_list_t *floated,
    const id_list_t *hidden,
    const parked_list_t *parked,
    const id_list_t *live_ids
) {
    char tmp_path[PATH_MAX];
    int n = snprintf(tmp_path, sizeof(tmp_path), "%s.tmp.%ld", path, (long)getpid());
    if (n <= 0 || (size_t)n >= sizeof(tmp_path)) {
        return;
    }

    json_t *root = json_object();
    if (!root) {
        return;
    }
    json_object_set_new(root, "floated_ids", build_pruned_id_array(floated, live_ids));
    json_object_set_new(root, "hidden_ids", build_pruned_id_array(hidden, live_ids));
    json_object_set_new(root, "parked_floats", build_pruned_parked_array(parked, live_ids));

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

static bool has_peer_collision(double x, double y, const point_list_t *peers) {
    for (size_t i = 0; i < peers->len; i++) {
        if (fabs(x - peers->items[i].x) < 36.0 && fabs(y - peers->items[i].y) < 36.0) {
            return true;
        }
    }
    return false;
}

static void choose_cascade_offset(
    double base_x,
    double base_y,
    double out_w,
    double out_h,
    const point_list_t *peers,
    double *out_dx,
    double *out_dy
) {
    static const double STEP = 44.0;
    double lim_x = fmax(44.0, out_w * 0.18);
    double lim_y = fmax(44.0, out_h * 0.13);

    if (!has_peer_collision(base_x, base_y, peers)) {
        *out_dx = 0.0;
        *out_dy = 0.0;
        return;
    }

    /* Pass 1: balanced center diagonal */
    for (int k = 1; k <= 8; k++) {
        double d = k * STEP;
        if (d <= lim_x && d <= lim_y) {
            if (!has_peer_collision(base_x + d, base_y + d, peers)) {
                *out_dx = d;
                *out_dy = d;
                return;
            }
            if (!has_peer_collision(base_x - d, base_y - d, peers)) {
                *out_dx = -d;
                *out_dy = -d;
                return;
            }
        }
    }

    /* Pass 2: horizontal & edge-shifted */
    for (int k = 1; k <= 8; k++) {
        double d = k * STEP;
        double candidates[4][2] = {
            {d, 0.0},
            {-d, 0.0},
            {d, -lim_y},
            {-d, lim_y},
        };
        for (int c = 0; c < 4; c++) {
            double dx = candidates[c][0];
            double dy = candidates[c][1];
            if (fabs(dx) <= lim_x + 0.5 && fabs(dy) <= lim_y + 0.5 &&
                !has_peer_collision(base_x + dx, base_y + dy, peers)) {
                *out_dx = dx;
                *out_dy = dy;
                return;
            }
        }
    }

    /* Pass 3: full grid sweep within clamped bounds */
    for (double dy = -lim_y; dy <= lim_y + 0.5; dy += STEP) {
        for (double dx = -lim_x; dx <= lim_x + 0.5; dx += STEP) {
            if (!has_peer_collision(base_x + dx, base_y + dy, peers)) {
                *out_dx = dx;
                *out_dy = dy;
                return;
            }
        }
    }

    double fb = (double)((peers->len % 5u) * 24u);
    *out_dx = fmin(fb, lim_x);
    *out_dy = fmin(fb, lim_y);
}

static bool send_adjust_floating_pos(line_conn_t *c, uint64_t win_id, double dx, double dy) {
    char cmd[256];
    int n = snprintf(
        cmd,
        sizeof(cmd),
        "{\"Action\":{\"MoveFloatingWindow\":{\"id\":%llu,\"x\":{\"AdjustFixed\":%.3f},\"y\":{\"AdjustFixed\":%.3f}}}}",
        (unsigned long long)win_id,
        dx,
        dy
    );
    if (n <= 0 || (size_t)n >= sizeof(cmd)) {
        return false;
    }
    return niri_action(c, cmd);
}

static void collect_live_ids(json_t *windows, id_list_t *live_ids) {
    size_t idx;
    json_t *win;
    json_array_foreach(windows, idx, win) {
        json_t *jid = json_object_get(win, "id");
        if (json_is_integer(jid)) {
            (void)id_list_push(live_ids, (uint64_t)json_integer_value(jid));
        }
    }
}

static void collect_floating_non_pip_ids(json_t *windows, id_list_t *out) {
    size_t idx;
    json_t *win;
    json_array_foreach(windows, idx, win) {
        json_t *jid = json_object_get(win, "id");
        if (!json_is_integer(jid)) {
            continue;
        }
        if (!json_is_true(json_object_get(win, "is_floating")) || window_is_pip(win)) {
            continue;
        }
        (void)id_list_push(out, (uint64_t)json_integer_value(jid));
    }
}

static void query_focused_output_size(line_conn_t *c, double *out_w, double *out_h) {
    *out_w = 1920.0;
    *out_h = 1080.0;
    json_t *out_resp = niri_request(c, "\"FocusedOutput\"");
    if (!out_resp) {
        return;
    }
    json_t *fout = json_object_get(out_resp, "FocusedOutput");
    json_t *logical = json_is_object(fout) ? json_object_get(fout, "logical") : NULL;
    if (json_is_object(logical)) {
        double lw = json_number_value(json_object_get(logical, "width"));
        double lh = json_number_value(json_object_get(logical, "height"));
        if (lw > 0.0 && lh > 0.0) {
            *out_w = lw;
            *out_h = lh;
        }
    }
    json_decref(out_resp);
}

static bool extract_focused_workspace(
    json_t *wss,
    uint64_t *ws_id_out,
    const char **output_out
) {
    size_t idx;
    json_t *ws;
    json_array_foreach(wss, idx, ws) {
        if (json_is_true(json_object_get(ws, "is_focused"))) {
            json_t *jid = json_object_get(ws, "id");
            if (json_is_integer(jid)) {
                *ws_id_out = (uint64_t)json_integer_value(jid);
                *output_out = json_string_value(json_object_get(ws, "output"));
                return true;
            }
        }
    }
    return false;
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
        if (!json_is_integer(jid) || !json_is_integer(jidx)) {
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

static void apply_default_float_geometry(line_conn_t *c, uint64_t win_id) {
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

    double out_w = 1920.0, out_h = 1080.0;
    query_focused_output_size(c, &out_w, &out_h);

    point_list_t peers = {0};
    size_t idx;
    json_t *win;

    /* Collect positions of remaining floating peers on the target workspace. */
    json_array_foreach(wins, idx, win) {
        json_t *jid = json_object_get(win, "id");
        json_t *jws = json_object_get(win, "workspace_id");
        if (!json_is_integer(jid) || !json_is_integer(jws)) {
            continue;
        }
        if ((uint64_t)json_integer_value(jws) != focused_ws_id) {
            continue;
        }
        if (!json_is_true(json_object_get(win, "is_floating")) || window_is_pip(win)) {
            continue;
        }
        uint64_t wid = (uint64_t)json_integer_value(jid);
        if (id_list_contains(target_ids, wid)) {
            continue;
        }
        double px = 0.0, py = 0.0;
        if (window_read_pos(win, &px, &py)) {
            (void)point_list_push(&peers, px, py);
        }
    }

    /* Nudge restored windows away from fixed peers and each other. */
    json_array_foreach(wins, idx, win) {
        json_t *jid = json_object_get(win, "id");
        json_t *jws = json_object_get(win, "workspace_id");
        if (!json_is_integer(jid) || !json_is_integer(jws)) {
            continue;
        }
        if ((uint64_t)json_integer_value(jws) != focused_ws_id) {
            continue;
        }
        if (!json_is_true(json_object_get(win, "is_floating")) || window_is_pip(win)) {
            continue;
        }
        uint64_t wid = (uint64_t)json_integer_value(jid);
        if (!id_list_contains(target_ids, wid)) {
            continue;
        }
        double rx = 0.0, ry = 0.0;
        if (!window_read_pos(win, &rx, &ry)) {
            continue;
        }
        if (has_peer_collision(rx, ry, &peers)) {
            double dx = 0.0, dy = 0.0;
            choose_cascade_offset(rx, ry, out_w, out_h, &peers, &dx, &dy);
            if (fabs(dx) > 0.5 || fabs(dy) > 0.5) {
                if (send_adjust_floating_pos(c, wid, dx, dy)) {
                    rx += dx;
                    ry += dy;
                }
            }
        }
        (void)point_list_push(&peers, rx, ry);
    }

    point_list_free(&peers);
    json_decref(wins_resp);
}

static int cmd_float(line_conn_t *c) {
    json_t *fw_resp = niri_request(c, "\"FocusedWindow\"");
    if (!fw_resp) {
        return 1;
    }
    json_t *fw = json_object_get(fw_resp, "FocusedWindow");
    if (!json_is_object(fw)) {
        json_decref(fw_resp);
        return 0;
    }
    if (json_is_true(json_object_get(fw, "is_floating"))) {
        json_decref(fw_resp);
        return 0;
    }

    json_int_t raw_id = json_integer_value(json_object_get(fw, "id"));
    if (raw_id < 0) {
        json_decref(fw_resp);
        return 1;
    }
    uint64_t win_id = (uint64_t)raw_id;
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

    double out_w = 1920.0;
    double out_h = 1080.0;
    query_focused_output_size(c, &out_w, &out_h);

    id_list_t live_ids = {0};
    collect_live_ids(wins, &live_ids);

    point_list_t peers = {0};
    size_t idx;
    json_t *win;
    json_array_foreach(wins, idx, win) {
        json_t *jid = json_object_get(win, "id");
        json_t *jpeer_ws = json_object_get(win, "workspace_id");
        if (!json_is_integer(jid) || (uint64_t)json_integer_value(jid) == win_id) {
            continue;
        }
        if (!json_is_true(json_object_get(win, "is_floating"))) {
            continue;
        }
        if (has_ws && (!json_is_integer(jpeer_ws) || json_integer_value(jpeer_ws) != ws_id)) {
            continue;
        }
        if (window_is_pip(win)) {
            continue;
        }
        double px = 0.0, py = 0.0;
        if (window_read_pos(win, &px, &py)) {
            (void)point_list_push(&peers, px, py);
        }
    }
    json_decref(wins_resp);

    char state_path[PATH_MAX];
    bool has_state_path = get_state_path(state_path, sizeof(state_path));
    id_list_t floated_ids = {0};
    id_list_t hidden_ids = {0};
    parked_list_t parked = {0};
    if (has_state_path) {
        state_load(state_path, &floated_ids, &hidden_ids, &parked);
    }
    bool already_floated = id_list_contains(&floated_ids, win_id);

    char cmd[256];
    int rc = 0;

    snprintf(cmd, sizeof(cmd), "{\"Action\":{\"MoveWindowToFloating\":{\"id\":%llu}}}", (unsigned long long)win_id);
    if (!niri_action(c, cmd)) {
        rc = 1;
        goto cleanup;
    }

    if (!pip) {
        if (!already_floated) {
            apply_default_float_geometry(c, win_id);

            double cx = out_w * 0.20, cy = out_h * 0.15;
            json_t *cur_resp = niri_request(c, "\"FocusedWindow\"");
            if (cur_resp) {
                json_t *cur_fw = json_object_get(cur_resp, "FocusedWindow");
                if (json_is_object(cur_fw)) {
                    (void)window_read_pos(cur_fw, &cx, &cy);
                }
                json_decref(cur_resp);
            }

            double dx = 0.0, dy = 0.0;
            choose_cascade_offset(cx, cy, out_w, out_h, &peers, &dx, &dy);
            if (fabs(dx) > 0.5 || fabs(dy) > 0.5) {
                (void)send_adjust_floating_pos(c, win_id, dx, dy);
            }

            (void)id_list_push(&floated_ids, win_id);
            if (has_state_path) {
                state_save(state_path, &floated_ids, &hidden_ids, &parked, &live_ids);
            }
        } else {
            double rx = 0.0, ry = 0.0;
            bool got_pos = false;
            json_t *cur_resp = niri_request(c, "\"FocusedWindow\"");
            if (cur_resp) {
                json_t *cur_fw = json_object_get(cur_resp, "FocusedWindow");
                if (json_is_object(cur_fw)) {
                    got_pos = window_read_pos(cur_fw, &rx, &ry);
                }
                json_decref(cur_resp);
            }
            if (got_pos && has_peer_collision(rx, ry, &peers)) {
                double dx = 0.0, dy = 0.0;
                choose_cascade_offset(rx, ry, out_w, out_h, &peers, &dx, &dy);
                if (fabs(dx) > 0.5 || fabs(dy) > 0.5) {
                    (void)send_adjust_floating_pos(c, win_id, dx, dy);
                }
            }
        }
    }

cleanup:
    id_list_free(&floated_ids);
    id_list_free(&hidden_ids);
    parked_list_free(&parked);
    id_list_free(&live_ids);
    point_list_free(&peers);
    return rc;
}

static int cmd_float_hide(line_conn_t *c) {
    json_t *wins_resp = niri_request(c, "\"Windows\"");
    json_t *wss_resp = niri_request(c, "\"Workspaces\"");
    json_t *fw_resp = niri_request(c, "\"FocusedWindow\"");
    if (!wins_resp || !wss_resp || !fw_resp) {
        if (wins_resp) json_decref(wins_resp);
        if (wss_resp) json_decref(wss_resp);
        if (fw_resp) json_decref(fw_resp);
        return 1;
    }

    json_t *wins = json_object_get(wins_resp, "Windows");
    json_t *wss = json_object_get(wss_resp, "Workspaces");
    json_t *fw = json_object_get(fw_resp, "FocusedWindow");
    if (!json_is_array(wins) || !json_is_array(wss)) {
        json_decref(wins_resp);
        json_decref(wss_resp);
        json_decref(fw_resp);
        return 1;
    }

    uint64_t focused_ws_id = 0;
    const char *focused_output = NULL;
    if (!extract_focused_workspace(wss, &focused_ws_id, &focused_output)) {
        json_decref(wins_resp);
        json_decref(wss_resp);
        json_decref(fw_resp);
        return 0;
    }

    id_list_t live_ids = {0};
    collect_live_ids(wins, &live_ids);

    id_list_t live_ws_ids = {0};
    collect_live_ids(wss, &live_ws_ids);

    id_list_t floating_non_pip_ids = {0};
    collect_floating_non_pip_ids(wins, &floating_non_pip_ids);

    bool has_focused_win = false;
    uint64_t focused_win_id = 0;
    if (json_is_object(fw)) {
        json_t *jfw_id = json_object_get(fw, "id");
        if (json_is_integer(jfw_id) && json_integer_value(jfw_id) >= 0) {
            has_focused_win = true;
            focused_win_id = (uint64_t)json_integer_value(jfw_id);
        }
    }

    char nirius_sock[PATH_MAX];
    if (get_nirius_socket_path(nirius_sock, sizeof(nirius_sock))) {
        id_list_t sp_ids = {0};
        if (nirius_list_scratchpad(nirius_sock, &sp_ids)) {
            bool handled = false;
            id_list_t live_sp = {0};
            (void)nirius_prune_non_floating(nirius_sock, &sp_ids, &floating_non_pip_ids, &live_sp);

            id_list_t visible_ordinary = {0};
            for (size_t i = 0; i < floating_non_pip_ids.len; i++) {
                uint64_t wid = floating_non_pip_ids.items[i];
                if (id_list_contains(&live_sp, wid)) {
                    continue;
                }
                if (window_on_workspace(wins, wid, focused_ws_id)) {
                    (void)id_list_push(&visible_ordinary, wid);
                }
            }

            if (visible_ordinary.len > 0) {
                bool focused_was_ordinary =
                    has_focused_win && id_list_contains(&visible_ordinary, focused_win_id);
                if (nirius_float_park(nirius_sock, focused_ws_id, &visible_ordinary)) {
                    handled = true;
                    if (focused_was_ordinary) {
                        (void)niri_action(c, "{\"Action\":{\"FocusTiling\":{}}}");
                    }
                }
            } else {
                parked_list_t parked = {0};
                if (nirius_list_parked_floats(nirius_sock, &parked)) {
                    id_list_t matching = {0};
                    id_list_t orphans = {0};
                    for (size_t i = 0; i < parked.len; i++) {
                        uint64_t eid = parked.items[i].id;
                        uint64_t ews = parked.items[i].ws_id;
                        if (!id_list_contains(&floating_non_pip_ids, eid) || id_list_contains(&live_sp, eid)) {
                            continue;
                        }
                        if (ews == focused_ws_id) {
                            (void)id_list_push(&matching, eid);
                        } else if (!id_list_contains(&live_ws_ids, ews)) {
                            (void)id_list_push(&orphans, eid);
                        }
                    }
                    const id_list_t *to_restore = matching.len > 0 ? &matching : &orphans;
                    if (to_restore->len == 0) {
                        handled = true;
                    } else if (nirius_float_restore(nirius_sock, focused_ws_id)) {
                        handled = true;
                        deoverlap_floating_windows(c, focused_ws_id, to_restore);
                    }
                    id_list_free(&matching);
                    id_list_free(&orphans);
                }
                parked_list_free(&parked);
            }

            id_list_free(&visible_ordinary);
            id_list_free(&live_sp);
            id_list_free(&sp_ids);
            if (handled) {
                goto cleanup;
            }
        } else {
            id_list_free(&sp_ids);
        }
    }

    /* Fallback when niriusd is unavailable: track per-workspace parked floats in state.json. */
    char state_path[PATH_MAX];
    if (get_state_path(state_path, sizeof(state_path))) {
        id_list_t floated_ids = {0};
        id_list_t hidden_ids = {0};
        parked_list_t parked = {0};
        state_load(state_path, &floated_ids, &hidden_ids, &parked);

        id_list_t visible_ordinary = {0};
        for (size_t i = 0; i < floating_non_pip_ids.len; i++) {
            uint64_t wid = floating_non_pip_ids.items[i];
            if (id_list_contains(&hidden_ids, wid)) {
                continue;
            }
            if (window_on_workspace(wins, wid, focused_ws_id)) {
                (void)id_list_push(&visible_ordinary, wid);
            }
        }

        if (visible_ordinary.len > 0) {
            bool focused_was_ordinary =
                has_focused_win && id_list_contains(&visible_ordinary, focused_win_id);
            uint64_t bottom_ws_id = 0;
            if (find_bottom_workspace(wss, focused_ws_id, focused_output, &bottom_ws_id)) {
                for (size_t i = 0; i < visible_ordinary.len; i++) {
                    char cmd[256];
                    snprintf(
                        cmd,
                        sizeof(cmd),
                        "{\"Action\":{\"MoveWindowToWorkspace\":{\"window_id\":%llu,\"reference\":{\"Id\":%llu},\"focus\":false}}}",
                        (unsigned long long)visible_ordinary.items[i],
                        (unsigned long long)bottom_ws_id
                    );
                    if (niri_action(c, cmd)) {
                        (void)parked_list_set(&parked, visible_ordinary.items[i], focused_ws_id);
                    }
                }
                state_save(state_path, &floated_ids, &hidden_ids, &parked, &live_ids);
                if (focused_was_ordinary) {
                    (void)niri_action(c, "{\"Action\":{\"FocusTiling\":{}}}");
                }
            }
        } else {
            parked_list_t live_parked = {0};
            id_list_t matching = {0};
            id_list_t orphans = {0};
            for (size_t i = 0; i < parked.len; i++) {
                uint64_t eid = parked.items[i].id;
                uint64_t ews = parked.items[i].ws_id;
                if (!id_list_contains(&floating_non_pip_ids, eid) || id_list_contains(&hidden_ids, eid)) {
                    continue;
                }
                (void)parked_list_set(&live_parked, eid, ews);
                if (ews == focused_ws_id) {
                    (void)id_list_push(&matching, eid);
                } else if (!id_list_contains(&live_ws_ids, ews)) {
                    (void)id_list_push(&orphans, eid);
                }
            }
            const id_list_t *to_restore = matching.len > 0 ? &matching : &orphans;
            if (to_restore->len > 0) {
                for (size_t i = 0; i < to_restore->len; i++) {
                    bool focus_last = (i + 1 == to_restore->len);
                    char cmd[256];
                    snprintf(
                        cmd,
                        sizeof(cmd),
                        "{\"Action\":{\"MoveWindowToWorkspace\":{\"window_id\":%llu,\"reference\":{\"Id\":%llu},\"focus\":%s}}}",
                        (unsigned long long)to_restore->items[i],
                        (unsigned long long)focused_ws_id,
                        focus_last ? "true" : "false"
                    );
                    if (niri_action(c, cmd)) {
                        parked_list_remove(&live_parked, to_restore->items[i]);
                    }
                }
                state_save(state_path, &floated_ids, &hidden_ids, &live_parked, &live_ids);
                deoverlap_floating_windows(c, focused_ws_id, to_restore);
            } else if (live_parked.len != parked.len) {
                state_save(state_path, &floated_ids, &hidden_ids, &live_parked, &live_ids);
            }
            id_list_free(&matching);
            id_list_free(&orphans);
            parked_list_free(&live_parked);
        }

        id_list_free(&visible_ordinary);
        id_list_free(&floated_ids);
        id_list_free(&hidden_ids);
        parked_list_free(&parked);
    }

cleanup:
    id_list_free(&live_ids);
    id_list_free(&live_ws_ids);
    id_list_free(&floating_non_pip_ids);
    json_decref(wins_resp);
    json_decref(wss_resp);
    json_decref(fw_resp);
    return 0;
}

static int cmd_scratchpad_toggle(line_conn_t *c) {
    json_t *wins_resp = niri_request(c, "\"Windows\"");
    json_t *wss_resp = niri_request(c, "\"Workspaces\"");
    json_t *fw_resp = niri_request(c, "\"FocusedWindow\"");
    if (!wins_resp || !wss_resp || !fw_resp) {
        if (wins_resp) json_decref(wins_resp);
        if (wss_resp) json_decref(wss_resp);
        if (fw_resp) json_decref(fw_resp);
        return 1;
    }

    json_t *wins = json_object_get(wins_resp, "Windows");
    json_t *wss = json_object_get(wss_resp, "Workspaces");
    json_t *fw = json_object_get(fw_resp, "FocusedWindow");
    if (!json_is_array(wins) || !json_is_array(wss)) {
        json_decref(wins_resp);
        json_decref(wss_resp);
        json_decref(fw_resp);
        return 1;
    }

    if (!json_is_object(fw) || window_is_pip(fw)) {
        json_decref(wins_resp);
        json_decref(wss_resp);
        json_decref(fw_resp);
        return 0;
    }

    json_t *jfw_id = json_object_get(fw, "id");
    if (!json_is_integer(jfw_id) || json_integer_value(jfw_id) < 0) {
        json_decref(wins_resp);
        json_decref(wss_resp);
        json_decref(fw_resp);
        return 1;
    }
    uint64_t win_id = (uint64_t)json_integer_value(jfw_id);
    bool was_floating = json_is_true(json_object_get(fw, "is_floating"));

    id_list_t live_ids = {0};
    collect_live_ids(wins, &live_ids);

    id_list_t floating_non_pip_ids = {0};
    collect_floating_non_pip_ids(wins, &floating_non_pip_ids);

    uint64_t focused_ws_id = 0;
    const char *focused_output = NULL;
    bool has_focused_ws = extract_focused_workspace(wss, &focused_ws_id, &focused_output);

    char state_path[PATH_MAX];
    bool has_state_path = get_state_path(state_path, sizeof(state_path));

    int rc = 0;
    char nirius_sock[PATH_MAX];
    if (get_nirius_socket_path(nirius_sock, sizeof(nirius_sock))) {
        id_list_t sp_ids = {0};
        if (nirius_list_scratchpad(nirius_sock, &sp_ids)) {
            bool handled = false;
            id_list_t live_sp = {0};
            (void)nirius_prune_non_floating(nirius_sock, &sp_ids, &floating_non_pip_ids, &live_sp);
            if (id_list_contains(&live_sp, win_id)) {
                handled = nirius_toggle_id(nirius_sock, win_id, true);
            } else {
                if (!was_floating) {
                    id_list_t floated_ids = {0};
                    id_list_t hidden_ids = {0};
                    parked_list_t parked = {0};
                    if (has_state_path) {
                        state_load(state_path, &floated_ids, &hidden_ids, &parked);
                    }
                    char cmd[256];
                    snprintf(cmd, sizeof(cmd), "{\"Action\":{\"MoveWindowToFloating\":{\"id\":%llu}}}", (unsigned long long)win_id);
                    if (!niri_action(c, cmd)) {
                        id_list_free(&floated_ids);
                        id_list_free(&hidden_ids);
                        parked_list_free(&parked);
                        id_list_free(&live_sp);
                        id_list_free(&sp_ids);
                        rc = 1;
                        goto cleanup;
                    }
                    was_floating = true;
                    if (!id_list_contains(&floated_ids, win_id)) {
                        apply_default_float_geometry(c, win_id);
                        (void)id_list_push(&floated_ids, win_id);
                        if (has_state_path) {
                            state_save(state_path, &floated_ids, &hidden_ids, &parked, &live_ids);
                        }
                    }
                    id_list_free(&floated_ids);
                    id_list_free(&hidden_ids);
                    parked_list_free(&parked);
                }
                if (nirius_toggle_id(nirius_sock, win_id, false)) {
                    handled = true;
                    (void)niri_action(c, "{\"Action\":{\"FocusTiling\":{}}}");
                }
            }
            id_list_free(&live_sp);
            id_list_free(&sp_ids);
            if (handled) {
                goto cleanup;
            }
        } else {
            id_list_free(&sp_ids);
        }
    }

    /* Fallback when niriusd is unavailable: manage membership in hidden_ids. */
    if (has_state_path) {
        id_list_t floated_ids = {0};
        id_list_t hidden_ids = {0};
        parked_list_t parked = {0};
        state_load(state_path, &floated_ids, &hidden_ids, &parked);

        if (id_list_contains(&hidden_ids, win_id)) {
            id_list_remove(&hidden_ids, win_id);
            parked_list_remove(&parked, win_id);
            state_save(state_path, &floated_ids, &hidden_ids, &parked, &live_ids);
        } else {
            if (!was_floating) {
                char cmd[256];
                snprintf(cmd, sizeof(cmd), "{\"Action\":{\"MoveWindowToFloating\":{\"id\":%llu}}}", (unsigned long long)win_id);
                if (!niri_action(c, cmd)) {
                    id_list_free(&floated_ids);
                    id_list_free(&hidden_ids);
                    parked_list_free(&parked);
                    rc = 1;
                    goto cleanup;
                }
                if (!id_list_contains(&floated_ids, win_id)) {
                    apply_default_float_geometry(c, win_id);
                    (void)id_list_push(&floated_ids, win_id);
                }
            }
            uint64_t bottom_ws_id = 0;
            if (has_focused_ws && find_bottom_workspace(wss, focused_ws_id, focused_output, &bottom_ws_id)) {
                char cmd[256];
                snprintf(
                    cmd,
                    sizeof(cmd),
                    "{\"Action\":{\"MoveWindowToWorkspace\":{\"window_id\":%llu,\"reference\":{\"Id\":%llu},\"focus\":false}}}",
                    (unsigned long long)win_id,
                    (unsigned long long)bottom_ws_id
                );
                if (niri_action(c, cmd)) {
                    (void)id_list_push(&hidden_ids, win_id);
                    parked_list_remove(&parked, win_id);
                    state_save(state_path, &floated_ids, &hidden_ids, &parked, &live_ids);
                    (void)niri_action(c, "{\"Action\":{\"FocusTiling\":{}}}");
                }
            }
        }

        id_list_free(&floated_ids);
        id_list_free(&hidden_ids);
        parked_list_free(&parked);
    }

cleanup:
    id_list_free(&live_ids);
    id_list_free(&floating_non_pip_ids);
    json_decref(wins_resp);
    json_decref(wss_resp);
    json_decref(fw_resp);
    return rc;
}

static int cmd_scratchpad_hide(line_conn_t *c) {
    json_t *wins_resp = niri_request(c, "\"Windows\"");
    json_t *wss_resp = niri_request(c, "\"Workspaces\"");
    json_t *fw_resp = niri_request(c, "\"FocusedWindow\"");
    if (!wins_resp || !wss_resp || !fw_resp) {
        if (wins_resp) json_decref(wins_resp);
        if (wss_resp) json_decref(wss_resp);
        if (fw_resp) json_decref(fw_resp);
        return 1;
    }

    json_t *wins = json_object_get(wins_resp, "Windows");
    json_t *wss = json_object_get(wss_resp, "Workspaces");
    json_t *fw = json_object_get(fw_resp, "FocusedWindow");
    if (!json_is_array(wins) || !json_is_array(wss)) {
        json_decref(wins_resp);
        json_decref(wss_resp);
        json_decref(fw_resp);
        return 1;
    }

    uint64_t focused_ws_id = 0;
    const char *focused_output = NULL;
    if (!extract_focused_workspace(wss, &focused_ws_id, &focused_output)) {
        json_decref(wins_resp);
        json_decref(wss_resp);
        json_decref(fw_resp);
        return 0;
    }

    id_list_t live_ids = {0};
    collect_live_ids(wins, &live_ids);

    id_list_t floating_non_pip_ids = {0};
    collect_floating_non_pip_ids(wins, &floating_non_pip_ids);

    bool has_focused_win = false;
    uint64_t focused_win_id = 0;
    if (json_is_object(fw)) {
        json_t *jfw_id = json_object_get(fw, "id");
        if (json_is_integer(jfw_id) && json_integer_value(jfw_id) >= 0) {
            has_focused_win = true;
            focused_win_id = (uint64_t)json_integer_value(jfw_id);
        }
    }

    char nirius_sock[PATH_MAX];
    if (get_nirius_socket_path(nirius_sock, sizeof(nirius_sock))) {
        id_list_t sp_ids = {0};
        if (nirius_list_scratchpad(nirius_sock, &sp_ids)) {
            bool handled = false;
            id_list_t live_sp = {0};
            (void)nirius_prune_non_floating(nirius_sock, &sp_ids, &floating_non_pip_ids, &live_sp);

            id_list_t visible_sp = {0};
            for (size_t i = 0; i < live_sp.len; i++) {
                if (window_on_workspace(wins, live_sp.items[i], focused_ws_id)) {
                    (void)id_list_push(&visible_sp, live_sp.items[i]);
                }
            }
            bool focused_was_sp = has_focused_win && id_list_contains(&visible_sp, focused_win_id);

            if (visible_sp.len > 0) {
                if (nirius_request(nirius_sock, "\"ScratchpadHideAll\"", NULL)) {
                    handled = true;
                    if (focused_was_sp) {
                        (void)niri_action(c, "{\"Action\":{\"FocusTiling\":{}}}");
                    }
                }
            } else if (live_sp.len > 0) {
                if (nirius_request(nirius_sock, "\"ScratchpadShowAll\"", NULL)) {
                    handled = true;
                    deoverlap_floating_windows(c, focused_ws_id, &live_sp);
                }
            } else {
                handled = true;
            }

            id_list_free(&visible_sp);
            id_list_free(&live_sp);
            id_list_free(&sp_ids);
            if (handled) {
                goto cleanup;
            }
        } else {
            id_list_free(&sp_ids);
        }
    }

    /* Fallback when niriusd is unavailable: operate only on hidden_ids scratchpad pool. */
    char state_path[PATH_MAX];
    if (get_state_path(state_path, sizeof(state_path))) {
        id_list_t floated_ids = {0};
        id_list_t hidden_ids = {0};
        parked_list_t parked = {0};
        state_load(state_path, &floated_ids, &hidden_ids, &parked);

        id_list_t live_sp = {0};
        id_list_t visible_sp = {0};
        id_list_t stashed_sp = {0};
        for (size_t i = 0; i < hidden_ids.len; i++) {
            uint64_t wid = hidden_ids.items[i];
            if (!id_list_contains(&floating_non_pip_ids, wid)) {
                continue;
            }
            (void)id_list_push(&live_sp, wid);
            if (window_on_workspace(wins, wid, focused_ws_id)) {
                (void)id_list_push(&visible_sp, wid);
            } else {
                (void)id_list_push(&stashed_sp, wid);
            }
        }
        bool focused_was_sp = has_focused_win && id_list_contains(&visible_sp, focused_win_id);

        if (visible_sp.len > 0) {
            uint64_t bottom_ws_id = 0;
            if (find_bottom_workspace(wss, focused_ws_id, focused_output, &bottom_ws_id)) {
                for (size_t i = 0; i < visible_sp.len; i++) {
                    char cmd[256];
                    snprintf(
                        cmd,
                        sizeof(cmd),
                        "{\"Action\":{\"MoveWindowToWorkspace\":{\"window_id\":%llu,\"reference\":{\"Id\":%llu},\"focus\":false}}}",
                        (unsigned long long)visible_sp.items[i],
                        (unsigned long long)bottom_ws_id
                    );
                    (void)niri_action(c, cmd);
                }
                state_save(state_path, &floated_ids, &live_sp, &parked, &live_ids);
                if (focused_was_sp) {
                    (void)niri_action(c, "{\"Action\":{\"FocusTiling\":{}}}");
                }
            }
        } else if (stashed_sp.len > 0) {
            for (size_t i = 0; i < stashed_sp.len; i++) {
                bool focus_last = (i + 1 == stashed_sp.len);
                char cmd[256];
                snprintf(
                    cmd,
                    sizeof(cmd),
                    "{\"Action\":{\"MoveWindowToWorkspace\":{\"window_id\":%llu,\"reference\":{\"Id\":%llu},\"focus\":%s}}}",
                    (unsigned long long)stashed_sp.items[i],
                    (unsigned long long)focused_ws_id,
                    focus_last ? "true" : "false"
                );
                (void)niri_action(c, cmd);
            }
            state_save(state_path, &floated_ids, &live_sp, &parked, &live_ids);
            deoverlap_floating_windows(c, focused_ws_id, &live_sp);
        } else if (live_sp.len != hidden_ids.len) {
            state_save(state_path, &floated_ids, &live_sp, &parked, &live_ids);
        }

        id_list_free(&visible_sp);
        id_list_free(&stashed_sp);
        id_list_free(&live_sp);
        id_list_free(&floated_ids);
        id_list_free(&hidden_ids);
        parked_list_free(&parked);
    }

cleanup:
    id_list_free(&live_ids);
    id_list_free(&floating_non_pip_ids);
    json_decref(wins_resp);
    json_decref(wss_resp);
    json_decref(fw_resp);
    return 0;
}

static void print_usage(FILE *stream) {
    fprintf(stream, "Usage: niri-float-ctl <float | float-hide | scratchpad-toggle | scratchpad-hide>\n");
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

    bool do_float = strcmp(argv[1], "float") == 0;
    bool do_float_hide = strcmp(argv[1], "float-hide") == 0;
    bool do_scratchpad_toggle = strcmp(argv[1], "scratchpad-toggle") == 0;
    bool do_scratchpad_hide = strcmp(argv[1], "scratchpad-hide") == 0;
    if (!do_float && !do_float_hide && !do_scratchpad_toggle && !do_scratchpad_hide) {
        fprintf(stderr, "niri-float-ctl: unknown command: %s\n", argv[1]);
        print_usage(stderr);
        return 2;
    }

    const char *niri_sock = getenv("NIRI_SOCKET");
    if (!niri_sock || niri_sock[0] == '\0') {
        fprintf(stderr, "niri-float-ctl: NIRI_SOCKET is not set\n");
        return 1;
    }

    line_conn_t conn = {.fd = connect_unix_socket(niri_sock, 2), .buf = NULL, .len = 0, .cap = 0};
    if (conn.fd < 0) {
        fprintf(stderr, "niri-float-ctl: failed to connect to NIRI_SOCKET (%s)\n", niri_sock);
        return 1;
    }

    int rc;
    if (do_float) {
        rc = cmd_float(&conn);
    } else if (do_float_hide) {
        rc = cmd_float_hide(&conn);
    } else if (do_scratchpad_toggle) {
        rc = cmd_scratchpad_toggle(&conn);
    } else {
        rc = cmd_scratchpad_hide(&conn);
    }
    conn_close(&conn);
    return rc;
}
