#include "config_schema.hpp"

#include <algorithm>
#include <cctype>
#include <cstdint>

namespace hypr::lua {

Field num_field(std::string_view n, double *t) { return {n, Field::Number, t, {}, nullptr, nullptr, nullptr, nullptr, nullptr, nullptr}; }
Field opt_num_field(std::string_view n, double *t, bool *seen) { return {n, Field::Number, t, {}, nullptr, nullptr, nullptr, nullptr, nullptr, seen}; }
Field table_field(std::string_view n, std::vector<Field> c) { return {n, Field::Table, nullptr, std::move(c), nullptr, nullptr, nullptr, nullptr, nullptr, nullptr}; }
Field str_field(std::string_view n, std::optional<std::string> *t) { return {n, Field::String, nullptr, {}, t, nullptr, nullptr, nullptr, nullptr, nullptr}; }
Field list_field(std::string_view n, std::vector<std::string> *t) { return {n, Field::StringList, nullptr, {}, nullptr, t, nullptr, nullptr, nullptr, nullptr}; }
Field bool_field(std::string_view n, bool *t) { return {n, Field::Boolean, nullptr, {}, nullptr, nullptr, t, nullptr, nullptr, nullptr}; }
Field desktop_field(std::string_view n, std::vector<std::pair<std::string, int>> *t) { return {n, Field::DesktopMap, nullptr, {}, nullptr, nullptr, nullptr, t, nullptr, nullptr}; }
Field displays_field(std::string_view n, std::vector<hypr::DisplayGaps> *t) { return {n, Field::DisplayMap, nullptr, {}, nullptr, nullptr, nullptr, nullptr, t, nullptr}; }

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

std::string lower(std::string_view s) {
    std::string out(s);
    for (char &c : out) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    return out;
}

std::string suggest(std::string_view key, const std::vector<std::string_view> &known) {
    std::string lk = lower(key);
    std::string best;
    size_t best_d = SIZE_MAX;
    for (auto k : known) {
        std::string lkn = lower(k);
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
// rules.desktop: { ["bundle.id"] = N }. The map is at the top of the stack. Raw API only.
std::string read_desktop_map(lua_State *L, const std::string &path, std::vector<std::pair<std::string, int>> *out) {
    const int t = lua_gettop(L);
    std::vector<std::pair<std::string, double>> items;
    std::string error;
    lua_pushnil(L);
    while (lua_next(L, t) != 0) {
        if (error.empty()) {
            if (lua_type(L, -2) != LUA_TSTRING) {
                error = path + " must map bundle ids to Desktop numbers (found key " + describe_key(L, -2) + ")";
            } else if (items.size() >= hypr::kMaxRuleEntries) {
                error = path + " has too many entries (max " + std::to_string(hypr::kMaxRuleEntries) + ")";
            } else if (lua_type(L, -1) != LUA_TNUMBER) {
                error = path + "[" + describe_key(L, -2) + "] must be a number, got " + luaL_typename(L, -1);
            } else {
                size_t len = 0;
                const char *k = lua_tolstring(L, -2, &len);
                items.emplace_back(std::string(k, len), static_cast<double>(lua_tonumber(L, -1)));
            }
        }
        lua_pop(L, 1);
    }
    if (!error.empty()) return error;
    std::sort(items.begin(), items.end());
    out->clear();
    for (const auto &it : items) {
        if (std::string e = hypr::validate_desktop_entry(it.first, it.second); !e.empty()) return path + ": " + e;
        out->emplace_back(it.first, static_cast<int>(it.second));
    }
    return "";
}

// config.displays: { ["Display Name"] = { inner = 4, outer = 8 } }. The map is at the top of the stack.
std::string read_display_map(lua_State *L, const std::string &path, std::vector<hypr::DisplayGaps> *out) {
    const int t = lua_gettop(L);
    std::vector<hypr::DisplayGaps> items;
    std::string error;
    lua_pushnil(L);
    while (lua_next(L, t) != 0) {
        if (error.empty()) {
            if (lua_type(L, -2) != LUA_TSTRING) {
                error = path + " must map display names to gap tables (found key " + describe_key(L, -2) + ")";
            } else if (items.size() >= hypr::kMaxDisplayEntries) {
                error = path + " has too many entries (max " + std::to_string(hypr::kMaxDisplayEntries) + ")";
            } else {
                size_t len = 0;
                const char *k = lua_tolstring(L, -2, &len);
                hypr::DisplayGaps d;
                d.name.assign(k, len);
                const std::string where = path + "[" + describe_key(L, -2) + "]";
                if (std::string e = hypr::validate_display_name(d.name); !e.empty()) {
                    error = path + ": " + e;
                } else if (lua_type(L, -1) != LUA_TTABLE) {
                    error = where + " must be a table, got " + luaL_typename(L, -1);
                } else {
                    double inner = 0, outer = 0;
                    bool has_inner = false, has_outer = false;
                    error = check_table(L, where, {opt_num_field("inner", &inner, &has_inner),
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
                    if (error.empty()) items.push_back(std::move(d));
                }
            }
        }
        lua_pop(L, 1);
    }
    if (!error.empty()) return error;
    std::sort(items.begin(), items.end(), [](const hypr::DisplayGaps &a, const hypr::DisplayGaps &b) { return a.name < b.name; });
    *out = std::move(items);
    return "";
}

// Reads the list at the top of the stack into `out`: a Lua sequence of non-empty strings,
// at most hypr::kMaxRuleEntries. Raw, non-allocating API only. Returns an error or "".
std::string read_string_list(lua_State *L, const std::string &path, std::vector<std::string> *out) {
    const int t = lua_gettop(L);
    std::vector<std::pair<lua_Integer, std::string>> items;
    std::string error;
    lua_pushnil(L);
    while (lua_next(L, t) != 0) {
        if (error.empty()) {
            if (!lua_isinteger(L, -2) || lua_tointeger(L, -2) < 1) {
                error = path + " must be a list of strings (found key " + describe_key(L, -2) + ")";
            } else if (items.size() >= hypr::kMaxRuleEntries) {
                error = path + " has too many entries (max " + std::to_string(hypr::kMaxRuleEntries) + ")";
            } else {
                lua_Integer idx = lua_tointeger(L, -2);
                std::string elem = path + "[" + std::to_string(idx) + "]";
                if (lua_type(L, -1) != LUA_TSTRING) {
                    error = elem + " must be a string, got " + luaL_typename(L, -1);
                } else {
                    size_t len = 0;
                    const char *v = lua_tolstring(L, -1, &len);
                    if (len == 0) error = elem + " must not be empty";
                    else items.emplace_back(idx, std::string(v, len));
                }
            }
        }
        lua_pop(L, 1);
    }
    if (!error.empty()) return error;
    std::sort(items.begin(), items.end());
    for (size_t i = 0; i < items.size(); ++i)
        if (items[i].first != static_cast<lua_Integer>(i + 1)) return path + " must be a list without holes";
    out->clear();
    for (auto &it : items) out->push_back(std::move(it.second));
    return "";
}
}  // namespace

// Walks the table at the top of the stack. Only raw, non-allocating API calls
// are used, so no Lua code runs and nothing can raise.
std::string check_table(lua_State *L, const std::string &where, const std::vector<Field> &fields) {
    std::vector<std::string_view> known;
    for (const auto &f : fields) known.push_back(f.name);

    std::vector<std::string> unknown;  // sorted later for deterministic reports
    std::string type_error;
    const int t = lua_gettop(L);
    lua_pushnil(L);
    while (lua_next(L, t) != 0) {
        const Field *match = nullptr;
        if (lua_type(L, -2) == LUA_TSTRING) {
            size_t len = 0;
            const char *k = lua_tolstring(L, -2, &len);
            std::string_view key(k, len);
            for (const auto &f : fields)
                if (f.name == key) match = &f;
        }
        if (match == nullptr) {
            unknown.push_back(describe_key(L, -2));
        } else if (type_error.empty()) {
            std::string path = where + "." + std::string(match->name);
            if (match->kind == Field::Number) {
                if (lua_type(L, -1) == LUA_TNUMBER) {
                    *match->target = static_cast<double>(lua_tonumber(L, -1));
                    if (match->seen != nullptr) *match->seen = true;
                } else
                    type_error = path + " must be a number, got " + luaL_typename(L, -1);
            } else if (match->kind == Field::String) {
                if (lua_type(L, -1) == LUA_TSTRING) {
                    size_t len = 0;
                    const char *v = lua_tolstring(L, -1, &len);
                    *match->str = std::string(v, len);
                } else {
                    type_error = path + " must be a string, got " + luaL_typename(L, -1);
                }
            } else if (match->kind == Field::StringList) {
                if (lua_type(L, -1) == LUA_TTABLE)
                    type_error = read_string_list(L, path, match->list);
                else
                    type_error = path + " must be a list of strings, got " + luaL_typename(L, -1);
            } else if (match->kind == Field::DesktopMap) {
                if (lua_type(L, -1) == LUA_TTABLE)
                    type_error = read_desktop_map(L, path, match->desktop);
                else
                    type_error = path + " must be a table, got " + luaL_typename(L, -1);
            } else if (match->kind == Field::DisplayMap) {
                if (lua_type(L, -1) == LUA_TTABLE)
                    type_error = read_display_map(L, path, match->displays);
                else
                    type_error = path + " must be a table, got " + luaL_typename(L, -1);
            } else if (match->kind == Field::Boolean) {
                if (lua_type(L, -1) == LUA_TBOOLEAN) {
                    if (match->boolean != nullptr) *match->boolean = (lua_toboolean(L, -1) != 0);
                } else {
                    type_error = path + " must be a boolean, got " + luaL_typename(L, -1);
                }
            } else if (lua_type(L, -1) == LUA_TTABLE) {
                type_error = check_table(L, path, match->children);
            } else {
                type_error = path + " must be a table, got " + luaL_typename(L, -1);
            }
        }
        lua_pop(L, 1);
    }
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
