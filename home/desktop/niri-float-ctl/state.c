#define _POSIX_C_SOURCE 200809L

#include "state.h"

#include <errno.h>
#include <fcntl.h>
#include <jansson.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

void parked_list_free(parked_list_t *list) {
    free(list->items);
    list->items = NULL;
    list->len = 0;
    list->cap = 0;
}

bool parked_list_set(parked_list_t *list, uint64_t id, uint64_t ws_id) {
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

void parked_list_remove(parked_list_t *list, uint64_t id) {
    for (size_t i = 0; i < list->len; i++) {
        if (list->items[i].id == id) {
            if (i + 1 < list->len) {
                memmove(&list->items[i], &list->items[i + 1], (list->len - i - 1) * sizeof(list->items[0]));
            }
            list->len--;
            return;
        }
    }
}

int local_state_lock(const char *path) {
    char lock_path[PATH_MAX];
    int n = snprintf(lock_path, sizeof(lock_path), "%s.lock", path);
    if (n <= 0 || (size_t)n >= sizeof(lock_path)) {
        fprintf(stderr, "niri-float-ctl: state lock path too long: %s\n", path);
        return -1;
    }
    int fd = open(lock_path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0600);
    if (fd < 0) {
        fprintf(stderr, "niri-float-ctl: failed to open state lock %s: %s\n", lock_path, strerror(errno));
        return -1;
    }
    struct flock fl = {
        .l_type = F_WRLCK,
        .l_whence = SEEK_SET,
        .l_start = 0,
        .l_len = 0,
    };
    while (fcntl(fd, F_SETLKW, &fl) < 0) {
        if (errno == EINTR) {
            continue;
        }
        fprintf(stderr, "niri-float-ctl: failed to lock state %s: %s\n", lock_path, strerror(errno));
        close(fd);
        return -1;
    }
    return fd;
}

void local_state_unlock(int lock_fd) {
    if (lock_fd >= 0) {
        close(lock_fd);
    }
}

static bool load_id_array(json_t *obj, const char *key, id_list_t *out) {
    json_t *arr = json_object_get(obj, key);
    if (!arr) {
        return true;
    }
    if (!json_is_array(arr)) {
        return false;
    }
    size_t idx;
    json_t *val;
    json_array_foreach(arr, idx, val) {
        if (!json_is_integer(val) || json_integer_value(val) < 0) {
            return false;
        }
        if (!id_list_push(out, (uint64_t)json_integer_value(val))) {
            return false;
        }
    }
    return true;
}

static bool load_parked_array(json_t *obj, parked_list_t *out) {
    json_t *arr = json_object_get(obj, "parked_floats");
    if (!arr) {
        return true;
    }
    if (!json_is_array(arr)) {
        return false;
    }
    size_t idx;
    json_t *entry;
    json_array_foreach(arr, idx, entry) {
        if (!json_is_object(entry)) {
            return false;
        }
        json_t *jid = json_object_get(entry, "id");
        json_t *jws = json_object_get(entry, "ws");
        if (!json_is_integer(jid) || !json_is_integer(jws)) {
            return false;
        }
        json_int_t idv = json_integer_value(jid);
        json_int_t wsv = json_integer_value(jws);
        if (idv < 0 || wsv < 0) {
            return false;
        }
        if (!parked_list_set(out, (uint64_t)idv, (uint64_t)wsv)) {
            return false;
        }
    }
    return true;
}

state_load_status_t local_state_load(const char *path, local_state_t *st) {
    memset(st, 0, sizeof(*st));
    FILE *fp = fopen(path, "r");
    if (!fp) {
        if (errno == ENOENT) {
            return STATE_LOAD_MISSING;
        }
        fprintf(stderr, "niri-float-ctl: failed to read state file %s: %s\n", path, strerror(errno));
        return STATE_LOAD_ERR;
    }

    json_error_t jerr;
    json_t *root = json_loadf(fp, 0, &jerr);
    (void)fclose(fp);
    if (!root) {
        fprintf(stderr, "niri-float-ctl: corrupt state file %s: %s\n", path, jerr.text);
        return STATE_LOAD_ERR;
    }
    if (!json_is_object(root)) {
        json_decref(root);
        fprintf(stderr, "niri-float-ctl: invalid state file %s: expected JSON object\n", path);
        return STATE_LOAD_ERR;
    }
    if (!load_id_array(root, "floated_ids", &st->floated_ids) ||
        !load_id_array(root, "hidden_ids", &st->hidden_ids) ||
        !load_parked_array(root, &st->parked_floats)) {
        json_decref(root);
        local_state_free(st);
        fprintf(stderr, "niri-float-ctl: corrupt state file %s: malformed state field\n", path);
        return STATE_LOAD_ERR;
    }
    json_decref(root);
    return STATE_LOAD_OK;
}

static json_t *build_pruned_id_array(const id_list_t *src, const win_list_t *live_wins) {
    json_t *arr = json_array();
    if (!arr) {
        return NULL;
    }
    for (size_t i = 0; i < src->len; i++) {
        if (!live_wins || win_list_find(live_wins, src->items[i]) != NULL) {
            json_t *num = json_integer((json_int_t)src->items[i]);
            if (!num || json_array_append_new(arr, num) != 0) {
                json_decref(arr);
                return NULL;
            }
        }
    }
    return arr;
}

static json_t *build_pruned_parked_array(const parked_list_t *src, const win_list_t *live_wins) {
    json_t *arr = json_array();
    if (!arr) {
        return NULL;
    }
    for (size_t i = 0; i < src->len; i++) {
        if (!live_wins || win_list_find(live_wins, src->items[i].id) != NULL) {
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
            if (json_object_set_new(entry, "id", jid) != 0) {
                json_decref(jws);
                json_decref(entry);
                json_decref(arr);
                return NULL;
            }
            if (json_object_set_new(entry, "ws", jws) != 0) {
                json_decref(entry);
                json_decref(arr);
                return NULL;
            }
            if (json_array_append_new(arr, entry) != 0) {
                json_decref(arr);
                return NULL;
            }
        }
    }
    return arr;
}

bool local_state_save(const char *path, const local_state_t *st, const win_list_t *live_wins) {
    char tmp_path[PATH_MAX];
    int n = snprintf(tmp_path, sizeof(tmp_path), "%s.tmp.XXXXXX", path);
    if (n <= 0 || (size_t)n >= sizeof(tmp_path)) {
        fprintf(stderr, "niri-float-ctl: state path too long: %s\n", path);
        return false;
    }

    json_t *root = json_object();
    json_t *jfloated = build_pruned_id_array(&st->floated_ids, live_wins);
    json_t *jhidden = build_pruned_id_array(&st->hidden_ids, live_wins);
    json_t *jparked = build_pruned_parked_array(&st->parked_floats, live_wins);
    if (!root || !jfloated || !jhidden || !jparked) {
        if (root) json_decref(root);
        if (jfloated) json_decref(jfloated);
        if (jhidden) json_decref(jhidden);
        if (jparked) json_decref(jparked);
        return false;
    }

    if (json_object_set_new(root, "floated_ids", jfloated) != 0) {
        json_decref(jhidden);
        json_decref(jparked);
        json_decref(root);
        return false;
    }
    if (json_object_set_new(root, "hidden_ids", jhidden) != 0) {
        json_decref(jparked);
        json_decref(root);
        return false;
    }
    if (json_object_set_new(root, "parked_floats", jparked) != 0) {
        json_decref(root);
        return false;
    }

    int fd = mkstemp(tmp_path);
    if (fd < 0) {
        fprintf(stderr, "niri-float-ctl: failed to stage state file %s: %s\n", path, strerror(errno));
        json_decref(root);
        return false;
    }
    (void)fchmod(fd, 0600);
    FILE *fp = fdopen(fd, "w");
    if (!fp) {
        fprintf(stderr, "niri-float-ctl: failed to open staged state file: %s\n", strerror(errno));
        close(fd);
        (void)unlink(tmp_path);
        json_decref(root);
        return false;
    }

    int rc = json_dumpf(root, fp, JSON_COMPACT);
    int flush_rc = (rc == 0) ? fflush(fp) : -1;
    int sync_rc = (flush_rc == 0) ? fsync(fileno(fp)) : -1;
    int close_rc = fclose(fp);
    json_decref(root);
    if (rc == 0 && flush_rc == 0 && sync_rc == 0 && close_rc == 0) {
        if (rename(tmp_path, path) == 0) {
            return true;
        }
        fprintf(stderr, "niri-float-ctl: failed to commit state file %s: %s\n", path, strerror(errno));
    } else {
        fprintf(stderr, "niri-float-ctl: failed to write state file %s\n", path);
    }
    (void)unlink(tmp_path);
    return false;
}

void local_state_free(local_state_t *st) {
    id_list_free(&st->floated_ids);
    id_list_free(&st->hidden_ids);
    parked_list_free(&st->parked_floats);
}
