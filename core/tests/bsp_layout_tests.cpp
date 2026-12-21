#include "layout_support.hpp"

#include "hypr/bsp_layout.hpp"

#include <unordered_map>

using namespace hypr;
using hypr::test::expected_gap_area;
using hypr::test::frame;
using hypr::test::layout_problem;

namespace {

const Rect kScreen{0, 0, 1440, 900};

LayoutTree pair(Orientation o = Orientation::Vertical, double ratio = 0.5) {
    LayoutTree t;
    t.insert_root(1);
    t.insert(1, 2, o, ratio);
    return t;
}

// Build n windows the way the engine does without focus: each new window splits
// the most recently inserted leaf along its longer side.
LayoutTree dwindle(int n, const Rect &usable, const Config &cfg) {
    LayoutTree t;
    t.insert_root(1);
    for (WindowId w = 2; w <= static_cast<WindowId>(n); ++w) {
        const LayoutResult l = compute_layout(t, usable, cfg);
        t.insert(w - 1, w, dwindle_orientation(frame(l, w - 1)), cfg.split_ratio);
    }
    return t;
}

MinSizeLookup mins(std::unordered_map<WindowId, MinSize> m) {
    return [m = std::move(m)](WindowId w) {
        auto it = m.find(w);
        return it == m.end() ? MinSize{} : it->second;
    };
}

} // namespace

TEST_SUITE("bsp_layout") {

TEST_CASE("blueprint: 1440x900, outer 12, inner 8") {
    const LayoutResult l = compute_layout(pair(), kScreen, hypr::test::legacy_gaps_config());
    CHECK_RECT(l.root, 12, 12, 1416, 876);
    REQUIRE(l.placements.size() == 2);
    CHECK(l.placements[0].id == 1);
    CHECK_RECT(frame(l, 1), 12, 12, 704, 876);
    CHECK_RECT(frame(l, 2), 724, 12, 704, 876);
    CHECK_FALSE(l.degenerate);
    CHECK(l.gap_area == doctest::Approx(8 * 876));
}

TEST_CASE("a single window gets exactly R") {
    LayoutTree t;
    t.insert_root(1);
    const LayoutResult l = compute_layout(t, kScreen, hypr::test::legacy_gaps_config());
    CHECK_RECT(frame(l, 1), 12, 12, 1416, 876);
    CHECK(l.gap_area == 0);
}

TEST_CASE("an empty tree has no placements") {
    const LayoutResult l = compute_layout(LayoutTree{}, kScreen, hypr::test::legacy_gaps_config());
    CHECK(l.placements.empty());
    CHECK_RECT(l.root, 12, 12, 1416, 876);
}

TEST_CASE("nested gaps are local to each split") {
    LayoutTree t = pair();
    t.insert(2, 3, Orientation::Horizontal, 0.5);
    const LayoutResult l = compute_layout(t, kScreen, hypr::test::legacy_gaps_config());
    CHECK_RECT(frame(l, 1), 12, 12, 704, 876);
    CHECK_RECT(frame(l, 2), 724, 12, 704, 434);
    CHECK_RECT(frame(l, 3), 724, 454, 704, 434);
    CHECK(frame(l, 3).y - frame(l, 2).bottom() == doctest::Approx(8));
    CHECK(frame(l, 2).x - frame(l, 1).right() == doctest::Approx(8));
    CHECK(layout_problem(l, kScreen, 12) == "");
}

TEST_CASE("zero gaps tile edge to edge") {
    const LayoutResult l = compute_layout(pair(), kScreen, Config{0, 0, 0.5});
    CHECK_RECT(frame(l, 1), 0, 0, 720, 900);
    CHECK_RECT(frame(l, 2), 720, 0, 720, 900);
    CHECK(l.gap_area == 0);
}

TEST_CASE("split ratio goes to the first child") {
    const LayoutResult l = compute_layout(pair(Orientation::Vertical, 0.3), kScreen, hypr::test::legacy_gaps_config());
    CHECK_RECT(frame(l, 1), 12, 12, 422.4, 876);
    CHECK_RECT(frame(l, 2), 442.4, 12, 985.6, 876);
}

TEST_CASE("5 and 8 windows: area identity, no overlap, inside R") {
    for (int n : {5, 8}) {
        CAPTURE(n);
        const LayoutTree t = dwindle(n, kScreen, hypr::test::legacy_gaps_config());
        const LayoutResult l = compute_layout(t, kScreen, hypr::test::legacy_gaps_config());
        CHECK(l.placements.size() == static_cast<std::size_t>(n));
        CHECK_FALSE(l.degenerate);
        CHECK(layout_problem(l, kScreen, 12) == "");
        CHECK(l.gap_area == doctest::Approx(expected_gap_area(t.root(), l, 8)));
    }
    const LayoutResult l5 = compute_layout(dwindle(5, kScreen, hypr::test::legacy_gaps_config()), kScreen, hypr::test::legacy_gaps_config());
    CHECK_RECT(frame(l5, 4), 1080, 454, 348, 213);
    CHECK_RECT(frame(l5, 5), 1080, 675, 348, 213);
}

TEST_CASE("200 pt gaps on a small screen shrink the gap instead of going negative") {
    const Config cfg{200, 200, 0.5};
    const Rect usable{0, 0, 600, 500};
    const LayoutResult l = compute_layout(pair(), usable, cfg);
    CHECK_RECT(l.root, 200, 200, 200, 100);
    CHECK(l.degenerate);
    CHECK_RECT(frame(l, 1), 200, 200, 1, 100);
    CHECK_RECT(frame(l, 2), 399, 200, 1, 100);
    CHECK(layout_problem(l, usable, 200) == "");
}

TEST_CASE("outer gap larger than the screen clamps R to 1x1 without NaN") {
    const Config cfg{200, 200, 0.5};
    const Rect usable{0, 0, 300, 200};
    LayoutTree t = pair();
    t.insert(2, 3, Orientation::Horizontal, 0.5);
    const LayoutResult l = compute_layout(t, usable, cfg);
    CHECK(l.degenerate);
    CHECK_RECT(l.root, 149.5, 99.5, 1, 1);
    for (const auto &p : l.placements) {
        CHECK(is_valid_rect(p.frame));
        CHECK(p.frame.w >= 1);
        CHECK(p.frame.h >= 1);
    }
    LayoutTree single;
    single.insert_root(1);
    CHECK_RECT(frame(compute_layout(single, {0, 0, -50, 0}, cfg), 1), -25.5, -0.5, 1, 1);
}

TEST_CASE("second display at a negative x origin") {
    const Rect usable{-1920, 25, 1920, 1055};
    const LayoutResult l = compute_layout(pair(), usable, hypr::test::legacy_gaps_config());
    CHECK_RECT(frame(l, 1), -1908, 37, 944, 1031);
    CHECK_RECT(frame(l, 2), -956, 37, 944, 1031);
    CHECK(layout_problem(l, usable, 12) == "");
}

TEST_CASE("display above the primary (negative y)") {
    const Rect usable{0, -1080, 1920, 1080};
    const LayoutResult l = compute_layout(pair(), usable, hypr::test::legacy_gaps_config());
    CHECK_RECT(frame(l, 1), 12, -1068, 944, 1056);
    CHECK_RECT(frame(l, 2), 964, -1068, 944, 1056);
}

TEST_CASE("dwindle orientation follows the longer side, ties are vertical") {
    CHECK(dwindle_orientation({0, 0, 10, 5}) == Orientation::Vertical);
    CHECK(dwindle_orientation({0, 0, 5, 10}) == Orientation::Horizontal);
    CHECK(dwindle_orientation({0, 0, 10, 10}) == Orientation::Vertical);
    CHECK(dwindle_orientation({-100, -100, 704, 876}) == Orientation::Horizontal);
}

TEST_CASE("min size on the first child shifts the split") {
    LayoutTree t = pair();
    const LayoutResult l = compute_layout(t, kScreen, hypr::test::legacy_gaps_config(), mins({{1, {900, 0}}}));
    CHECK_RECT(frame(l, 1), 12, 12, 900, 876);
    CHECK_RECT(frame(l, 2), 920, 12, 508, 876);
    CHECK(t.root()->ratio == 0.5); // stored ratio untouched
    CHECK_FALSE(l.degenerate);
}

TEST_CASE("min size on the second child shifts the split") {
    const LayoutResult l = compute_layout(pair(), kScreen, hypr::test::legacy_gaps_config(), mins({{2, {1000, 0}}}));
    CHECK_RECT(frame(l, 1), 12, 12, 408, 876);
    CHECK_RECT(frame(l, 2), 428, 12, 1000, 876);
}

TEST_CASE("min height on a horizontal split") {
    const LayoutResult l = compute_layout(pair(Orientation::Horizontal), kScreen, hypr::test::legacy_gaps_config(), mins({{1, {0, 600}}}));
    CHECK_RECT(frame(l, 1), 12, 12, 1416, 600);
    CHECK_RECT(frame(l, 2), 12, 620, 1416, 268);
}

TEST_CASE("unsatisfiable minimums divide in proportion") {
    const LayoutResult l = compute_layout(pair(), kScreen, hypr::test::legacy_gaps_config(), mins({{1, {900, 0}}, {2, {700, 0}}}));
    CHECK_RECT(frame(l, 1), 12, 12, 792, 876);
    CHECK_RECT(frame(l, 2), 812, 12, 616, 876);
    CHECK(layout_problem(l, kScreen, 12) == "");

    // A minimum across the split axis larger than the screen: accept the shortfall.
    const LayoutResult tall = compute_layout(pair(), kScreen, hypr::test::legacy_gaps_config(), mins({{1, {0, 5000}}}));
    CHECK_RECT(frame(tall, 1), 12, 12, 704, 876);

    // One huge minimum leaves the other tile at its 1 pt floor, still inside R.
    const LayoutResult huge = compute_layout(pair(), kScreen, hypr::test::legacy_gaps_config(), mins({{1, {1500, 0}}}));
    CHECK(frame(huge, 2).w == doctest::Approx(1));
    CHECK(layout_problem(huge, kScreen, 12) == "");
}

TEST_CASE("nested minimums along the same axis include the inner gap") {
    LayoutTree t;
    t.insert_root(1);
    t.insert(1, 2, Orientation::Vertical, 0.5);
    t.insert(2, 3, Orientation::Vertical, 0.5); // A | (B | C)
    const LayoutResult l = compute_layout(t, kScreen, hypr::test::legacy_gaps_config(), mins({{2, {400, 0}}, {3, {400, 0}}}));
    CHECK_RECT(frame(l, 1), 12, 12, 600, 876);
    CHECK_RECT(frame(l, 2), 620, 12, 400, 876);
    CHECK_RECT(frame(l, 3), 1028, 12, 400, 876);
}

TEST_CASE("nested minimums across the axis use the max") {
    LayoutTree t = pair();
    t.insert(2, 3, Orientation::Horizontal, 0.5); // A | (B / C)
    const LayoutResult l = compute_layout(t, kScreen, hypr::test::legacy_gaps_config(), mins({{3, {900, 0}}}));
    CHECK_RECT(frame(l, 1), 12, 12, 508, 876);
    CHECK_RECT(frame(l, 2), 528, 12, 900, 434);
    CHECK_RECT(frame(l, 3), 528, 454, 900, 434);
}

TEST_CASE("a minimum deep in the tree shrinks siblings at every ancestor level") {
    LayoutTree t;
    t.insert_root(1);
    t.insert(1, 2, Orientation::Vertical, 0.5);
    t.insert(2, 3, Orientation::Horizontal, 0.5);
    t.insert(3, 4, Orientation::Vertical, 0.5); // 1 | (2 / (3 | 4))
    const LayoutResult l = compute_layout(t, kScreen, hypr::test::legacy_gaps_config(), mins({{4, {700, 0}}}));
    // Level 1: 3 shrinks to its 1 pt floor so 4 gets 700; level 2: window 1 gives up 5 pt.
    CHECK_RECT(frame(l, 1), 12, 12, 699, 876);
    CHECK_RECT(frame(l, 2), 719, 12, 709, 434);
    CHECK_RECT(frame(l, 3), 719, 454, 1, 434);
    CHECK_RECT(frame(l, 4), 728, 454, 700, 434);
    CHECK_FALSE(l.degenerate);
    CHECK(layout_problem(l, kScreen, 12) == "");
}

TEST_CASE("minimums on both axes are accommodated at once") {
    LayoutTree t = pair();
    t.insert(2, 3, Orientation::Horizontal, 0.5); // 1 | (2 / 3)
    const LayoutResult both = compute_layout(t, kScreen, hypr::test::legacy_gaps_config(), mins({{3, {900, 500}}}));
    CHECK_RECT(frame(both, 1), 12, 12, 508, 876);
    CHECK_RECT(frame(both, 2), 528, 12, 900, 368);
    CHECK_RECT(frame(both, 3), 528, 388, 900, 500);
    CHECK(layout_problem(both, kScreen, 12) == "");

    // Different windows constrain different axes.
    const LayoutResult split = compute_layout(t, kScreen, hypr::test::legacy_gaps_config(), mins({{1, {900, 0}}, {3, {0, 700}}}));
    CHECK_RECT(frame(split, 1), 12, 12, 900, 876);
    CHECK_RECT(frame(split, 2), 920, 12, 508, 168);
    CHECK_RECT(frame(split, 3), 920, 188, 508, 700);
    CHECK(layout_problem(split, kScreen, 12) == "");
}

TEST_CASE("two 900 pt minimums on 1440: deterministic best effort inside the root") {
    const MinSizeLookup lookup = mins({{1, {900, 0}}, {2, {900, 0}}});
    const LayoutResult l = compute_layout(pair(), kScreen, hypr::test::legacy_gaps_config(), lookup);
    CHECK_RECT(frame(l, 1), 12, 12, 704, 876);
    CHECK_RECT(frame(l, 2), 724, 12, 704, 876);
    CHECK(layout_problem(l, kScreen, 12) == "");
    const LayoutResult again = compute_layout(pair(), kScreen, hypr::test::legacy_gaps_config(), lookup);
    CHECK(frame(again, 1) == frame(l, 1));
    CHECK(frame(again, 2) == frame(l, 2));
}

TEST_CASE("a minimum that stops being unsatisfiable is honoured") {
    LayoutTree t;
    t.insert_root(1);
    t.insert(1, 2, Orientation::Vertical, 0.5);
    t.insert(2, 3, Orientation::Vertical, 0.5);
    const MinSizeLookup lookup = mins({{1, {600, 0}}, {2, {600, 0}}, {3, {600, 0}}});
    const LayoutResult three = compute_layout(t, kScreen, hypr::test::legacy_gaps_config(), lookup);
    CHECK(layout_problem(three, kScreen, 12) == "");
    t.remove(3); // a close frees space
    const LayoutResult two = compute_layout(t, kScreen, hypr::test::legacy_gaps_config(), lookup);
    CHECK_RECT(frame(two, 1), 12, 12, 704, 876);
    CHECK_RECT(frame(two, 2), 724, 12, 704, 876);
}

TEST_CASE("garbage minimums from the lookup are ignored") {
    const double nan = std::numeric_limits<double>::quiet_NaN();
    const LayoutResult l = compute_layout(pair(), kScreen, hypr::test::legacy_gaps_config(), mins({{1, {nan, -5}}, {2, {-100, nan}}}));
    CHECK_RECT(frame(l, 1), 12, 12, 704, 876);
    CHECK_RECT(frame(l, 2), 724, 12, 704, 876);
}

} // TEST_SUITE
