#define _POSIX_C_SOURCE 200809L

#include "state.h"

#include <jansson.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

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

void local_state_load(const char *path, local_state_t *st) {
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

void local_state_save(const char *path, const local_state_t *st, const win_list_t *live_wins) {
    char tmp_path[PATH_MAX];
    int n = snprintf(tmp_path, sizeof(tmp_path), "%s.tmp.XXXXXX", path);
    if (n <= 0 || (size_t)n >= sizeof(tmp_path)) {
        return;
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
        return;
    }

    json_object_set_new(root, "floated_ids", jfloated);
    json_object_set_new(root, "hidden_ids", jhidden);
    json_object_set_new(root, "parked_floats", jparked);

    int fd = mkstemp(tmp_path);
    if (fd < 0) {
        json_decref(root);
        return;
    }
    (void)fchmod(fd, 0600);
    FILE *fp = fdopen(fd, "w");
    if (!fp) {
        close(fd);
        (void)unlink(tmp_path);
        json_decref(root);
        return;
    }

    int rc = json_dumpf(root, fp, JSON_COMPACT);
    int close_rc = fclose(fp);
    json_decref(root);
    if (rc == 0 && close_rc == 0) {
        if (rename(tmp_path, path) != 0) {
            (void)unlink(tmp_path);
        }
    } else {
        (void)unlink(tmp_path);
    }
}

void local_state_free(local_state_t *st) {
    id_list_free(&st->floated_ids);
    id_list_free(&st->hidden_ids);
    parked_list_free(&st->parked_floats);
}
