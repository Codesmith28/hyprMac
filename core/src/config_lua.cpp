// Lua configuration loader: hm_config_load_file / hm_config_load_string.
//
// The user's init.lua runs in a sandboxed Lua 5.4 state:
//   * custom allocator capped at kMemLimit bytes;
//   * only base, string, math and table libraries;
//   * dofile/loadfile/load/require/collectgarbage removed, print is a no-op;
//   * a LUA_MASKCOUNT hook aborts after ~kInstrLimit VM instructions, and
//     pcall is wrapped so the abort cannot be swallowed by the script (xpcall is removed);
//   * table.move is removed, and the string pattern, string.rep and table functions that can loop
//     in C are wrapped (see lua_sandbox.cpp).
//
// After the chunk runs, the global `config` table is checked against a strict
// schema (unknown keys and wrong types are errors) using raw accesses only, so
// no script code (metamethods) runs during the walk. Finally hypr::validate.
//
// Lua is compiled as C and reports errors with longjmp. Every C function that
// Lua may unwind through (hook, pcall wrappers, setup) therefore keeps only
// trivially destructible locals.
#include "config_schema.hpp"
#include "lua_sandbox.hpp"

#include "hypr/config.hpp"
#include "hypr/hypr_core.h"
#include "hypr/keyspec.hpp"
#include "hypr/rules.hpp"

#include <sys/stat.h>

#include <algorithm>
#include <cerrno>
#include <cstdio>
#include <cstring>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

namespace {

using namespace hypr::lua;

constexpr size_t kMaxSourceBytes = 256u * 1024u;  // 256 KB

// ---------- error helpers ----------

void write_err(char *err, size_t cap, const std::string &msg) {
    if (err == nullptr || cap == 0) return;
    size_t n = std::min(msg.size(), cap - 1);
    std::memcpy(err, msg.data(), n);
    err[n] = '\0';
}

std::string replace_all(std::string s, std::string_view from, std::string_view to) {
    size_t pos = 0;
    while ((pos = s.find(from, pos)) != std::string::npos) {
        s.replace(pos, from.size(), to);
        pos += to.size();
    }
    return s;
}

// Turn a Lua error message (which uses kChunkTag as its chunk name) into
// "<path>:<line>: msg", or "<path>: msg" when Lua did not attach a position.
std::string format_lua_message(std::string msg, const std::string &path) {
    msg = replace_all(std::move(msg), kChunkTag, path);
    if (msg.compare(0, path.size() + 1, path + ":") == 0) return msg;
    return path + ": " + msg;
}

// Reads the error object at the top of the stack without calling any API
// that could allocate (lua_tostring would convert numbers in place).
std::string error_object_text(lua_State *L) {
    switch (lua_type(L, -1)) {
    case LUA_TSTRING: {
        size_t len = 0;
        const char *s = lua_tolstring(L, -1, &len);
        return std::string(s, len);
    }
    case LUA_TNUMBER:
        if (lua_isinteger(L, -1)) return std::to_string(lua_tointeger(L, -1));
        {
            char buf[64];
            std::snprintf(buf, sizeof buf, "%.14g", static_cast<double>(lua_tonumber(L, -1)));
            return buf;
        }
    default:
        return std::string("(error object is a ") + luaL_typename(L, -1) + " value)";
    }
}

// Protected part of the schema read: lua_pushstring may allocate, so the
// global lookup runs under pcall; the result table is left for the C++ walk.
int fetch_config(lua_State *L) {
    lua_rawgeti(L, LUA_REGISTRYINDEX, LUA_RIDX_GLOBALS);
    lua_pushliteral(L, "config");
    lua_rawget(L, -2);
    return 1;
}

// The script's string for one `keys.<name>` entry, if it set one.
struct KeyText {
    const hypr::KeyBinding *binding;
    std::optional<std::string> text;
};

// Grammar + cross-field validation of config.keys. Messages carry their "keys.<name>:" prefix.
std::string parse_keys(const std::vector<KeyText> &texts, hypr::Keys *out) {
    bool move_desktop_set = false, window_switcher_set = false;
    for (const KeyText &kt : texts) {
        if (!kt.text.has_value()) continue;
        hypr::Chord c;
        std::string e = hypr::parse_chord(*kt.text, !kt.binding->modifiers_only, c);
        if (!e.empty()) return std::string("keys.") + kt.binding->name + ": " + e;
        out->*(kt.binding->chord) = c;
        move_desktop_set |= kt.binding->chord == &hypr::Keys::move_desktop;
        window_switcher_set |= kt.binding->chord == &hypr::Keys::window_switcher;
    }
    if (out->prefix.mods != 0) {
        if (out->prefix.mods != (hypr::kModAlt | hypr::kModShift)) {
            return "keys.prefix: prefix is hardcoded to Option+Shift ('opt shift' / 'alt+shift') for native macOS safety and cannot be changed";
        }
    }
    std::string e = hypr::validate_keys(*out);
    // A config older than a shortcut may already use its default: leave that one unbound then.
    const std::pair<hypr::Chord hypr::Keys::*, bool> newer[] = {
        {&hypr::Keys::move_desktop, move_desktop_set}, {&hypr::Keys::window_switcher, window_switcher_set}};
    for (const auto &[chord, set] : newer) {
        if (e.empty() || set) continue;
        const hypr::Chord was = out->*chord;
        out->*chord = {};
        std::string without = hypr::validate_keys(*out);
        if (without == e) out->*chord = was;  // not involved
        e = std::move(without);
    }
    return e;
}

// Checks every title pattern. On failure `needle` is the offending pattern (for the line lookup).
std::string validate_title_rules(const hypr::Rules &rules, std::string *needle) {
    const struct { const char *name; const std::vector<std::string> *list; } sets[] = {
        {"float_title", &rules.float_title}, {"ignore_title", &rules.ignore_title}};
    for (const auto &set : sets) {
        for (size_t i = 0; i < set.list->size(); ++i) {
            std::string e = hypr::validate_title_pattern((*set.list)[i]);
            if (e.empty()) continue;
            *needle = (*set.list)[i];
            return std::string("config.rules.") + set.name + "[" + std::to_string(i + 1) + "]: " + e;
        }
    }
    return "";
}

// 1-based line of the first source line containing `needle` as written (or with doubled backslashes,
// as in a Lua string literal), else of the key name when `needle` is a rule key, else 0.
int find_line(const char *src, size_t len, const std::string &needle) {
    const std::string text(src, len);
    auto line_of = [&](size_t at) {
        return 1 + static_cast<int>(std::count(text.begin(), text.begin() + static_cast<std::ptrdiff_t>(at), '\n'));
    };
    for (const std::string &c : {needle, replace_all(needle, "\\", "\\\\")}) {
        size_t at = text.find(c);
        if (at != std::string::npos) return line_of(at);
    }
    for (const char *key : {"float_title", "ignore_title"}) {
        size_t at = text.find(key);
        if (at != std::string::npos) return line_of(at);
    }
    return 0;
}

std::string too_large_message(const std::string &path, size_t bytes) {
    return path + ": config file too large (" + std::to_string(bytes) + " bytes, max " +
           std::to_string(kMaxSourceBytes) + ")";
}

// Message for a chunk that failed to load or run: time limit, memory limit, or the script's own error.
std::string script_error_message(lua_State *L, int rc, const Sandbox &sb, const std::string &path) {
    if (sb.tripped) return format_lua_message(sb.timeout_msg[0] ? sb.timeout_msg : kTimeoutMsg, path);
    std::string text = error_object_text(L);
    if ((rc == LUA_ERRMEM || sb.alloc_refused) && text.find("not enough memory") != std::string::npos)
        return path + ": configuration used too much memory (limit " + std::to_string(kMemLimit / (1024 * 1024)) +
               " MB)";
    return format_lua_message(std::move(text), path);
}

// Reads the `config` table at the top of the stack into cfg/extras. Returns "" or the first error
// (schema first, then the key grammar).
std::string read_config(lua_State *L, hypr::Config &cfg, hypr::Extras &extras) {
    std::vector<KeyText> key_texts;
    for (const hypr::KeyBinding &b : hypr::kBindingKeys) key_texts.push_back({&b, std::nullopt});
    for (const hypr::KeyBinding &a : hypr::kActionKeys) key_texts.push_back({&a, std::nullopt});

    std::string message;
    if (!lua_isnil(L, -1)) {
        if (lua_type(L, -1) != LUA_TTABLE) {
            message = std::string("config must be a table, got ") + luaL_typename(L, -1);
        } else {
            std::vector<Field> key_fields;
            for (KeyText &kt : key_texts) key_fields.push_back(str_field(kt.binding->name, &kt.text));
            std::vector<Field> schema = {
                table_field("gaps", {num_field("inner", &cfg.inner_gap), num_field("outer", &cfg.outer_gap)}),
                num_field("split_ratio", &cfg.split_ratio),
                num_field("resize_step", &cfg.resize_step),
                table_field("float", {num_field("min_width", &cfg.float_min_w), num_field("min_height", &cfg.float_min_h)}),
                table_field("keys", std::move(key_fields)),
                table_field("rules", {list_field("ignore", &extras.rules.ignore), list_field("float", &extras.rules.float_),
                                      list_field("float_title", &extras.rules.float_title),
                                      list_field("ignore_title", &extras.rules.ignore_title),
                                      desktop_field("desktop", &extras.rules.desktop)}),
                bool_field("osd_popup", &extras.osd_popup),
                bool_field("smart_gaps", &extras.smart_gaps),
                bool_field("focus_follows_mouse", &extras.focus_follows_mouse),
                displays_field("displays", &extras.displays),
            };
            message = check_table(L, "config", schema);
        }
    }
    if (message.empty()) message = parse_keys(key_texts, &extras.keys);
    return message;
}

hm_status run(const char *src, size_t len, const std::string &path, hm_config *inout, hypr::Extras *extras_out,
              char *err, size_t err_cap) {
    if (len > kMaxSourceBytes) {
        write_err(err, err_cap, too_large_message(path, len));
        return HM_ERR_CONFIG;
    }

    Sandbox sb;
    lua_State *L = lua_newstate(sandbox_alloc, &sb);
    if (L == nullptr) {
        write_err(err, err_cap, path + ": cannot create Lua state");
        return HM_ERR_CONFIG;
    }
    StateCloser closer{L, &sb};

    lua_pushcfunction(L, setup_state);
    if (lua_pcall(L, 0, 0, 0) != LUA_OK) {
        write_err(err, err_cap, path + ": cannot initialise Lua sandbox");
        return HM_ERR_CONFIG;
    }
    arm_hook(L);

    std::string chunkname = std::string("=") + kChunkTag;
    int rc = luaL_loadbufferx(L, src, len, chunkname.c_str(), "t");
    if (rc == LUA_OK) rc = lua_pcall(L, 0, 0, 0);
    // The hook stays armed: fetch_config below may trigger a GC step.
    if (rc != LUA_OK) {
        write_err(err, err_cap, script_error_message(L, rc, sb, path));
        return HM_ERR_CONFIG;
    }

    // Give the walk some headroom in case the script exhausted the budget.
    sb.limit = kMemLimit + 256 * 1024;
    lua_settop(L, 0);
    lua_pushcfunction(L, fetch_config);
    if (lua_pcall(L, 0, 1, 0) != LUA_OK) {
        write_err(err, err_cap, path + ": configuration used too much memory");
        return HM_ERR_CONFIG;
    }

    hypr::Config cfg;  // missing keys take built-in defaults
    hypr::Extras extras;
    std::string message = read_config(L, cfg, extras);
    if (message.empty()) message = hypr::validate(cfg);
    std::string needle;  // text to locate in the source for a "<path>:<line>:" prefix
    if (message.empty()) message = validate_title_rules(extras.rules, &needle);
    if (!message.empty()) {
        const int line = needle.empty() ? 0 : find_line(src, len, needle);
        write_err(err, err_cap, path + (line > 0 ? ":" + std::to_string(line) : std::string()) + ": " + message);
        return HM_ERR_CONFIG;
    }
    *inout = cfg.to_c();
    if (extras_out != nullptr) *extras_out = std::move(extras);
    return HM_OK;
}

}  // namespace

extern "C" hm_status hm_config_load_string(const char *lua_source, const char *chunk_name, hm_config *inout,
                                           char *err, size_t err_cap) {
    if (lua_source == nullptr || inout == nullptr) {
        write_err(err, err_cap, "invalid argument: null source or config");
        return HM_ERR_INVALID_ARGUMENT;
    }
    try {
        std::string path = (chunk_name != nullptr && *chunk_name) ? chunk_name : "<string>";
        return run(lua_source, std::strlen(lua_source), path, inout, nullptr, err, err_cap);
    } catch (...) {
        write_err(err, err_cap, "internal error while loading configuration");
        return HM_ERR_INTERNAL;
    }
}

namespace {

hm_status load_file_impl(const char *path, hm_config *inout, hypr::Extras *extras_out, char *err, size_t err_cap) {
    if (path == nullptr || inout == nullptr) {
        write_err(err, err_cap, "invalid argument: null path or config");
        return HM_ERR_INVALID_ARGUMENT;
    }
    try {
        std::string p = path;
        struct stat st {};
        if (::stat(path, &st) != 0) {
            if (errno == ENOENT || errno == ENOTDIR)
                write_err(err, err_cap, p + ": config file not found");
            else
                write_err(err, err_cap, p + ": cannot read config file: " + std::strerror(errno));
            return HM_ERR_CONFIG;
        }
        if (S_ISDIR(st.st_mode)) {
            write_err(err, err_cap, p + ": is a directory, not a config file");
            return HM_ERR_CONFIG;
        }
        if (!S_ISREG(st.st_mode)) {
            write_err(err, err_cap, p + ": not a regular file");
            return HM_ERR_CONFIG;
        }
        if (static_cast<size_t>(st.st_size) > kMaxSourceBytes) {
            write_err(err, err_cap, too_large_message(p, static_cast<size_t>(st.st_size)));
            return HM_ERR_CONFIG;
        }
        FILE *f = std::fopen(path, "rb");
        if (f == nullptr) {
            if (errno == ENOENT)
                write_err(err, err_cap, p + ": config file not found");
            else
                write_err(err, err_cap, p + ": cannot open config file: " + std::strerror(errno));
            return HM_ERR_CONFIG;
        }
        // Read at most one byte past the limit so a file that grew after stat is still caught.
        std::string buf(kMaxSourceBytes + 1, '\0');
        size_t n = std::fread(buf.data(), 1, buf.size(), f);
        bool read_error = std::ferror(f) != 0;
        std::fclose(f);
        if (read_error) {
            write_err(err, err_cap, p + ": cannot read config file");
            return HM_ERR_CONFIG;
        }
        buf.resize(n);
        return run(buf.data(), buf.size(), p, inout, extras_out, err, err_cap);
    } catch (...) {
        write_err(err, err_cap, "internal error while loading configuration");
        return HM_ERR_INTERNAL;
    }
}

}  // namespace

extern "C" hm_status hm_config_load_file(const char *path, hm_config *inout, char *err, size_t err_cap) {
    return load_file_impl(path, inout, nullptr, err, err_cap);
}

extern "C" hm_status hm_config_load_extras(const char *path, char *json, size_t json_cap, char *err,
                                           size_t err_cap) {
    if (json == nullptr || json_cap == 0) {
        write_err(err, err_cap, "invalid argument: null or empty json buffer");
        return HM_ERR_INVALID_ARGUMENT;
    }
    json[0] = '\0';
    hm_config scratch{};
    hm_config_default(&scratch);
    hypr::Extras extras;
    hm_status st = load_file_impl(path, &scratch, &extras, err, err_cap);
    if (st != HM_OK) return st;
    try {
        std::string text = hypr::extras_to_json(extras);
        if (text.size() + 1 > json_cap) {
            write_err(err, err_cap, std::string(path) + ": keys/rules JSON does not fit the buffer");
            return HM_ERR_INVALID_ARGUMENT;
        }
        std::memcpy(json, text.c_str(), text.size() + 1);
    } catch (...) {
        write_err(err, err_cap, "internal error while loading configuration");
        return HM_ERR_INTERNAL;
    }
    return HM_OK;
}
