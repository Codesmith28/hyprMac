#include "lua_sandbox.hpp"

#include <cstdio>
#include <cstdlib>

namespace hypr::lua {

namespace {

constexpr long kInstrLimit = 10'000'000;  // ~10M VM instructions
constexpr int kHookEvery = 1000;          // hook granularity

Sandbox *sandbox_of(lua_State *L) {
    void *ud = nullptr;
    lua_getallocf(L, &ud);
    return static_cast<Sandbox *>(ud);
}

[[noreturn]] void throw_timeout(lua_State *L, Sandbox *sb) {
    lua_pushstring(L, sb->timeout_msg[0] ? sb->timeout_msg : kTimeoutMsg);
    lua_error(L);
    std::abort();  // unreachable: lua_error never returns
}

void count_hook(lua_State *L, lua_Debug *ar) {
    Sandbox *sb = sandbox_of(L);
    sb->instructions += kHookEvery;
    if (!sb->tripped && sb->instructions < kInstrLimit && std::chrono::steady_clock::now() < sb->deadline) return;
    if (!sb->tripped) {
        sb->tripped = true;
        int line = -1;
        if (lua_getinfo(L, "Sl", ar) && ar->currentline > 0) line = ar->currentline;
        if (line > 0)
            std::snprintf(sb->timeout_msg, sizeof sb->timeout_msg, "%s:%d: %s", ar->short_src, line,
                          kTimeoutMsg);
        else
            std::snprintf(sb->timeout_msg, sizeof sb->timeout_msg, "%s", kTimeoutMsg);
    }
    throw_timeout(L, sb);
}

int noop_print(lua_State *) { return 0; }

// pcall wrapper: upvalue 1 is the original function. If the time limit
// tripped while the protected call ran, re-raise instead of returning false.
int guarded_pcall(lua_State *L) {
    int n = lua_gettop(L);
    lua_pushvalue(L, lua_upvalueindex(1));
    lua_insert(L, 1);
    lua_call(L, n, LUA_MULTRET);
    Sandbox *sb = sandbox_of(L);
    if (sb->tripped) throw_timeout(L, sb);
    return lua_gettop(L);
}

// setmetatable wrapper: Lua runs __gc finalizers with debug hooks disabled,
// so a looping finalizer would escape the instruction limit. Lua 5.4 only
// marks an object for finalization when its metatable has __gc at the moment
// setmetatable is called, and debug.setmetatable is not available, so
// rejecting __gc here is sufficient.
int guarded_setmetatable(lua_State *L) {
    if (lua_type(L, 2) == LUA_TTABLE) {
        lua_pushliteral(L, "__gc");
        int t = lua_rawget(L, 2);
        lua_pop(L, 1);
        if (t != LUA_TNIL) return luaL_error(L, "__gc metamethods are not allowed in the configuration");
    }
    int n = lua_gettop(L);
    lua_pushvalue(L, lua_upvalueindex(1));
    lua_insert(L, 1);
    lua_call(L, n, LUA_MULTRET);
    return lua_gettop(L);
}

// Lua's pattern matcher backtracks in C, where no hook runs: cost is about subject^quantifiers, so
// refuse a call whose estimate is too large instead of starting it.
constexpr size_t kMaxPatternBytes = 256;
constexpr double kMaxPatternCost = 1e8;

bool pattern_too_costly(size_t subject_len, const char *p, size_t len, bool anchors) {
    if (len > kMaxPatternBytes) return true;
    int quantifiers = 0;
    for (size_t i = 0; i < len; ++i) {
        const char c = p[i];
        if (c == '%') {
            if (i + 1 < len && p[i + 1] == 'b') ++quantifiers;  // %bxy scans ahead like one
            ++i;
        } else if (c == '[') {
            ++i;
            if (i < len && p[i] == '^') ++i;
            do {
                if (i < len && p[i] == '%') ++i;
                ++i;
            } while (i < len && p[i] != ']');
        } else if (c == '*' || c == '+' || c == '-' || c == '?') {
            ++quantifiers;
        }
    }
    // An unanchored search also retries from every start position.
    const int exponent = quantifiers + (anchors && len > 0 && p[0] == '^' ? 0 : 1);
    double cost = 1;
    for (int i = 0; i < exponent; ++i) {
        cost *= static_cast<double>(subject_len) + 2;
        if (cost > kMaxPatternCost) return true;
    }
    return false;
}

enum PatternFn { kFind, kMatchOrGsub, kGmatch };

// string.find/match/gsub/gmatch wrapper: upvalue 1 is the original, upvalue 2 a PatternFn.
int guarded_pattern(lua_State *L) {
    const auto kind = static_cast<PatternFn>(lua_tointeger(L, lua_upvalueindex(2)));
    const bool plain = kind == kFind && lua_toboolean(L, 4);
    size_t subject_len = 0, len = 0;
    luaL_checklstring(L, 1, &subject_len);
    const char *p = luaL_checklstring(L, 2, &len);
    if (!plain && pattern_too_costly(subject_len, p, len, kind != kGmatch))
        return luaL_error(L, "string pattern too expensive: shorten the string or the pattern, or use fewer * + - ?");
    int n = lua_gettop(L);
    lua_pushvalue(L, lua_upvalueindex(1));
    lua_insert(L, 1);
    lua_call(L, n, LUA_MULTRET);
    // Many allowed calls still add up between two hook runs.
    Sandbox *sb = sandbox_of(L);
    if (std::chrono::steady_clock::now() >= sb->deadline) {
        sb->tripped = true;
        throw_timeout(L, sb);
    }
    return lua_gettop(L);
}

// string.rep of two empty strings loops `n` times in C; every other case is bounded by the memory cap.
int guarded_rep(lua_State *L) {
    size_t len = 0, sep_len = 0;
    luaL_checklstring(L, 1, &len);
    luaL_checkinteger(L, 2);
    luaL_optlstring(L, 3, "", &sep_len);
    if (len == 0 && sep_len == 0) {
        lua_pushliteral(L, "");
        return 1;
    }
    int n = lua_gettop(L);
    lua_pushvalue(L, lua_upvalueindex(1));
    lua_insert(L, 1);
    lua_call(L, n, LUA_MULTRET);
    return lua_gettop(L);
}

// table.insert/remove/concat/sort wrapper: a __len metamethod can claim 2^60 elements and make them
// loop in C, so tables with a metatable are refused.
int guarded_table(lua_State *L) {
    if (lua_istable(L, 1) && lua_getmetatable(L, 1))
        return luaL_error(L, "table functions do not accept a table with a metatable in the configuration");
    int n = lua_gettop(L);
    lua_pushvalue(L, lua_upvalueindex(1));
    lua_insert(L, 1);
    lua_call(L, n, LUA_MULTRET);
    return lua_gettop(L);
}

// Replaces `lib.name` (the table at the top of the stack) by `wrapper(original, tag)`. String methods
// look up the same table, so ("x"):find is covered too.
void wrap_field(lua_State *L, const char *name, lua_CFunction wrapper, int tag = 0) {
    lua_getfield(L, -1, name);
    lua_pushinteger(L, tag);
    lua_pushcclosure(L, wrapper, 2);
    lua_setfield(L, -2, name);
}

void wrap_global(lua_State *L, const char *name, lua_CFunction wrapper) {
    lua_getglobal(L, name);
    lua_pushcclosure(L, wrapper, 1);
    lua_setglobal(L, name);
}

}  // namespace

void *sandbox_alloc(void *ud, void *ptr, size_t osize, size_t nsize) {
    auto *sb = static_cast<Sandbox *>(ud);
    if (ptr == nullptr) osize = 0;  // osize encodes the object type when ptr is NULL
    if (nsize == 0) {
        std::free(ptr);
        sb->used -= osize;
        return nullptr;
    }
    if (nsize > osize && sb->used - osize + nsize > sb->limit) {
        sb->alloc_refused = true;
        return nullptr;  // Lua raises "not enough memory"
    }
    void *p = std::realloc(ptr, nsize);
    if (p == nullptr) {
        sb->alloc_refused = true;
        return nullptr;
    }
    sb->used = sb->used - osize + nsize;
    return p;
}

int setup_state(lua_State *L) {
    luaL_requiref(L, LUA_GNAME, luaopen_base, 1);
    luaL_requiref(L, LUA_STRLIBNAME, luaopen_string, 1);
    luaL_requiref(L, LUA_MATHLIBNAME, luaopen_math, 1);
    luaL_requiref(L, LUA_TABLIBNAME, luaopen_table, 1);
    lua_settop(L, 0);
    static const char *const removed[] = {"dofile", "loadfile", "load", "require", "collectgarbage"};
    for (const char *name : removed) {
        lua_pushnil(L);
        lua_setglobal(L, name);
    }
    lua_pushcfunction(L, noop_print);
    lua_setglobal(L, "print");
    wrap_global(L, "pcall", guarded_pcall);
    // xpcall's handler runs inside the hook, where hooks are off.
    lua_pushnil(L);
    lua_setglobal(L, "xpcall");
    wrap_global(L, "setmetatable", guarded_setmetatable);

    lua_getglobal(L, LUA_STRLIBNAME);
    wrap_field(L, "find", guarded_pattern, kFind);
    wrap_field(L, "match", guarded_pattern, kMatchOrGsub);
    wrap_field(L, "gsub", guarded_pattern, kMatchOrGsub);
    wrap_field(L, "gmatch", guarded_pattern, kGmatch);
    wrap_field(L, "rep", guarded_rep);
    lua_getglobal(L, LUA_TABLIBNAME);
    for (const char *name : {"insert", "remove", "concat", "sort"}) wrap_field(L, name, guarded_table);
    lua_pushnil(L);
    lua_setfield(L, -2, "move");  // loops in C over any index range
    lua_settop(L, 0);
    return 0;
}

void arm_hook(lua_State *L) { lua_sethook(L, count_hook, LUA_MASKCOUNT, kHookEvery); }

StateCloser::~StateCloser() {
    // __gc is refused by setmetatable, so lua_close runs no script code;
    // keep the hook armed anyway as a second line of defence.
    sb->tripped = true;
    arm_hook(L);
    lua_close(L);
}

}  // namespace hypr::lua
