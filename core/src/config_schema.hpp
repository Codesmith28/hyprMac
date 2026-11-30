#pragma once
// Strict schema walk over the Lua `config` table: unknown keys and wrong types are errors.
// Only raw, non-allocating Lua API calls are used, so no script code (metamethods) runs.
#include "hypr/keyspec.hpp"

#include "lua.hpp"

#include <optional>
#include <string>
#include <string_view>
#include <vector>

namespace hypr::lua {

struct Field {
    std::string_view name;
    enum Kind { Number, Table, String, StringList, Boolean, DesktopMap, DisplayMap } kind;
    double *target;                          // Number
    std::vector<Field> children;             // Table
    std::optional<std::string> *str;         // String
    std::vector<std::string> *list;          // StringList
    bool *boolean;                           // Boolean
    std::vector<std::pair<std::string, int>> *desktop;  // DesktopMap
    std::vector<hypr::DisplayGaps> *displays;           // DisplayMap
    bool *seen;                              // Number: set when the key is present (optional)
};

Field num_field(std::string_view n, double *t);
Field opt_num_field(std::string_view n, double *t, bool *seen);
Field table_field(std::string_view n, std::vector<Field> c);
Field str_field(std::string_view n, std::optional<std::string> *t);
Field list_field(std::string_view n, std::vector<std::string> *t);
Field bool_field(std::string_view n, bool *t);
Field desktop_field(std::string_view n, std::vector<std::pair<std::string, int>> *t);
Field displays_field(std::string_view n, std::vector<hypr::DisplayGaps> *t);

// Walks the table at the top of the stack against `fields`. Returns "" or the first error
// (an unknown key wins over a type error), with `where` as the path prefix.
std::string check_table(lua_State *L, const std::string &where, const std::vector<Field> &fields);

}  // namespace hypr::lua
