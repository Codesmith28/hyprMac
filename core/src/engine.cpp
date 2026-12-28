#include "hypr/engine.hpp"

#include <algorithm>
#include <cinttypes>
#include <cstdio>
#include <cmath>
#include <functional>
#include <optional>

namespace hypr {

namespace {

// Per axis: a positive value replaces the stored one, 0 (or negative) means
// "unknown on this axis" and keeps it. The executor reports only the axis
// that overflowed, so a later report must not erase the other axis.
void merge_min(MinSize &into, double w, double h) {
    if (w > 0) into.w = w;
    if (h > 0) into.h = h;
}

bool is_valid_frame(const Rect &r) {
    return is_valid_rect(r) && r.w > 0 && r.h > 0;
}

bool frames_identical(const Rect &a, const Rect &b) {
    return std::abs(a.x - b.x) <= 0.5 &&
           std::abs(a.y - b.y) <= 0.5 &&
           std::abs(a.w - b.w) <= 0.5 &&
           std::abs(a.h - b.h) <= 0.5;
}

bool pairwise_precedes(const Rect &a, std::size_t a_idx,
                       const Rect &b, std::size_t b_idx) {
    if (!is_valid_frame(a) || !is_valid_frame(b) || frames_identical(a, b)) {
        return a_idx > b_idx;
    }

    const double overlap_y = std::max(0.0, std::min(a.bottom(), b.bottom()) - std::max(a.y, b.y));
    const double min_h = std::min(a.h, b.h);
    const bool substantial_overlap = (min_h > 0 && overlap_y >= 0.5 * min_h);

    if (substantial_overlap) {
        if (std::abs(a.x - b.x) > 0.5) return a.x < b.x;
        if (std::abs(a.y - b.y) > 0.5) return a.y < b.y;
    } else {
        if (std::abs(a.y - b.y) > 0.5) return a.y < b.y;
        if (std::abs(a.x - b.x) > 0.5) return a.x < b.x;
    }

    return a_idx > b_idx;
}

// Insertion order for the first fill of an empty space: each window scores one point per other
// window it precedes on screen, and the highest score goes in first, so the dwindle follows the
// arrangement the user already has.
std::vector<WindowId> insertion_order_by_position(const std::vector<WindowId> &inserts,
                                                  const std::vector<WindowInfo> &windows) {
    std::unordered_map<WindowId, Rect> frames;
    frames.reserve(windows.size());
    for (const WindowInfo &w : windows) frames.emplace(w.id, w.frame);

    const std::size_t n = inserts.size();
    std::vector<int> scores(n, 0);
    for (std::size_t i = 0; i < n; ++i)
        for (std::size_t j = 0; j < n; ++j)
            if (i != j && pairwise_precedes(frames[inserts[i]], i, frames[inserts[j]], j)) scores[i]++;

    std::vector<std::size_t> order(n);
    for (std::size_t i = 0; i < n; ++i) order[i] = i;
    std::sort(order.begin(), order.end(), [&](std::size_t i, std::size_t j) {
        if (scores[i] != scores[j]) return scores[i] > scores[j];
        return i > j;
    });

    std::vector<WindowId> out;
    out.reserve(n);
    for (std::size_t idx : order) out.push_back(inserts[idx]);
    return out;
}

void equalize_splits(LayoutTree &tree, const Node *n, double ratio) {
    if (n->is_leaf()) return;
    tree.set_ratio(n, ratio);
    equalize_splits(tree, n->child[0].get(), ratio);
    equalize_splits(tree, n->child[1].get(), ratio);
}

} // namespace

Engine::Engine(const Config &cfg) : cfg_(cfg) {}

hm_status Engine::set_config(const Config &cfg) {
    if (!hypr::validate(cfg).empty()) return HM_ERR_CONFIG;
    cfg_ = cfg;
    return HM_OK;
}

hm_status Engine::validate(const Snapshot &s) {
    if (s.space == 0 || !is_valid_rect(s.usable)) return HM_ERR_INVALID_ARGUMENT;
    for (const WindowInfo &w : s.windows) {
        if (w.id == 0) return HM_ERR_INVALID_ARGUMENT;
        if (static_cast<unsigned>(w.state) > static_cast<unsigned>(WindowState::Hidden))
            return HM_ERR_INVALID_ARGUMENT;
        if (!is_valid_rect(w.frame) || !is_valid_scalar(w.min_w) || !is_valid_scalar(w.min_h)) return HM_ERR_INVALID_ARGUMENT;
    }
    return HM_OK;
}

MinSize Engine::min_size(WindowId w) const {
    auto it = mins_.find(w);
    if (it == mins_.end()) return {};
    return {std::max(it->second.hint.w, it->second.reported.w), std::max(it->second.hint.h, it->second.reported.h)};
}

hm_status Engine::set_display_gaps(DisplayId display, double inner, double outer) {
    auto ok = [](double v) { return !std::isnan(v) && (v < 0 || v <= kMaxGap); };
    if (!ok(inner) || !ok(outer)) return HM_ERR_CONFIG;
    if (inner < 0 && outer < 0)
        display_gaps_.erase(display);
    else
        display_gaps_[display] = {inner, outer};
    return HM_OK;
}

Config Engine::effective_config(const Space &space, bool smart) const {
    Config c = cfg_;
    if (auto it = display_gaps_.find(space.display); it != display_gaps_.end()) {
        if (it->second.first >= 0) c.inner_gap = it->second.first;
        if (it->second.second >= 0) c.outer_gap = it->second.second;
    }
    if (smart && smart_gaps_ && space.tree.leaf_count() == 1) c.inner_gap = c.outer_gap = 0;
    return c;
}

LayoutResult Engine::layout(const Space &space, bool smart) const {
    return compute_layout(space.tree, space.usable, effective_config(space, smart),
                          [this](WindowId w) { return min_size(w); });
}

LayoutResult Engine::layout_of(SpaceId id) const {
    const Space *space = model_.find_space(id);
    return space ? layout(*space) : LayoutResult{};
}

void Engine::make_plan(Space &space, Plan &out) {
    LayoutResult l = layout(space);
    if (space.zoomed != 0 && (!space.tree.contains(space.zoomed) || space.tree.leaf_count() < 2)) space.zoomed = 0;
    if (space.zoomed != 0) {
        for (Placement &p : l.placements)
            if (p.id == space.zoomed) p.frame = l.root;
    }
    Plan p;
    p.space = space.id;
    p.placements = std::move(l.placements);
    p.revision = ++revision_;
    out = std::move(p);
}

Space *Engine::tiled_space(WindowId w) {
    const SpaceId sid = model_.tree_space_of(w);
    return sid ? model_.find_space(sid) : nullptr;
}

WindowId Engine::choose_target(const Space &space, const Snapshot &s,
                               const std::unordered_set<WindowId> &pending) const {
    const LayoutTree &t = space.tree;
    for (WindowId w : {s.under_cursor, s.focused})
        if (w != 0 && !pending.count(w) && t.contains(w)) return w;
    if (space.last_inserted != 0 && t.contains(space.last_inserted)) return space.last_inserted;
    for (const WindowInfo &w : s.windows)
        if (t.contains(w.id)) return w.id;
    return LayoutTree::first_leaf(t.root());
}

void Engine::dwindle_insert(Space &space, WindowId w, const Snapshot &s,
                            const std::unordered_set<WindowId> &pending) {
    if (space.tree.empty()) {
        model_.insert_root(space, w);
        return;
    }
    const WindowId target = choose_target(space, s, pending);
    const LayoutResult l = layout(space, false);
    const Rect r = find_frame(l, target).value_or(l.root);
    model_.split_leaf(space, target, w, dwindle_orientation(r), cfg_.split_ratio, false);
}

void Engine::restore(Space &space, WindowId w, const Snapshot &s, const std::unordered_set<WindowId> &pending) {
    const Ghost g = *model_.ghost(w);
    model_.drop_ghost(w);
    if (g.sibling != 0) {
        if (const Node *node = space.tree.find(g.sibling)) {
            const std::unordered_set<WindowId> allowed(g.sibling_subtree.begin(), g.sibling_subtree.end());
            auto all_allowed = [&](const Node *n) {
                std::vector<WindowId> ws;
                LayoutTree::collect(n, ws);
                return std::all_of(ws.begin(), ws.end(), [&](WindowId x) { return allowed.count(x) != 0; });
            };
            while (node->parent && all_allowed(node->parent)) node = node->parent;
            model_.wrap(space, node, w, g.orientation, g.ratio, g.was_first);
            return;
        }
    }
    dwindle_insert(space, w, s, pending);
}

// Tree windows absent from the snapshot are gone for good.
void Engine::remove_absent_windows(Space &space, const Snapshot &s) {
    std::unordered_set<WindowId> present;
    for (const WindowInfo &w : s.windows) present.insert(w.id);
    for (WindowId w : space.tree.windows()) {
        if (present.count(w)) continue;
        model_.remove(w, false);
    }
}

// Walks the snapshot and takes windows out of the model that no longer belong in this space's tree
// (floating: no ghost; minimized/fullscreen/hidden: ghost). Tiled windows that need a place in this
// tree are returned: `restores` have a ghost here, `inserts` are new to it.
void Engine::sort_window_states(const Snapshot &s, std::vector<WindowId> &restores, std::vector<WindowId> &inserts) {
    for (const WindowInfo &w : s.windows) {
        const SpaceId in_tree = model_.tree_space_of(w.id);
        switch (w.state) {
        case WindowState::Tiled:
            if (in_tree == s.space) break;
            if (in_tree != 0) {
                model_.remove(w.id, false); // moved from another space
                inserts.push_back(w.id);
            } else if (const Ghost *g = model_.ghost(w.id)) {
                if (g->space == s.space) {
                    restores.push_back(w.id);
                } else {
                    model_.drop_ghost(w.id);
                    inserts.push_back(w.id);
                }
            } else {
                inserts.push_back(w.id);
            }
            break;
        case WindowState::Floating:
            if (in_tree != 0) model_.remove(w.id, false);
            model_.drop_ghost(w.id);
            break;
        case WindowState::Minimized:
        case WindowState::Fullscreen:
        case WindowState::Hidden:
            if (in_tree != 0) model_.remove(w.id, true);
            break;
        }
    }
}

hm_status Engine::reconcile(const Snapshot &s, Plan &out) {
    if (hm_status st = validate(s); st != HM_OK) return st;

    // First occurrence of each id wins.
    Snapshot snap;
    snap.display = s.display;
    snap.space = s.space;
    snap.usable = s.usable;
    snap.focused = s.focused;
    snap.under_cursor = s.under_cursor;
    snap.windows.reserve(s.windows.size());
    {
        std::unordered_set<WindowId> seen;
        for (const WindowInfo &w : s.windows)
            if (seen.insert(w.id).second) snap.windows.push_back(w);
    }

    Space &space = model_.upsert_space(snap.space, snap.display, snap.usable);

    for (const WindowInfo &w : snap.windows) {
        if (w.min_w > 0 || w.min_h > 0) merge_min(mins_[w.id].hint, w.min_w, w.min_h);
    }

    remove_absent_windows(space, snap);

    std::vector<WindowId> restores;
    std::vector<WindowId> inserts;
    sort_window_states(snap, restores, inserts);

    std::unordered_set<WindowId> pending(restores.begin(), restores.end());
    pending.insert(inserts.begin(), inserts.end());

    std::sort(restores.begin(), restores.end(),
              [this](WindowId a, WindowId b) { return model_.ghost(a)->seq > model_.ghost(b)->seq; });
    for (WindowId w : restores) restore(space, w, snap, pending);

    const std::vector<WindowId> order = (space.tree.empty() && inserts.size() > 1)
                                            ? insertion_order_by_position(inserts, snap.windows)
                                            : std::vector<WindowId>(inserts.rbegin(), inserts.rend());
    for (WindowId w : order) dwindle_insert(space, w, snap, pending);

    // Zoom survives only while nothing joins the space and focus stays on the zoomed window.
    if (space.zoomed != 0) {
        const bool focus_moved = snap.focused != 0 && snap.focused != space.zoomed && space.tree.contains(snap.focused);
        if (!restores.empty() || !inserts.empty() || focus_moved) space.zoomed = 0;
    }

    make_plan(space, out);
    return HM_OK;
}

hm_status Engine::relayout(SpaceId id, Plan &out) {
    Space *space = model_.find_space(id);
    if (!space) return HM_ERR_UNKNOWN_SPACE;
    make_plan(*space, out);
    return HM_OK;
}

hm_status Engine::report_min_size(WindowId w, double min_w, double min_h) {
    if (w == 0 || !is_valid_scalar(min_w) || !is_valid_scalar(min_h) || min_w < 0 || min_h < 0) return HM_ERR_INVALID_ARGUMENT;
    if (model_.space_of(w) == 0) return HM_ERR_UNKNOWN_WINDOW;
    merge_min(mins_[w].reported, min_w, min_h);
    return HM_OK;
}

void Engine::reset_min_sizes() {
    for (auto &entry : mins_) entry.second.reported = {};
}

hm_status Engine::swap(WindowId a, WindowId b, Plan &out) {
    if (a == 0 || b == 0) return HM_ERR_INVALID_ARGUMENT;
    const SpaceId sa = model_.tree_space_of(a);
    const SpaceId sb = model_.tree_space_of(b);
    if (sa == 0 || sb == 0) return HM_ERR_UNKNOWN_WINDOW;
    if (sa != sb) return HM_ERR_INVALID_ARGUMENT;
    model_.swap(a, b);
    Space &space = *model_.find_space(sa);
    space.zoomed = 0;
    make_plan(space, out);
    return HM_OK;
}

hm_status Engine::check_drop(WindowId w, WindowId target, double x, double y) const {
    if (w == 0 || target == 0 || w == target || !is_valid_scalar(x) || !is_valid_scalar(y))
        return HM_ERR_INVALID_ARGUMENT;
    const SpaceId sid = model_.tree_space_of(w);
    const SpaceId target_sid = model_.tree_space_of(target);
    if (sid == 0 || target_sid == 0) return HM_ERR_UNKNOWN_WINDOW;
    return sid == target_sid ? HM_OK : HM_ERR_INVALID_ARGUMENT;
}

std::pair<Orientation, bool> Engine::drop_split(const Space &space, WindowId target, double x, double y) const {
    const LayoutResult l = layout(space, false);
    const Rect r = find_frame(l, target).value_or(l.root);
    // The tile's diagonals cut it into four triangles, one per side (Hyprland's smart_split).
    const double dx = (x - r.x) / r.w - 0.5, dy = (y - r.y) / r.h - 0.5;
    if (std::abs(dx) >= std::abs(dy)) return {Orientation::Vertical, dx < 0};
    return {Orientation::Horizontal, dy < 0};
}

hm_status Engine::drop(WindowId w, WindowId target, double x, double y, Plan &out) {
    if (hm_status st = check_drop(w, target, x, y); st != HM_OK) return st;
    Space &space = *tiled_space(w);
    space.zoomed = 0;
    model_.remove(w, false);
    const auto [o, first] = drop_split(space, target, x, y);
    model_.split_leaf(space, target, w, o, cfg_.split_ratio, first);
    make_plan(space, out);
    return HM_OK;
}

hm_status Engine::preview_drop(WindowId w, WindowId target, double x, double y, Rect &out) const {
    if (hm_status st = check_drop(w, target, x, y); st != HM_OK) return st;
    const Space &space = *model_.find_space(model_.tree_space_of(w));
    Space trial;
    trial.display = space.display;
    trial.usable = space.usable;
    trial.tree = space.tree.clone();
    trial.tree.remove(w);
    const auto [o, first] = drop_split(trial, target, x, y);
    trial.tree.split_leaf(target, w, o, cfg_.split_ratio, first);
    out = find_frame(layout(trial), w).value_or(Rect{});
    return HM_OK;
}

hm_status Engine::equalize(SpaceId id, Plan &out) {
    Space *space = model_.find_space(id);
    if (!space) return HM_ERR_UNKNOWN_SPACE;
    space->zoomed = 0;
    if (space->tree.root()) equalize_splits(space->tree, space->tree.root(), cfg_.split_ratio);
    make_plan(*space, out);
    return HM_OK;
}

hm_status Engine::rotate_split(WindowId w, Plan &out) {
    if (w == 0) return HM_ERR_INVALID_ARGUMENT;
    Space *space = tiled_space(w);
    if (!space) return HM_ERR_UNKNOWN_WINDOW;
    space->zoomed = 0;
    if (const Node *parent = space->tree.find(w)->parent)
        space->tree.set_orientation(parent, parent->orientation == Orientation::Vertical ? Orientation::Horizontal
                                                                                         : Orientation::Vertical);
    make_plan(*space, out);
    return HM_OK;
}

hm_status Engine::toggle_zoom(WindowId w, Plan &out) {
    if (w == 0) return HM_ERR_INVALID_ARGUMENT;
    Space *space = tiled_space(w);
    if (!space) return HM_ERR_UNKNOWN_WINDOW;
    // A lone window already fills the space; there is nothing to zoom.
    space->zoomed = (space->zoomed == w || space->tree.leaf_count() < 2) ? 0 : w;
    make_plan(*space, out);
    return HM_OK;
}

WindowId Engine::zoomed_window(SpaceId id) const {
    const Space *space = model_.find_space(id);
    if (!space || space->zoomed == 0 || !space->tree.contains(space->zoomed) || space->tree.leaf_count() < 2) return 0;
    return space->zoomed;
}

void Engine::clear_zoom(SpaceId id) {
    if (id != 0) {
        if (Space *space = model_.find_space(id)) space->zoomed = 0;
        return;
    }
    for (const auto &[sid, ignored] : model_.spaces()) {
        (void)ignored;
        model_.find_space(sid)->zoomed = 0;
    }
}

hm_status Engine::move_to_space(WindowId w, SpaceId target, Plan &target_plan, Plan &source_plan) {
    if (w == 0 || target == 0) return HM_ERR_INVALID_ARGUMENT;
    const SpaceId src = model_.tree_space_of(w);
    if (src == 0) return HM_ERR_UNKNOWN_WINDOW;
    if (src == target) return HM_ERR_INVALID_ARGUMENT;
    Space *to = model_.find_space(target);
    if (!to) return HM_ERR_UNKNOWN_SPACE;
    Space *from = model_.find_space(src);
    model_.remove(w, false);
    from->zoomed = 0;
    to->zoomed = 0;
    if (to->tree.empty()) {
        model_.insert_root(*to, w);
    } else {
        const WindowId anchor = (to->last_inserted != 0 && to->tree.contains(to->last_inserted))
                                    ? to->last_inserted
                                    : LayoutTree::first_leaf(to->tree.root());
        const LayoutResult l = layout(*to);
        const Rect r = find_frame(l, anchor).value_or(l.root);
        model_.split_leaf(*to, anchor, w, dwindle_orientation(r), cfg_.split_ratio, false);
    }
    make_plan(*to, target_plan);
    make_plan(*from, source_plan);
    return HM_OK;
}

void Engine::forget_window(WindowId w) {
    if (w == 0) return;
    model_.forget_window(w);
    mins_.erase(w);
}

void Engine::forget_space(SpaceId id) {
    model_.forget_space(id);
}

std::size_t Engine::tiled_count(SpaceId id) const {
    const Space *space = model_.find_space(id);
    return space ? space->tree.leaf_count() : 0;
}

std::string Engine::debug_dump(SpaceId id) const {
    const Space *space = model_.find_space(id);
    if (!space) return {};
    const LayoutResult l = layout(*space);
    char line[256];
    std::string out;
    std::snprintf(line, sizeof line, "space %" PRIu64 " display %" PRIu32 " usable %s leaves %zu\n", space->id,
                  space->display, to_string(space->usable).c_str(), space->tree.leaf_count());
    out += line;
    if (space->tree.empty()) out += "(empty)\n";
    std::function<void(const Node *, int)> walk = [&](const Node *n, int depth) {
        const std::string indent(static_cast<std::size_t>(depth) * 2, ' ');
        if (n->is_leaf()) {
            const Rect r = find_frame(l, n->window).value_or(Rect{});
            std::snprintf(line, sizeof line, "%swin 0x%" PRIx64 " %s\n", indent.c_str(), n->window,
                          to_string(r).c_str());
            out += line;
            return;
        }
        std::snprintf(line, sizeof line, "%s%s %.4f\n", indent.c_str(), to_string(n->orientation), n->ratio);
        out += line;
        walk(n->child[0].get(), depth + 1);
        walk(n->child[1].get(), depth + 1);
    };
    if (space->tree.root()) walk(space->tree.root(), 0);
    for (const auto &[w, g] : model_.ghosts_of(id)) {
        std::snprintf(line, sizeof line, "ghost 0x%" PRIx64 " sibling 0x%" PRIx64 " %s %s %.4f\n", w, g.sibling,
                      g.was_first ? "first" : "second", to_string(g.orientation), g.ratio);
        out += line;
    }
    return out;
}

} // namespace hypr
