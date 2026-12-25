#include "config_schema.hpp"

#include <algorithm>
#include <cstdint>

namespace hypr::lua {

Field num_field(std::string_view n, double *t) { return {.name = n, .kind = Field::Number, .target = t}; }
Field opt_num_field(std::string_view n, double *t, bool *seen) {
    return {.name = n, .kind = Field::Number, .target = t, .seen = seen};
}
Field table_field(std::string_view n, std::vector<Field> children) {
    return {.name = n, .kind = Field::Table, .children = std::move(children)};
}
Field str_field(std::string_view n, std::optional<std::string> *t) { return {.name = n, .kind = Field::String, .str = t}; }
Field list_field(std::string_view n, std::vector<std::string> *t) { return {.name = n, .kind = Field::StringList, .list = t}; }
Field bool_field(std::string_view n, bool *t) { return {.name = n, .kind = Field::Boolean, .boolean = t}; }
Field desktop_field(std::string_view n, std::vector<std::pair<std::string, int>> *t) {
    return {.name = n, .kind = Field::DesktopMap, .desktop = t};
}
Field displays_field(std::string_view n, std::vector<hypr::DisplayGaps> *t) {
    return {.name = n, .kind = Field::DisplayMap, .displays = t};
}

namespace {

size_t edit_distance(std::string_view a, std::string_view b) {
    std::vector<size_t> prev(b.size() + 1), cur(b.size() + 1);
    for (size_t j = 0; j <= b.size(); ++j) prev[j] = j;
    for (size_t i = 1; i <= a.size(); ++i) {
        cur[0] = i;
        for (size_t j = 1; j <= b.size(); ++j) {
            size_t sub = prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1);
            cur[j] = std::min({prev[j] + 1, cur[j - 1] + 1, sub});
        }
        std::swap(prev, cur);
    }
    return prev[b.size()];
}

// A script can reference one huge string many times, and every reference is copied.
constexpr size_t kMaxStringBytes = 1024;
std::string too_long() { return " is too long (max " + std::to_string(kMaxStringBytes) + " bytes)"; }

// Closest known key for a "did you mean" hint, or "".
std::string suggest(std::string_view key, const std::vector<std::string_view> &known) {
    std::string lk = lower_ascii(key);
    std::string best;
    size_t best_d = SIZE_MAX;
    for (auto k : known) {
        std::string lkn = lower_ascii(k);
        size_t d = edit_distance(lk, lkn);
        bool close = d <= 2 && d < lk.size();
        bool contains = lk.size() >= 3 && (lkn.find(lk) != std::string::npos || lk.find(lkn) != std::string::npos);
        if ((close || contains) && d < best_d) {
            best_d = d;
            best = std::string(k);
        }
    }
    return best;
}

std::string describe_key(lua_State *L, int idx) {
    switch (lua_type(L, idx)) {
    case LUA_TSTRING: {
        size_t len = 0;
        const char *s = lua_tolstring(L, idx, &len);
        return "'" + std::string(s, len) + "'";
    }
    case LUA_TNUMBER:
        // No lua_tostring here: it would allocate/convert in place during lua_next.
        return lua_isinteger(L, idx) ? "[" + std::to_string(lua_tointeger(L, idx)) + "]"
                                     : "[" + std::to_string(lua_tonumber(L, idx)) + "]";
    default:
        return std::string("of type ") + luaL_typename(L, idx);
    }
}

// Calls `visit` for every entry of the table at the top of the stack, with the key at -2 and the value
// at -1, until it returns a non-empty error. The walk always runs to the end so lua_next is never abandoned.
template <class Visit> std::string for_each_entry(lua_State *L, Visit visit) {
    const int t = lua_gettop(L);
    std::string error;
    lua_pushnil(L);
    while (lua_next(L, t) != 0) {
        if (error.empty()) error = visit();
        lua_pop(L, 1);
    }
    return error;
}

// Runs `read` when the value at the top of the stack is a table, else reports the type mismatch.
template <class Read> std::string with_table(lua_State *L, const std::string &path, Read read) {
    if (lua_type(L, -1) == LUA_TTABLE) return read();
    return path + " must be a table, got " + luaL_typename(L, -1);
}

// rules.desktop: { ["bundle.id"] = N }. The map is at the top of the stack. Raw API only.
std::string read_desktop_map(lua_State *L, const std::string &path, std::vector<std::pair<std::string, int>> *out) {
    std::vector<std::pair<std::string, double>> items;
    std::string error = for_each_entry(L, [&]() -> std::string {
        if (lua_type(L, -2) != LUA_TSTRING)
            return path + " must map bundle ids to Desktop numbers (found key " + describe_key(L, -2) + ")";
        if (items.size() >= hypr::kMaxRuleEntries)
            return path + " has too many entries (max " + std::to_string(hypr::kMaxRuleEntries) + ")";
        if (lua_type(L, -1) != LUA_TNUMBER)
            return path + "[" + describe_key(L, -2) + "] must be a number, got " + luaL_typename(L, -1);
        size_t len = 0;
        const char *k = lua_tolstring(L, -2, &len);
        items.emplace_back(std::string(k, len), static_cast<double>(lua_tonumber(L, -1)));
        return "";
    });
    if (!error.empty()) return error;
    std::sort(items.begin(), items.end());
    out->clear();
    for (const auto &it : items) {
        if (std::string e = hypr::validate_desktop_entry(it.first, it.second); !e.empty()) return path + ": " + e;
        out->emplace_back(it.first, static_cast<int>(it.second));
    }
    return "";
}

// One `{ inner = N, outer = N }` entry of config.displays; the table is at the top of the stack.
std::string read_display_gaps(lua_State *L, const std::string &where, hypr::DisplayGaps &d) {
    double inner = 0, outer = 0;
    bool has_inner = false, has_outer = false;
    std::string error = check_table(L, where, {opt_num_field("inner", &inner, &has_inner),
                                               opt_num_field("outer", &outer, &has_outer)});
    if (error.empty() && has_inner) {
        error = hypr::validate_display_gap("inner", inner);
        if (!error.empty()) error = where + "." + error;
        d.inner = inner;
    }
    if (error.empty() && has_outer) {
        error = hypr::validate_display_gap("outer", outer);
        if (!error.empty()) error = where + "." + error;
        d.outer = outer;
    }
    return error;
}

// config.displays: { ["Display Name"] = { inner = 4, outer = 8 } }. The map is at the top of the stack.
std::string read_display_map(lua_State *L, const std::string &path, std::vector<hypr::DisplayGaps> *out) {
    std::vector<hypr::DisplayGaps> items;
    std::string error = for_each_entry(L, [&]() -> std::string {
        if (lua_type(L, -2) != LUA_TSTRING)
            return path + " must map display names to gap tables (found key " + describe_key(L, -2) + ")";
        if (items.size() >= hypr::kMaxDisplayEntries)
            return path + " has too many entries (max " + std::to_string(hypr::kMaxDisplayEntries) + ")";
        size_t len = 0;
        const char *k = lua_tolstring(L, -2, &len);
        hypr::DisplayGaps d;
        d.name.assign(k, len);
        if (std::string e = hypr::validate_display_name(d.name); !e.empty()) return path + ": " + e;
        const std::string where = path + "[" + describe_key(L, -2) + "]";
        std::string e = with_table(L, where, [&] { return read_display_gaps(L, where, d); });
        if (e.empty()) items.push_back(std::move(d));
        return e;
    });
    if (!error.empty()) return error;
    std::sort(items.begin(), items.end(), [](const hypr::DisplayGaps &a, const hypr::DisplayGaps &b) { return a.name < b.name; });
    *out = std::move(items);
    return "";
}

// Reads the list at the top of the stack into `out`: a Lua sequence of non-empty strings,
// at most hypr::kMaxRuleEntries. Raw, non-allocating API only. Returns an error or "".
std::string read_string_list(lua_State *L, const std::string &path, std::vector<std::string> *out) {
    std::vector<std::pair<lua_Integer, std::string>> items;
    std::string error = for_each_entry(L, [&]() -> std::string {
        if (!lua_isinteger(L, -2) || lua_tointeger(L, -2) < 1)
            return path + " must be a list of strings (found key " + describe_key(L, -2) + ")";
        if (items.size() >= hypr::kMaxRuleEntries)
            return path + " has too many entries (max " + std::to_string(hypr::kMaxRuleEntries) + ")";
        lua_Integer idx = lua_tointeger(L, -2);
        std::string elem = path + "[" + std::to_string(idx) + "]";
        if (lua_type(L, -1) != LUA_TSTRING) return elem + " must be a string, got " + luaL_typename(L, -1);
        size_t len = 0;
        const char *v = lua_tolstring(L, -1, &len);
        if (len == 0) return elem + " must not be empty";
        if (len > kMaxStringBytes) return elem + too_long();
        items.emplace_back(idx, std::string(v, len));
        return "";
    });
    if (!error.empty()) return error;
    std::sort(items.begin(), items.end());
    for (size_t i = 0; i < items.size(); ++i)
        if (items[i].first != static_cast<lua_Integer>(i + 1)) return path + " must be a list without holes";
    out->clear();
    for (auto &it : items) out->push_back(std::move(it.second));
    return "";
}

// Stores the value at the top of the stack into the field's target. Returns a type error or "".
std::string read_field(lua_State *L, const Field &f, const std::string &path) {
    switch (f.kind) {
    case Field::Number:
        if (lua_type(L, -1) != LUA_TNUMBER) return path + " must be a number, got " + luaL_typename(L, -1);
        *f.target = static_cast<double>(lua_tonumber(L, -1));
        if (f.seen != nullptr) *f.seen = true;
        return "";
    case Field::String: {
        if (lua_type(L, -1) != LUA_TSTRING) return path + " must be a string, got " + luaL_typename(L, -1);
        size_t len = 0;
        const char *v = lua_tolstring(L, -1, &len);
        if (len > kMaxStringBytes) return path + too_long();
        *f.str = std::string(v, len);
        return "";
    }
    case Field::StringList:
        if (lua_type(L, -1) != LUA_TTABLE) return path + " must be a list of strings, got " + luaL_typename(L, -1);
        return read_string_list(L, path, f.list);
    case Field::DesktopMap:
        return with_table(L, path, [&] { return read_desktop_map(L, path, f.desktop); });
    case Field::DisplayMap:
        return with_table(L, path, [&] { return read_display_map(L, path, f.displays); });
    case Field::Boolean:
        if (lua_type(L, -1) != LUA_TBOOLEAN) return path + " must be a boolean, got " + luaL_typename(L, -1);
        if (f.boolean != nullptr) *f.boolean = (lua_toboolean(L, -1) != 0);
        return "";
    case Field::Table:
        return with_table(L, path, [&] { return check_table(L, path, f.children); });
    }
    return "";
}

}  // namespace

std::string check_table(lua_State *L, const std::string &where, const std::vector<Field> &fields) {
    std::vector<std::string_view> known;
    for (const auto &f : fields) known.push_back(f.name);

    std::vector<std::string> unknown;  // sorted later for deterministic reports
    std::string type_error;
    for_each_entry(L, [&]() -> std::string {
        const Field *match = nullptr;
        if (lua_type(L, -2) == LUA_TSTRING) {
            size_t len = 0;
            const char *k = lua_tolstring(L, -2, &len);
            std::string_view key(k, len);
            for (const auto &f : fields)
                if (f.name == key) match = &f;
        }
        if (match == nullptr)
            unknown.push_back(describe_key(L, -2));
        else if (type_error.empty())
            type_error = read_field(L, *match, where + "." + std::string(match->name));
        return "";
    });
    if (!unknown.empty()) {
        std::sort(unknown.begin(), unknown.end());
        const std::string &key = unknown.front();
        std::string msg = "unknown key " + key + " in " + where;
        if (key.size() >= 2 && key.front() == '\'') {
            std::string s = suggest(std::string_view(key).substr(1, key.size() - 2), known);
            if (!s.empty()) msg += " (did you mean '" + s + "'?)";
        }
        return msg;
    }
    return type_error;
}

}  // namespace hypr::lua
