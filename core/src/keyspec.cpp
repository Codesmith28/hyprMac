// Key-binding grammar, cross-field validation and the extras JSON.
#include "hypr/keyspec.hpp"

#include <cctype>
#include <cstdio>

namespace hypr {
namespace {

unsigned modifier_bit(const std::string &t, bool allow_single_letter = false) {
    if (t == "alt" || t == "opt" || t == "option" || t == "meta") return kModAlt;
    if (t == "shift") return kModShift;
    if (t == "ctrl" || t == "control") return kModCtrl;
    if (t == "cmd" || t == "command" || t == "super") return kModCmd;
    if (allow_single_letter) {
        if (t == "m" || t == "a") return kModAlt;
        if (t == "s") return kModShift;
        if (t == "c") return kModCtrl;
        if (t == "d") return kModCmd;
    }
    return 0;
}

const char *const kNamedKeys[] = {"space", "tab", "return", "escape", "grave", "minus", "equal", "comma", "period", "slash", "left", "right", "up", "down"};

std::string quote(const std::string &s) { return "'" + s + "'"; }

void json_string(std::string &out, const std::string &s) {
    out += '"';
    for (unsigned char c : s) {
        switch (c) {
        case '"': out += "\\\""; break;
        case '\\': out += "\\\\"; break;
        case '\n': out += "\\n"; break;
        case '\r': out += "\\r"; break;
        case '\t': out += "\\t"; break;
        default:
            if (c < 0x20) {
                char buf[8];
                std::snprintf(buf, sizeof buf, "\\u%04x", c);
                out += buf;
            } else {
                out += static_cast<char>(c);
            }
        }
    }
    out += '"';
}

void json_list(std::string &out, const std::vector<std::string> &v) {
    out += '[';
    for (size_t i = 0; i < v.size(); ++i) {
        if (i) out += ',';
        json_string(out, v[i]);
    }
    out += ']';
}

}  // namespace

std::string lower_ascii(std::string_view s) {
    std::string out(s);
    for (char &c : out) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    return out;
}

bool is_key_name(std::string_view name) {
    if (name.size() == 1) return std::isalnum(static_cast<unsigned char>(name[0])) && !std::isupper(static_cast<unsigned char>(name[0]));
    if (name.size() >= 2 && name.size() <= 3 && name[0] == 'f') {
        int n = 0;
        for (size_t i = 1; i < name.size(); ++i) {
            if (!std::isdigit(static_cast<unsigned char>(name[i]))) return false;
            n = n * 10 + (name[i] - '0');
        }
        return name[1] != '0' && n >= 1 && n <= 12;
    }
    for (const char *k : kNamedKeys)
        if (name == k) return true;
    return false;
}

std::string parse_chord(std::string_view text, bool key_required, Chord &out) {
    out = Chord{};
    if (text.empty()) return "must not be empty";
    bool is_bracketed = (text.size() >= 3 && text.front() == '<' && text.back() == '>');
    std::string_view inner = is_bracketed ? text.substr(1, text.size() - 2) : text;
    std::string joined;  // "alt + f" reads as "alt+f"
    if (!is_bracketed) {
        for (char c : inner) {
            if (c == '+')
                while (!joined.empty() && joined.back() == ' ') joined.pop_back();
            if (c == ' ' && (joined.empty() || joined.back() == '+')) continue;
            joined += c;
        }
        while (!joined.empty() && joined.back() == ' ') joined.pop_back();
        inner = joined;
    }
    std::vector<std::string> tokens;
    size_t start = 0;
    for (size_t i = 0; i <= inner.size(); ++i) {
        if (i == inner.size() || inner[i] == '+' || (is_bracketed && inner[i] == '-') || (!is_bracketed && inner[i] == ' ')) {
            std::string tok = lower_ascii(inner.substr(start, i - start));
            if (!tok.empty() || i == inner.size() || inner[i] == '+') {
                tokens.push_back(std::move(tok));
            }
            start = i + 1;
        }
    }
    int keys = 0;
    for (size_t i = 0; i < tokens.size(); ++i) {
        const std::string &t = tokens[i];
        if (t.empty()) {
            std::string stray = is_bracketed ? "'-'" : "'+'";
            return "empty element in " + quote(std::string(text)) + " (stray " + stray + ")";
        }
        bool allow_single = is_bracketed && (!key_required || i + 1 < tokens.size());
        if (unsigned bit = modifier_bit(t, allow_single)) {
            if (out.mods & bit) return "duplicate modifier " + quote(t);
            out.mods |= bit;
            continue;
        }
        if (is_key_name(t)) {
            if (!key_required) return quote(t) + " is a key; this binding takes modifiers only";
            if (++keys > 1) return "more than one key in " + quote(std::string(text));
            out.key = t;
            continue;
        }
        if (key_required && i + 1 == tokens.size()) return "unknown key " + quote(t);
        return "unknown modifier " + quote(t);
    }
    if (out.mods == 0) return "needs at least one modifier";
    if (key_required && keys == 0) return "needs exactly one key (for example 'alt+shift+f' or '<M-S-f>')";
    const bool f_key = out.key.size() >= 2 && out.key[0] == 'f';
    if (out.mods == kModShift && !f_key) return "Shift alone would swallow typing; add ctrl, alt or cmd";
    return "";
}

std::string format_chord(const Chord &c) {
    std::string s;
    auto add = [&](const char *n) { if (!s.empty()) s += '+'; s += n; };
    if (c.mods & kModCtrl) add("ctrl");
    if (c.mods & kModAlt) add("alt");
    if (c.mods & kModShift) add("shift");
    if (c.mods & kModCmd) add("cmd");
    if (!c.key.empty()) add(c.key.c_str());
    return s;
}

std::string validate_keys(const Keys &k) {
    if (k.throw_to.mods == k.switch_to.mods)
        return "keys.throw: must differ from keys.switch (both are '" + format_chord(k.throw_to) + "')";
    const struct { const char *name; const char *label; unsigned mods; } digit_mods[] = {
        {"throw", "throw", k.throw_to.mods}, {"switch", "Desktop switch", k.switch_to.mods}};
    for (const auto &d : digit_mods)
        if (k.move_desktop.mods == d.mods)
            return std::string("keys.move_desktop: must differ from keys.") + d.name + " (both are '" +
                   format_chord(k.move_desktop) + "')";

    if (k.window_switcher.mods & kModShift)
        return "keys.window_switcher: must not use shift; adding shift goes backwards";

    // Every shortcut in effect, under the name the user knows it by.
    std::vector<std::pair<std::string, Chord>> all;
    const Chord prefix{kModAlt | kModShift, ""};
    const unsigned moves = prefix.mods | kModCmd;
    auto add = [&](const std::string &name, const Chord &set, unsigned mods, const char *key) {
        if (set.key.empty())
            all.push_back({"the default " + name + " shortcut", Chord{mods, key}});
        else
            all.push_back({"keys." + name, set});
    };
    all.push_back({"keys.toggle_float", k.toggle_float});
    all.push_back({"the shortcuts cheatsheet", Chord{prefix.mods, "slash"}});
    add("center_window", k.center_window, prefix.mods, "c");
    add("toggle_fullscreen", k.toggle_fullscreen, moves, "f");
    if (const Chord &w = k.window_switcher; !w.key.empty()) {
        all.push_back({"keys.window_switcher", w});
        all.push_back({"keys.window_switcher (with shift, backwards)", Chord{w.mods | kModShift, w.key}});
    }

    const struct { const char *name; const Chord *set; unsigned mods; } groups[] = {
        {"focus", &k.focus_left, prefix.mods}, {"move", &k.move_left, moves}};
    const char *const dirs[] = {"left", "down", "up", "right"};
    const char *const hjkl[] = {"h", "j", "k", "l"};
    for (const auto &g : groups) {
        const Chord *first = g.set;  // four consecutive members: left, down, up, right
        bool any = false;
        for (int i = 0; i < 4; ++i) any = any || !first[i].key.empty();
        for (int i = 0; i < 4; ++i) {
            const std::string name = std::string(g.name) + "_" + dirs[i];
            if (!any) {
                all.push_back({"the default " + name + " shortcut", Chord{g.mods, hjkl[i]}});
                all.push_back({"the default " + name + " shortcut", Chord{g.mods, dirs[i]}});
            } else if (!first[i].key.empty()) {
                all.push_back({"keys." + name, first[i]});
            }
        }
        if (!any) continue;
        // The shell also binds each set direction's arrow key, unless this group already uses that chord.
        for (int i = 0; i < 4; ++i) {
            if (first[i].key.empty()) continue;
            const Chord arrow{first[i].mods, dirs[i]};
            bool taken = false;
            for (int j = 0; j < 4; ++j) taken = taken || (first[j].mods == arrow.mods && first[j].key == arrow.key);
            if (!taken) all.push_back({std::string("keys.") + g.name + "_" + dirs[i] + " (its arrow key)", arrow});
        }
    }
    for (const KeyBinding &a : kActionKeys)
        if (!(k.*(a.chord)).key.empty()) all.push_back({std::string("keys.") + a.name, k.*(a.chord)});

    for (const auto &[name, c] : all) {
        if (c.key.size() != 1 || c.key[0] < '1' || c.key[0] > '9') continue;
        for (const auto &d : digit_mods)
            if (c.mods == d.mods)
                return name + ": conflicts with the " + d.label + " shortcut for Desktop " + c.key + " (keys." + d.name + ")";
        if (c.mods == k.move_desktop.mods)
            return name + ": conflicts with the move Desktop shortcut for Desktop " + c.key + " (keys.move_desktop)";
    }

    for (size_t j = 0; j < all.size(); ++j) {
        for (size_t i = 0; i < j; ++i) {
            if (all[i].second.mods != all[j].second.mods || all[i].second.key != all[j].second.key) continue;
            // Lead with a key the user wrote; two defaults never collide.
            const bool swap = all[j].first.rfind("keys.", 0) != 0;
            return all[swap ? i : j].first + ": '" + format_chord(all[j].second) + "' is already used by " +
                   all[swap ? j : i].first;
        }
    }
    return "";
}

std::string extras_to_json(const Extras &e) {
    std::string out = "{\"keys\":{";
    auto add_binding = [&](const KeyBinding &b) {
        const Chord &c = e.keys.*(b.chord);
        if (b.modifiers_only ? c.mods == 0 : c.key.empty()) return;
        if (out.back() != '{') out += ',';
        out += '"';
        out += b.name;
        out += "\":";
        json_string(out, format_chord(c));
    };
    for (const KeyBinding &b : kBindingKeys) add_binding(b);
    for (const KeyBinding &a : kActionKeys) add_binding(a);
    out += "},\"rules\":{\"ignore\":";
    json_list(out, e.rules.ignore);
    out += ",\"float\":";
    json_list(out, e.rules.float_);
    if (!e.rules.float_title.empty()) {
        out += ",\"float_title\":";
        json_list(out, e.rules.float_title);
    }
    if (!e.rules.ignore_title.empty()) {
        out += ",\"ignore_title\":";
        json_list(out, e.rules.ignore_title);
    }
    if (!e.rules.desktop.empty()) {
        out += ",\"desktop\":{";
        for (size_t i = 0; i < e.rules.desktop.size(); ++i) {
            if (i) out += ',';
            json_string(out, e.rules.desktop[i].first);
            out += ":" + std::to_string(e.rules.desktop[i].second);
        }
        out += "}";
    }
    out += "},\"osd_popup\":";
    out += e.osd_popup ? "true" : "false";
    if (e.smart_gaps) out += ",\"smart_gaps\":true";
    if (e.focus_follows_mouse) out += ",\"focus_follows_mouse\":true";
    if (!e.displays.empty()) {
        out += ",\"displays\":{";
        for (size_t i = 0; i < e.displays.size(); ++i) {
            if (i) out += ',';
            json_string(out, e.displays[i].name);
            out += ":{";
            bool first = true;
            char buf[32];
            if (e.displays[i].inner >= 0) {
                std::snprintf(buf, sizeof buf, "%.10g", e.displays[i].inner);
                out += std::string("\"inner\":") + buf;
                first = false;
            }
            if (e.displays[i].outer >= 0) {
                std::snprintf(buf, sizeof buf, "%.10g", e.displays[i].outer);
                out += std::string(first ? "" : ",") + "\"outer\":" + buf;
            }
            out += "}";
        }
        out += "}";
    }
    out += "}";
    return out;
}

}  // namespace hypr
