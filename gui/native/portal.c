#include <stddef.h>
#include <stdint.h>

#define BLOOT_PORTAL_PENDING   0
#define BLOOT_PORTAL_CANCELLED (-1)
#define BLOOT_PORTAL_FAILED    (-2)

#ifdef __linux__
#include <dbus/dbus.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define PORTAL_NAME    "org.freedesktop.portal.Desktop"
#define PORTAL_PATH    "/org/freedesktop/portal/desktop"
#define PORTAL_REQUEST "org.freedesktop.portal.Request"
#define PORTAL_CHOOSER "org.freedesktop.portal.FileChooser"
#define PORTAL_SETTINGS "org.freedesktop.portal.Settings"

static struct {
    DBusConnection *bus;
    dbus_uint32_t call_serial;
    char request[512];
} g_dialog;

static uint32_t g_token_seq = 0u;

static DBusConnection *bus_open(void) {
    DBusConnection *bus = dbus_bus_get_private(DBUS_BUS_SESSION, NULL);
    if (bus) dbus_connection_set_exit_on_disconnect(bus, FALSE);
    return bus;
}

static void bus_close(DBusConnection *bus) {
    dbus_connection_close(bus);
    dbus_connection_unref(bus);
}

static void dialog_end(void) {
    if (g_dialog.bus) bus_close(g_dialog.bus);
    memset(&g_dialog, 0, sizeof g_dialog);
}

static char *text_dup(const uint8_t *text, size_t len) {
    char *copy = (char *)malloc(len + 1u);
    if (!copy) return NULL;
    if (len > 0u && text != NULL) memcpy(copy, text, len);
    copy[len] = '\0';
    return copy;
}

static void option_open(DBusMessageIter *dict, DBusMessageIter *entry, DBusMessageIter *value,
                        const char *key, const char *signature) {
    dbus_message_iter_open_container(dict, DBUS_TYPE_DICT_ENTRY, NULL, entry);
    dbus_message_iter_append_basic(entry, DBUS_TYPE_STRING, &key);
    dbus_message_iter_open_container(entry, DBUS_TYPE_VARIANT, signature, value);
}

static void option_close(DBusMessageIter *dict, DBusMessageIter *entry, DBusMessageIter *value) {
    dbus_message_iter_close_container(entry, value);
    dbus_message_iter_close_container(dict, entry);
}

static void option_string(DBusMessageIter *dict, const char *key, const char *text) {
    DBusMessageIter entry, value;
    option_open(dict, &entry, &value, key, "s");
    dbus_message_iter_append_basic(&value, DBUS_TYPE_STRING, &text);
    option_close(dict, &entry, &value);
}

static void option_bool(DBusMessageIter *dict, const char *key, bool flag) {
    DBusMessageIter entry, value;
    dbus_bool_t b = flag ? TRUE : FALSE;
    option_open(dict, &entry, &value, key, "b");
    dbus_message_iter_append_basic(&value, DBUS_TYPE_BOOLEAN, &b);
    option_close(dict, &entry, &value);
}

static void option_path(DBusMessageIter *dict, const char *key, const char *path) {
    DBusMessageIter entry, value, bytes;
    option_open(dict, &entry, &value, key, "ay");
    dbus_message_iter_open_container(&value, DBUS_TYPE_ARRAY, "y", &bytes);
    dbus_message_iter_append_fixed_array(&bytes, DBUS_TYPE_BYTE, &path, (int)strlen(path) + 1);
    dbus_message_iter_close_container(&value, &bytes);
    option_close(dict, &entry, &value);
}

static void option_single_filter(DBusMessageIter *dict, const char *name, const char *glob) {
    DBusMessageIter entry, value, filters, filter, globs, item;
    dbus_uint32_t kind = 0u;
    option_open(dict, &entry, &value, "filters", "a(sa(us))");
    dbus_message_iter_open_container(&value, DBUS_TYPE_ARRAY, "(sa(us))", &filters);
    dbus_message_iter_open_container(&filters, DBUS_TYPE_STRUCT, NULL, &filter);
    dbus_message_iter_append_basic(&filter, DBUS_TYPE_STRING, &name);
    dbus_message_iter_open_container(&filter, DBUS_TYPE_ARRAY, "(us)", &globs);
    dbus_message_iter_open_container(&globs, DBUS_TYPE_STRUCT, NULL, &item);
    dbus_message_iter_append_basic(&item, DBUS_TYPE_UINT32, &kind);
    dbus_message_iter_append_basic(&item, DBUS_TYPE_STRING, &glob);
    dbus_message_iter_close_container(&globs, &item);
    dbus_message_iter_close_container(&filter, &globs);
    dbus_message_iter_close_container(&filters, &filter);
    dbus_message_iter_close_container(&value, &filters);
    option_close(dict, &entry, &value);
}

static bool request_watch(DBusConnection *bus, const char *token) {
    const char *unique = dbus_bus_get_unique_name(bus);
    if (!unique || unique[0] != ':') return false;
    char sender[256];
    size_t n = 0u;
    for (const char *p = unique + 1; *p && n + 1u < sizeof sender; p++) {
        sender[n++] = (*p == '.') ? '_' : *p;
    }
    sender[n] = '\0';
    snprintf(g_dialog.request, sizeof g_dialog.request, PORTAL_PATH "/request/%s/%s", sender, token);
    DBusError error = DBUS_ERROR_INIT;
    dbus_bus_add_match(bus, "type='signal',interface='" PORTAL_REQUEST "',member='Response'", &error);
    if (!dbus_error_is_set(&error)) {
        dbus_bus_add_match(bus, "type='signal',sender='org.freedesktop.DBus',member='NameOwnerChanged',arg0='" PORTAL_NAME "'", &error);
    }
    bool ok = !dbus_error_is_set(&error);
    dbus_error_free(&error);
    return ok;
}

int32_t bloot_portal_start_open(
    int32_t directory,
    const uint8_t *title, size_t title_len,
    const uint8_t *accept, size_t accept_len,
    const uint8_t *filter_name, size_t filter_name_len,
    const uint8_t *filter_glob, size_t filter_glob_len,
    const uint8_t *folder, size_t folder_len
) {
    if (g_dialog.bus) return BLOOT_PORTAL_FAILED;
    g_dialog.bus = bus_open();
    if (!g_dialog.bus) return BLOOT_PORTAL_FAILED;

    char *c_title = text_dup(title, title_len);
    char *c_accept = text_dup(accept, accept_len);
    char *c_fname = text_dup(filter_name, filter_name_len);
    char *c_fglob = text_dup(filter_glob, filter_glob_len);
    char *c_folder = text_dup(folder, folder_len);

    bool ok = false;
    if (c_title && c_accept && c_fname && c_fglob && c_folder) {
        char token[64];
        g_token_seq += 1u;
        snprintf(token, sizeof token, "bloot_pick_%u", g_token_seq);
        if (request_watch(g_dialog.bus, token)) {
            DBusMessage *call = dbus_message_new_method_call(PORTAL_NAME, PORTAL_PATH, PORTAL_CHOOSER, "OpenFile");
            if (call) {
                const char *parent = "";
                DBusMessageIter args, options;
                dbus_message_iter_init_append(call, &args);
                dbus_message_iter_append_basic(&args, DBUS_TYPE_STRING, &parent);
                dbus_message_iter_append_basic(&args, DBUS_TYPE_STRING, &c_title);
                dbus_message_iter_open_container(&args, DBUS_TYPE_ARRAY, "{sv}", &options);
                option_string(&options, "handle_token", token);
                if (c_accept[0] != '\0') option_string(&options, "accept_label", c_accept);
                if (directory != 0) {
                    option_bool(&options, "directory", true);
                } else if (c_fglob[0] != '\0') {
                    option_single_filter(&options, c_fname[0] != '\0' ? c_fname : "Files", c_fglob);
                }
                if (c_folder[0] != '\0') option_path(&options, "current_folder", c_folder);
                dbus_message_iter_close_container(&args, &options);
                ok = dbus_connection_send(g_dialog.bus, call, &g_dialog.call_serial) != FALSE;
                dbus_message_unref(call);
                if (ok) dbus_connection_flush(g_dialog.bus);
            }
        }
    }

    free(c_title);
    free(c_accept);
    free(c_fname);
    free(c_fglob);
    free(c_folder);

    if (ok) return BLOOT_PORTAL_PENDING;
    dialog_end();
    return BLOOT_PORTAL_FAILED;
}

static int64_t response_read(DBusMessage *message, uint8_t *out, size_t cap) {
    DBusMessageIter args, dict;
    dbus_uint32_t code = 2u;
    if (!dbus_message_has_signature(message, "ua{sv}")) return BLOOT_PORTAL_FAILED;
    dbus_message_iter_init(message, &args);
    dbus_message_iter_get_basic(&args, &code);
    if (code == 1u) return BLOOT_PORTAL_CANCELLED;
    if (code != 0u) return BLOOT_PORTAL_FAILED;
    dbus_message_iter_next(&args);
    for (dbus_message_iter_recurse(&args, &dict);
         dbus_message_iter_get_arg_type(&dict) == DBUS_TYPE_DICT_ENTRY;
         dbus_message_iter_next(&dict)) {
        DBusMessageIter entry, value, uris;
        const char *key = NULL;
        const char *uri = NULL;
        dbus_message_iter_recurse(&dict, &entry);
        dbus_message_iter_get_basic(&entry, &key);
        if (!key || strcmp(key, "uris") != 0) continue;
        dbus_message_iter_next(&entry);
        dbus_message_iter_recurse(&entry, &value);
        if (dbus_message_iter_get_arg_type(&value) != DBUS_TYPE_ARRAY ||
            dbus_message_iter_get_element_type(&value) != DBUS_TYPE_STRING) break;
        dbus_message_iter_recurse(&value, &uris);
        if (dbus_message_iter_get_arg_type(&uris) != DBUS_TYPE_STRING) break;
        dbus_message_iter_get_basic(&uris, &uri);
        if (!uri) break;
        size_t len = strlen(uri);
        if (len == 0u || len > cap) break;
        memcpy(out, uri, len);
        return (int64_t)len;
    }
    return BLOOT_PORTAL_FAILED;
}

static int64_t dialog_handle(DBusMessage *message, uint8_t *out, size_t cap) {
    int type = dbus_message_get_type(message);
    if (type == DBUS_MESSAGE_TYPE_ERROR && dbus_message_get_reply_serial(message) == g_dialog.call_serial) {
        return BLOOT_PORTAL_FAILED;
    }
    if (type != DBUS_MESSAGE_TYPE_SIGNAL) return BLOOT_PORTAL_PENDING;
    if (dbus_message_is_signal(message, PORTAL_REQUEST, "Response") &&
        dbus_message_has_path(message, g_dialog.request)) {
        return response_read(message, out, cap);
    }
    if (dbus_message_is_signal(message, DBUS_INTERFACE_DBUS, "NameOwnerChanged")) {
        const char *name = NULL, *old_owner = NULL, *new_owner = NULL;
        if (dbus_message_get_args(message, NULL,
                                  DBUS_TYPE_STRING, &name,
                                  DBUS_TYPE_STRING, &old_owner,
                                  DBUS_TYPE_STRING, &new_owner,
                                  DBUS_TYPE_INVALID) &&
            name && strcmp(name, PORTAL_NAME) == 0 && old_owner && *old_owner) {
            return BLOOT_PORTAL_FAILED;
        }
    }
    return BLOOT_PORTAL_PENDING;
}

int64_t bloot_portal_poll(uint8_t *out, size_t cap) {
    if (!g_dialog.bus) return BLOOT_PORTAL_FAILED;
    int64_t result = BLOOT_PORTAL_PENDING;
    if (!dbus_connection_read_write(g_dialog.bus, 0)) result = BLOOT_PORTAL_FAILED;
    DBusMessage *message = NULL;
    while (result == BLOOT_PORTAL_PENDING && (message = dbus_connection_pop_message(g_dialog.bus))) {
        result = dialog_handle(message, out, cap);
        dbus_message_unref(message);
    }
    if (result != BLOOT_PORTAL_PENDING) dialog_end();
    return result;
}

void bloot_portal_cancel(void) {
    if (!g_dialog.bus) return;
    DBusMessage *call = dbus_message_new_method_call(PORTAL_NAME, g_dialog.request, PORTAL_REQUEST, "Close");
    if (call) {
        dbus_message_set_no_reply(call, TRUE);
        dbus_connection_send(g_dialog.bus, call, NULL);
        dbus_connection_flush(g_dialog.bus);
        dbus_message_unref(call);
    }
    dialog_end();
}

int32_t bloot_portal_color_scheme(void) {
    DBusConnection *bus = bus_open();
    if (!bus) return 0;
    int32_t scheme = 0;
    DBusMessage *call = dbus_message_new_method_call(PORTAL_NAME, PORTAL_PATH, PORTAL_SETTINGS, "Read");
    if (call) {
        const char *ns = "org.freedesktop.appearance";
        const char *key = "color-scheme";
        dbus_message_append_args(call,
                                 DBUS_TYPE_STRING, &ns,
                                 DBUS_TYPE_STRING, &key,
                                 DBUS_TYPE_INVALID);
        DBusMessage *reply = dbus_connection_send_with_reply_and_block(bus, call, 350, NULL);
        dbus_message_unref(call);
        if (reply) {
            DBusMessageIter args, outer, inner;
            if (dbus_message_iter_init(reply, &args) &&
                dbus_message_iter_get_arg_type(&args) == DBUS_TYPE_VARIANT) {
                dbus_message_iter_recurse(&args, &outer);
                if (dbus_message_iter_get_arg_type(&outer) == DBUS_TYPE_VARIANT) {
                    dbus_message_iter_recurse(&outer, &inner);
                    if (dbus_message_iter_get_arg_type(&inner) == DBUS_TYPE_UINT32) {
                        dbus_uint32_t v = 0u;
                        dbus_message_iter_get_basic(&inner, &v);
                        scheme = (int32_t)v;
                    }
                } else if (dbus_message_iter_get_arg_type(&outer) == DBUS_TYPE_UINT32) {
                    dbus_uint32_t v = 0u;
                    dbus_message_iter_get_basic(&outer, &v);
                    scheme = (int32_t)v;
                }
            }
            dbus_message_unref(reply);
        }
    }
    bus_close(bus);
    return scheme;
}

#else

int32_t bloot_portal_start_open(
    int32_t directory,
    const uint8_t *title, size_t title_len,
    const uint8_t *accept, size_t accept_len,
    const uint8_t *filter_name, size_t filter_name_len,
    const uint8_t *filter_glob, size_t filter_glob_len,
    const uint8_t *folder, size_t folder_len
) {
    (void)directory; (void)title; (void)title_len; (void)accept; (void)accept_len;
    (void)filter_name; (void)filter_name_len; (void)filter_glob; (void)filter_glob_len;
    (void)folder; (void)folder_len;
    return BLOOT_PORTAL_FAILED;
}

int64_t bloot_portal_poll(uint8_t *out, size_t cap) {
    (void)out; (void)cap;
    return BLOOT_PORTAL_FAILED;
}

void bloot_portal_cancel(void) {}

int32_t bloot_portal_color_scheme(void) { return 0; }

#endif
