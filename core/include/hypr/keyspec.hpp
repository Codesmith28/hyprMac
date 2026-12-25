#pragma once
// Key-binding grammar and the "extras" (keys + rules) of the Lua configuration.
// Pure C++ so doctest covers it; Swift maps the canonical names to key codes.
#include "hypr/rules.hpp"

#include <string>
#include <string_view>
#include <utility>
#include <vector>

namespace hypr {

inline constexpr unsigned kModCtrl = 1u;
inline constexpr unsigned kModAlt = 2u;
inline constexpr unsigned kModShift = 4u;
inline constexpr unsigned kModCmd = 8u;
inline constexpr size_t kMaxRuleEntries = 200;

struct Chord {
    unsigned mods = 0;
    std::string key;  // canonical lower-case key name; empty for modifier-only chords
};

// Parses "alt+shift+f" (case-insensitive, '+'-separated).
// `key_required`: exactly one key plus at least one modifier; otherwise modifiers only
// (at least one). Returns "" on success, else a message without any "keys.<name>:" prefix.
std::string parse_chord(std::string_view text, bool key_required, Chord &out);

// ASCII lower-casing, shared by the chord grammar and the config schema's "did you mean" hints.
std::string lower_ascii(std::string_view s);

// Canonical text: modifiers in the order ctrl, alt, shift, cmd, then the key.
std::string format_chord(const Chord &c);

// True when `name` is a canonical key name (a–z, 0–9, f1–f12, space, tab, return, escape, grave,
// minus, equal, comma, period, slash).
bool is_key_name(std::string_view name);

struct Keys {
    Chord throw_to{kModAlt | kModShift, ""};
    Chord toggle_float{kModAlt | kModShift, "f"};
    Chord switch_to{kModAlt, ""};
    Chord move_desktop{kModCtrl | kModAlt | kModShift, ""};  // + 1-9: move the current Desktop to position N
    Chord prefix{0, ""};
    Chord window_switcher{kModAlt, "tab"};  // + shift goes backwards
    Chord center_window{0, ""};
    Chord toggle_fullscreen{0, ""};  // empty = default (prefix + cmd + f, i.e. alt+shift+cmd+f)
    Chord focus_left{0, ""};
    Chord focus_down{0, ""};
    Chord focus_up{0, ""};
    Chord focus_right{0, ""};
    Chord move_left{0, ""};
    Chord move_down{0, ""};
    Chord move_up{0, ""};
    Chord move_right{0, ""};
    // Actions that ship unbound (an empty key means "no shortcut"), except rotate_split (⌥⇧R).
    Chord resize_left{0, ""};
    Chord resize_down{0, ""};
    Chord resize_up{0, ""};
    Chord resize_right{0, ""};
    Chord equalize{0, ""};
    Chord rotate_split{kModAlt | kModShift, "r"};
    Chord toggle_zoom{0, ""};
    Chord move_display_next{0, ""};
    Chord move_display_prev{0, ""};
    Chord toggle_pause{0, ""};
};

// A `keys.<name>` entry and the Keys member it fills. Modifier-only bindings (throw, move_desktop,
// switch, prefix) take no key; every other binding needs exactly one.
struct KeyBinding {
    const char *name;
    Chord Keys::*chord;
    bool modifiers_only = false;
};
// Shortcut bindings, in the order the loader parses and extras_to_json writes them.
inline constexpr KeyBinding kBindingKeys[] = {
    {"throw", &Keys::throw_to, true},      {"move_desktop", &Keys::move_desktop, true},
    {"toggle_float", &Keys::toggle_float},
    {"switch", &Keys::switch_to, true},    {"prefix", &Keys::prefix, true},
    {"window_switcher", &Keys::window_switcher},
    {"center_window", &Keys::center_window}, {"toggle_fullscreen", &Keys::toggle_fullscreen},
    {"focus_left", &Keys::focus_left},     {"focus_down", &Keys::focus_down},
    {"focus_up", &Keys::focus_up},         {"focus_right", &Keys::focus_right},
    {"move_left", &Keys::move_left},       {"move_down", &Keys::move_down},
    {"move_up", &Keys::move_up},           {"move_right", &Keys::move_right},
};
// The opt-in actions (unbound by default, except rotate_split).
inline constexpr KeyBinding kActionKeys[] = {
    {"resize_left", &Keys::resize_left},   {"resize_down", &Keys::resize_down},
    {"resize_up", &Keys::resize_up},       {"resize_right", &Keys::resize_right},
    {"equalize", &Keys::equalize},         {"rotate_split", &Keys::rotate_split},
    {"toggle_zoom", &Keys::toggle_zoom},   {"move_display_next", &Keys::move_display_next},
    {"move_display_prev", &Keys::move_display_prev}, {"toggle_pause", &Keys::toggle_pause},
};
inline constexpr size_t kActionKeyCount = sizeof kActionKeys / sizeof kActionKeys[0];

struct Rules {
    std::vector<std::string> ignore;
    std::vector<std::string> float_;
    std::vector<std::string> float_title;   // title regexes (see rules.hpp)
    std::vector<std::string> ignore_title;
    std::vector<std::pair<std::string, int>> desktop;  // bundle id -> Desktop N, sorted by bundle id
};

struct Extras {
    Keys keys;
    Rules rules;
    bool osd_popup = true;
    bool smart_gaps = false;
    bool focus_follows_mouse = false;
    std::vector<DisplayGaps> displays;  // sorted by name
};

// Cross-field checks: the digit modifiers differ, no chord takes a Desktop digit shortcut, and no two
// shortcuts in effect (set or default) are the same. "" when fine, else a message that already carries its "keys.<name>:" prefix.
std::string validate_keys(const Keys &keys);

// Compact JSON: {"keys":{"throw":"alt+shift","move_desktop":"ctrl+alt+shift","toggle_float":"alt+shift+f","switch":"alt",
//                        "window_switcher":"alt+tab"},
//                "rules":{"ignore":[...],"float":[...]}}
// v0.3.0 options appear only when set (default = absent): rules.float_title / ignore_title (lists),
// rules.desktop ({"bundle.id":3}), and top-level "smart_gaps", "focus_follows_mouse" (true) and
// "displays" ({"Name":{"inner":4,"outer":8}}, unset gaps omitted).
std::string extras_to_json(const Extras &extras);

}  // namespace hypr
