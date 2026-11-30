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
    if (!sb->tripped && sb->instructions < kInstrLimit) return;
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

// pcall/xpcall wrapper: upvalue 1 is the original function. If the time limit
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
    wrap_global(L, "xpcall", guarded_pcall);
    wrap_global(L, "setmetatable", guarded_setmetatable);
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
