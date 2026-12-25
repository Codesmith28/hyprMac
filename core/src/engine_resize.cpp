// Engine: user-driven resizes (dragging a window edge, keyboard steps). They only move split ratios;
// the plan is recomputed from the tree like any other change.
#include "hypr/engine.hpp"

#include <algorithm>
#include <cmath>
#include <optional>

namespace hypr {

namespace {

// 0 = left, 1 = right (vertical splits); 2 = top, 3 = bottom (horizontal splits).
double edge_value(const Rect &r, int edge) {
    return edge == 0 ? r.x : edge == 1 ? r.right() : edge == 2 ? r.y : r.bottom();
}

Rect subtree_rect(const LayoutResult &l, const Node *n) {
    std::vector<WindowId> ids;
    LayoutTree::collect(n, ids);
    double x0 = 1e18, y0 = 1e18, x1 = -1e18, y1 = -1e18;
    for (WindowId id : ids) {
        if (auto f = find_frame(l, id)) {
            x0 = std::min(x0, f->x);
            y0 = std::min(y0, f->y);
            x1 = std::max(x1, f->right());
            y1 = std::max(y1, f->bottom());
        }
    }
    return {x0, y0, x1 - x0, y1 - y0};
}

} // namespace

MinSize Engine::subtree_min(const Node *n, double g) const {
    if (n->is_leaf()) {
        const MinSize m = min_size(n->window);
        return {std::max(m.w, 1.0), std::max(m.h, 1.0)};
    }
    const MinSize a = subtree_min(n->child[0].get(), g);
    const MinSize b = subtree_min(n->child[1].get(), g);
    if (n->orientation == Orientation::Vertical) return {a.w + b.w + g, std::max(a.h, b.h)};
    return {std::max(a.w, b.w), a.h + b.h + g};
}

// Keeps the first child's length `l1` (of `avail` along the split axis) large enough for both subtrees'
// minimum sizes; when they cannot both fit, `l1` is left as is.
double Engine::clamp_to_child_mins(const Node *split, bool vertical, double avail, double gap, double l1) const {
    const MinSize m1 = subtree_min(split->child[0].get(), gap);
    const MinSize m2 = subtree_min(split->child[1].get(), gap);
    const double lo = vertical ? m1.w : m1.h;
    const double hi = avail - (vertical ? m2.w : m2.h);
    return lo <= hi ? std::clamp(l1, lo, hi) : l1;
}

hm_status Engine::resize(WindowId w, const Rect &desired, Plan &out) {
    if (w == 0 || !is_valid_rect(desired)) return HM_ERR_INVALID_ARGUMENT;
    Space *space = tiled_space(w);
    if (!space) return HM_ERR_UNKNOWN_WINDOW;

    constexpr double kEdgeEps = 0.5;
    const std::optional<Rect> cur = find_frame(layout(*space), w);
    if (!cur) return HM_ERR_UNKNOWN_WINDOW;
    // A zoomed window's edges are the screen's, not its tile's: leave the tree alone and snap it back.
    if (zoomed_window(space->id) == w) {
        make_plan(*space, out);
        return HM_OK;
    }
    space->zoomed = 0;

    struct Task {
        const Node *split;
        int edge;
        int depth;
    };
    std::vector<Task> tasks;
    for (int edge = 0; edge < 4; ++edge) {
        const bool vertical = edge < 2;
        if (std::abs(edge_value(desired, edge) - edge_value(*cur, edge)) <= kEdgeEps) continue;
        const bool want_second = edge == 0 || edge == 2; // left/top edge: window in the SECOND child
        const Orientation o = vertical ? Orientation::Vertical : Orientation::Horizontal;
        const Node *child = space->tree.find(w);
        for (const Node *p = child->parent; p; child = p, p = p->parent) {
            if (p->orientation != o) continue;
            if ((p->child[want_second ? 1 : 0].get()) == child) break;
        }
        const Node *split = child ? child->parent : nullptr;
        if (!split) continue;
        int depth = 0;
        for (const Node *p = split; p->parent; p = p->parent) ++depth;
        tasks.push_back({split, edge, depth});
    }
    std::sort(tasks.begin(), tasks.end(), [](const Task &a, const Task &b) { return a.depth < b.depth; });

    const double g = effective_config(*space, false).inner_gap;

    for (const Task &t : tasks) {
        const LayoutResult l = layout(*space); // earlier tasks may have moved this split's rect
        const Rect r = subtree_rect(l, t.split);
        const bool vertical = t.edge < 2;
        const double start = vertical ? r.x : r.y;
        const double length = vertical ? r.w : r.h;
        const double avail = length - g;
        if (!(avail > 0)) continue;
        const double boundary = edge_value(desired, t.edge);
        // Right/bottom edge: the first child ends at the boundary; left/top: the second child starts there.
        double l1 = (t.edge == 1 || t.edge == 3) ? boundary - start : boundary - g - start;
        l1 = std::clamp(l1, avail * kMinRatio, avail * kMaxRatio);
        l1 = clamp_to_child_mins(t.split, vertical, avail, g, l1);
        space->tree.set_ratio(t.split, l1 / avail);
    }

    make_plan(*space, out);
    return HM_OK;
}

hm_status Engine::resize_step(WindowId w, Direction dir, Plan &out) {
    if (w == 0) return HM_ERR_INVALID_ARGUMENT;
    Space *space = tiled_space(w);
    if (!space) return HM_ERR_UNKNOWN_WINDOW;
    space->zoomed = 0;

    const bool vertical = dir == Direction::Left || dir == Direction::Right;
    const bool grow_first = dir == Direction::Right || dir == Direction::Down; // boundary moves +
    const Orientation o = vertical ? Orientation::Vertical : Orientation::Horizontal;
    // The window's own edge in `dir` is a boundary when it sits in the first child (right/down)
    // or the second child (left/up) of a split on that axis. Otherwise any split on the axis will do.
    const Node *split = nullptr, *fallback = nullptr;
    const Node *child = space->tree.find(w);
    for (const Node *p = child->parent; p; child = p, p = p->parent) {
        if (p->orientation != o) continue;
        if (!fallback) fallback = p;
        if (p->child[grow_first ? 0 : 1].get() == child) {
            split = p;
            break;
        }
    }
    if (!split) split = fallback;
    if (split) {
        const LayoutResult l = layout(*space);
        const Rect r = subtree_rect(l, split);
        const Rect r0 = subtree_rect(l, split->child[0].get());
        const double gap = effective_config(*space, false).inner_gap;
        const double avail = (vertical ? r.w : r.h) - gap;
        if (avail > 0) {
            // Step from where the boundary is drawn now: minimum sizes may have shifted it away
            // from the stored ratio, and a key press must move what the user sees.
            const double shown = std::clamp((vertical ? r0.w : r0.h) / avail, kMinRatio, kMaxRatio);
            double target = std::clamp(shown + (grow_first ? 1 : -1) * cfg_.resize_step / 100.0, kMinRatio, kMaxRatio);
            target = clamp_to_child_mins(split, vertical, avail, gap, avail * target) / avail;
            target = grow_first ? std::max(target, shown) : std::min(target, shown); // never against the key
            space->tree.set_ratio(split, target);
        }
    }
    make_plan(*space, out);
    return HM_OK;
}

} // namespace hypr
