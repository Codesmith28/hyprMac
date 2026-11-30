#pragma once
// Sandboxed Lua 5.4 state for the configuration loader (flow described in config_lua.cpp).
//
// Lua is compiled as C and reports errors with longjmp. Every C function that
// Lua may unwind through (hook, pcall wrappers, setup) therefore keeps only
// trivially destructible locals.
#include "lua.hpp"

#include <cstddef>

namespace hypr::lua {

inline constexpr size_t kMemLimit = 8u * 1024u * 1024u;  // 8 MB
inline constexpr const char *kChunkTag = "@@hyprcfg@@";   // replaced by the path in messages
inline constexpr const char *kTimeoutMsg = "configuration took too long";

struct Sandbox {
    size_t used = 0;
    size_t limit = kMemLimit;
    bool alloc_refused = false;
    long instructions = 0;
    bool tripped = false;          // time limit hit: every hook / pcall rethrows
    char timeout_msg[160] = {0};   // "<tag>:<line>: configuration took too long"
};

// lua_newstate allocator; `ud` is the Sandbox. Refuses growth beyond Sandbox::limit.
void *sandbox_alloc(void *ud, void *ptr, size_t osize, size_t nsize);

// Loads the allowed libraries, removes the unsafe globals and wraps pcall/xpcall/setmetatable.
// Runs under lua_pcall so that allocation failures are reported, not fatal.
int setup_state(lua_State *L);

// Installs the instruction-count hook that aborts a runaway script.
void arm_hook(lua_State *L);

// Closes the state on scope exit with the time limit already tripped.
struct StateCloser {
    lua_State *L;
    Sandbox *sb;
    ~StateCloser();
};

}  // namespace hypr::lua
