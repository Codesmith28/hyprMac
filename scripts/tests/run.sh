#!/bin/bash
# Sandboxed tests for install.sh / uninstall.sh (run by `make scripts-test`).
#
# Every scenario gets a fresh fake HOME under $TMPDIR, shims for every command
# variable (scripts/tests/shims) and a fake hyprMac.app whose binary, when
# "launched" by the fake launchctl, creates the usual runtime residue.
# Nothing here touches the real system. Output is TAP, in completion order;
# what the scenarios printed (failures, VERBOSE) comes at the end.
#
#   scripts/tests/run.sh [name-filter]      VERBOSE=1 shows all output
#                                           KEEP_TMP=1 keeps the sandboxes
#                                           JOBS=n scenarios at once (default: all cores)
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
SCRIPTS="$(dirname "$HERE")"
ROOT="$(dirname "$SCRIPTS")"
FILTER="${1:-}"
REAL_TMP="${TMPDIR:-/tmp}"
REAL_TMP="${REAL_TMP%/}"
ROOT_TMP="$(/usr/bin/mktemp -d "$REAL_TMP/hyprmac-tests.XXXXXX")"
[ "${KEEP_TMP:-0}" = 1 ] || trap 'rm -rf "$ROOT_TMP"' EXIT
# Background scenarios ignore Ctrl-C, so stop the whole process group.
trap 'trap "" TERM; kill 0; wait; exit 130' INT
JOBS="${JOBS:-$(/usr/bin/getconf _NPROCESSORS_ONLN)}"

BID="dev.codesmith28.hyprmac"
N=0
NAMES=()
FAILED=0
FAILED_NAMES=""

# ------------------------------------------------------------- assertions --
note() { printf '# %s\n' "$*"; }
bad() { note "FAIL: $*"; CUR_OK=0; }
check() { # description command...
    local d="$1"; shift
    "$@" || bad "$d"
}
eq() { # description expected actual
    [ "$2" = "$3" ] || bad "$1: expected [$2] got [$3]"
}
contains() { # description haystack needle
    case "$2" in *"$3"*) ;; *) bad "$1: output lacks [$3]" ;; esac
}
not_contains() {
    case "$2" in *"$3"*) bad "$1: output unexpectedly contains [$3]" ;; esac
}

# --------------------------------------------------------------- sandbox --
setup_sandbox() { # name
    S="$ROOT_TMP/$1"
    mkdir -p "$S/home" "$S/bin" "$S/state" "$S/tmp" "$S/src"
    cp "$HERE"/shims/* "$S/bin/"
    : >"$S/state/calls.log"
    export HOME="$S/home" TMPDIR="$S/tmp/" HYPR_SANDBOX=1 FAKE_STATE="$S/state" FAKE_ROOT="$S" HYPR_SANDBOX_ROOT="$S"
    export UID_VAL=501 NO_COLOR=1
    export DEFAULTS="$S/bin/defaults" PLUTIL="$S/bin/plutil" LAUNCHCTL="$S/bin/launchctl"
    export TCCUTIL="$S/bin/tccutil" LSREGISTER="$S/bin/lsregister" ACTIVATE_SETTINGS="$S/bin/activateSettings"
    export OPEN="$S/bin/open" PKILL="$S/bin/pkill" KILLALL="$S/bin/killall"
    export PYTHON="$S/bin/python3"
    export SECURITY="$S/bin/security" CODESIGN="$S/bin/codesign" OPENSSL="$S/bin/openssl"
    unset HYPR_FAIL_AT FAKE_FAIL KEEP_CONFIG HYPR_WM_APPLY_CMD HYPR_WM_ACTIVE_CMD DRY_RUN HYPR_VERIFY_DIR \
        HYPR_UNINSTALL_REEXEC FAKE_DEFAULTS_IGNORE_WRITE OSASCRIPT SIGN_ADHOC FAKE_SIGN_IDENTITY_FAILS
    local d
    for d in Applications "Library/Preferences" "Library/Caches" "Library/HTTPStorages" \
             "Library/Saved Application State" "Library/Application Support" "Library/Logs/DiagnosticReports" \
             "Library/Keychains"; do
        mkdir -p "$HOME/$d"
    done
    : >"$HOME/Library/Keychains/login.keychain-db"
    seed_prefs
    make_fake_app "$S/src/hyprMac.app" 1
    export APP_SRC="$S/src/hyprMac.app"
}

# Writes the initial preference domains exactly like the fake defaults does.
seed_prefs() {
    /usr/bin/python3 -I - "$HOME/Library/Preferences" <<'PY'
import os, plistlib, sys
prefs = sys.argv[1]
def save(dom, d):
    with open(os.path.join(prefs, dom + ".plist"), "wb") as f:
        plistlib.dump(d, f, fmt=plistlib.FMT_BINARY, sort_keys=True)
hk = {}
for i, (ch, kc) in enumerate([(49, 18), (50, 19), (51, 20), (52, 21), (53, 23), (54, 22), (55, 26)]):
    hk[str(118 + i)] = {"enabled": True, "value": {"parameters": [ch, kc, 524288], "type": "standard"}}
hk["60"] = {"enabled": True, "value": {"parameters": [32, 49, 262144], "type": "standard"}}
save("com.apple.symbolichotkeys", {"AppleSymbolicHotKeys": hk})
save(".GlobalPreferences", {"AppleInterfaceStyle": "Dark"})
save("com.apple.WindowManager", {"GloballyEnabled": True, "AutoHide": False})
save("com.apple.ncprefs", {
    "apps": [
        {"bundle-id": "com.apple.FaceTime", "flags": 41951246, "path": "/System/Applications/FaceTime.app",
         "src": [{"flags": 6, "req": b"\xfa\xde\x0c\x00", "uuid": "52D4094F"}]},
        {"bundle-id": "com.example.chat", "flags": 8396814, "path": "/Applications/Chat.app"},
    ],
    "dnd_prefs": b"\x62\x70\x6c\x69\x73\x74",
})
PY
}

make_fake_app() { # dir version
    local app="$1"
    rm -rf "$app"
    mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/scripts/lib"
    cp "$ROOT/macos/Resources/Info.plist" "$app/Contents/Info.plist"
    cp "$ROOT/config/init.lua.example" "$app/Contents/Resources/"
    cp "$SCRIPTS"/*.sh "$SCRIPTS/hyprmac" "$app/Contents/Resources/scripts/"
    cp "$SCRIPTS"/lib/*.sh "$app/Contents/Resources/scripts/lib/"
    printf '%s\n' "$2" >"$app/Contents/Resources/version"
    cat >"$app/Contents/MacOS/hyprMac" <<'APP'
#!/bin/bash
# Fake hyprMac: simulates the residue a first launch leaves behind.
[ "${HYPR_SANDBOX:-}" = 1 ] && [ -n "${FAKE_STATE:-}" ] && [ -n "${FAKE_ROOT:-}" ] || exit 0
case "$HOME" in "$FAKE_ROOT"/*) ;; *) exit 0 ;; esac
BID=dev.codesmith28.hyprmac
"$DEFAULTS" write "$BID" LaunchCount -int 1
mkdir -p "$HOME/Library/Caches/$BID" && echo cache >"$HOME/Library/Caches/$BID/Cache.db"
mkdir -p "$HOME/Library/HTTPStorages/$BID" && : >"$HOME/Library/HTTPStorages/$BID.binarycookies"
mkdir -p "$HOME/Library/Saved Application State/$BID.savedState"
echo state >"$HOME/Library/Saved Application State/$BID.savedState/windows.plist"
/usr/bin/python3 -I - "$HOME/Library/Preferences/com.apple.ncprefs.plist" "$BID" <<'PY'
import plistlib, sys
p, bid = sys.argv[1:3]
with open(p, "rb") as f: d = plistlib.load(f)
mine = [a for a in d.setdefault("apps", []) if a.get("bundle-id") == bid]
if mine:
    mine[0]["flags"] = 41951246  # the running app changes its own entry
else:
    d["apps"].append({"bundle-id": bid, "flags": 41951246, "path": "/fake/hyprMac.app"})
with open(p, "wb") as f: plistlib.dump(d, f, fmt=plistlib.FMT_BINARY, sort_keys=True)
PY
mkdir -p "$HOME/Library/Logs/hyprMac" && echo started >>"$HOME/Library/Logs/hyprMac/hyprMac.log"
mkdir -p "$HOME/Library/Application Support/hyprMac" && printf '%s\n' "$$" >"$HOME/Library/Application Support/hyprMac/hyprMac.lock"
echo crash >"$HOME/Library/Logs/DiagnosticReports/hyprMac-2026-10-31-120000.ips"
printf '%s' "${FAKE_STARTED_BY:-manual}" >"$FAKE_STATE/running"
APP
    chmod +x "$app/Contents/MacOS/hyprMac"
}

# Fingerprint of the whole fake HOME plus the fake system state.
sys_fp() {
    (
        cd "$HOME" || exit 1
        /usr/bin/find . -print | LC_ALL=C sort | while IFS= read -r f; do
            if [ -L "$f" ]; then printf 'l %s\n' "$f"
            elif [ -d "$f" ]; then printf 'd %s %s\n' "$f" "$(stat -f %Lp "$f")"
            else printf 'f %s %s %s\n' "$f" "$(stat -f %Lp "$f")" "$(shasum -a 256 <"$f" | cut -c1-16)"; fi
        done
    )
    echo "launchd: $(sort "$FAKE_STATE/launchd.loaded" 2>/dev/null | tr '\n' ' ')"
    echo "launchd-disabled: $(sort -u "$FAKE_STATE/launchd.disabled" 2>/dev/null | tr '\n' ' ')"
    echo "lsregister: $(sort "$FAKE_STATE/lsregister.db" 2>/dev/null | tr '\n' ' ')"
    echo "running: $([ -e "$FAKE_STATE/running" ] && echo yes || echo no)"
    echo "identities: $(/bin/ls "$FAKE_STATE/identities" 2>/dev/null | tr '\n' ' ')"
}

same_fp() { # description file-with-earlier-fp
    local now
    now="$(sys_fp)"
    if [ "$now" != "$(cat "$2")" ]; then
        bad "$1: system differs from the pre-install state"
        diff <(cat "$2") <(printf '%s\n' "$now") | sed 's/^/#   /' | head -40
    fi
}

# pref DOMAIN KEYPATH -> canonical JSON or "absent"
pref() {
    local dom="$1"
    case "$dom" in -g | -globalDomain | NSGlobalDomain) dom=".GlobalPreferences" ;; esac
    /usr/bin/python3 -I - "$HOME/Library/Preferences/$dom.plist" "$2" <<'PY'
import json, os, plistlib, sys
p, kp = sys.argv[1:3]
if not os.path.exists(p): print("absent"); sys.exit()
with open(p, "rb") as f: cur = plistlib.load(f)
for part in kp.split("."):
    if isinstance(cur, dict) and part in cur: cur = cur[part]
    else: print("absent"); sys.exit()
def c(v):
    if isinstance(v, bytes): return v.hex()
    if isinstance(v, dict): return {k: c(x) for k, x in v.items()}
    if isinstance(v, list): return [c(x) for x in v]
    return v
print(json.dumps(c(cur), sort_keys=True, separators=(",", ":")))
PY
}

set_pref() { # DOMAIN KEYPATH JSON  (JSON null deletes)
    local dom="$1"
    case "$dom" in -g | -globalDomain | NSGlobalDomain) dom=".GlobalPreferences" ;; esac
    /usr/bin/python3 -I - "$HOME/Library/Preferences/$dom.plist" "$2" "$3" <<'PY'
import json, os, plistlib, sys
p, kp, val = sys.argv[1:4]
d = {}
if os.path.exists(p):
    with open(p, "rb") as f: d = plistlib.load(f)
parts = kp.split(".")
cur = d
for part in parts[:-1]: cur = cur.setdefault(part, {})
v = json.loads(val)
if v is None: cur.pop(parts[-1], None)
else: cur[parts[-1]] = v
with open(p, "wb") as f: plistlib.dump(d, f, fmt=plistlib.FMT_BINARY, sort_keys=True)
PY
}

nc_ids() {
    /usr/bin/python3 -I -c 'import plistlib,sys; d=plistlib.load(open(sys.argv[1],"rb")); print(" ".join(a["bundle-id"] for a in d.get("apps",[])))' \
        "$HOME/Library/Preferences/com.apple.ncprefs.plist"
}

OUT=""
RC=0
inst() { OUT="$("$SCRIPTS/install.sh" "$@" 2>&1)"; RC=$?; [ "${VERBOSE:-0}" = 1 ] && printf '%s\n' "$OUT" | sed 's/^/#   | /'; return 0; }
uninst() { OUT="$("$SCRIPTS/uninstall.sh" "$@" 2>&1)"; RC=$?; [ "${VERBOSE:-0}" = 1 ] && printf '%s\n' "$OUT" | sed 's/^/#   | /'; return 0; }
show_out() { printf '%s\n' "$OUT" | tail -25 | sed 's/^/#   | /'; }
expect_rc() { # description expected
    if [ "$RC" != "$2" ]; then bad "$1: exit $RC, expected $2"; show_out; fi
}
STATE_DIR_REL="Library/Application Support/hyprMac/install"
MUTATING='^(defaults (write|delete|import)|launchctl (bootstrap|bootout|kill|enable|disable)|tccutil|lsregister -[fu]|open|killall|activateSettings|pkill -(TERM|KILL)|security (import|delete-identity)|codesign --force)'

# Clean install + uninstall with the zero-diff checks every scenario shares.
roundtrip() { # label
    local fp="$S/fp.before"
    sys_fp >"$fp"
    inst; expect_rc "$1 install" 0
    uninst; expect_rc "$1 uninstall" 0
    contains "$1 uninstall verifies" "$OUT" "rollback verified"
    same_fp "$1" "$fp"
}

# -------------------------------------------------------------- scenarios --
t_clean_roundtrip() {
    local fp="$S/fp.before"
    sys_fp >"$fp"
    inst; expect_rc "install" 0
    check "app installed" test -x "$HOME/Applications/hyprMac.app/Contents/MacOS/hyprMac"
    check "manifest exists" test -f "$HOME/$STATE_DIR_REL/manifest"
    check "before.snapshot exists" test -s "$HOME/$STATE_DIR_REL/before.snapshot"
    local hk_spec id ch kc
    for hk_spec in "118:49:18" "119:50:19" "120:51:20" "121:52:21" "122:53:23" "123:54:22" "124:55:26" "125:56:28" "126:57:25"; do
        IFS=: read -r id ch kc <<<"$hk_spec"
        eq "hotkey $id" "{\"enabled\":true,\"value\":{\"parameters\":[$ch,$kc,524288],\"type\":\"standard\"}}" \
            "$(pref com.apple.symbolichotkeys AppleSymbolicHotKeys.$id)"
    done
    eq "press-and-hold off" false "$(pref -g ApplePressAndHoldEnabled)"
    eq "unrelated global pref kept" '"Dark"' "$(pref -g AppleInterfaceStyle)"
    check "DefaultKeyBinding.dict created" test -f "$HOME/Library/KeyBindings/DefaultKeyBinding.dict"
    check "dir_created keybindings recorded" grep -qx "dir_created keybindings ;" "$HOME/$STATE_DIR_REL/manifest"
    check "keybindings_dict created recorded" grep -qx "keybindings_dict created ;" "$HOME/$STATE_DIR_REL/manifest"
    eq "DefaultKeyBinding.dict has 62 noop keys" ok "$(/usr/bin/python3 -I - "$HOME/Library/KeyBindings/DefaultKeyBinding.dict" <<'PY'
import plistlib, sys
d = plistlib.load(open(sys.argv[1], "rb"))
want = {"~" + c: "noop:" for c in "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"}
print("ok" if d == want else "bad:%d" % len(d))
PY
)"
    eq "stage manager off" false "$(pref com.apple.WindowManager GloballyEnabled)"
    local plist="$HOME/Library/LaunchAgents/$BID.plist"
    eq "agent Label" "$BID" "$(/usr/bin/plutil -extract Label raw "$plist")"
    eq "agent program" "$HOME/Applications/hyprMac.app/Contents/MacOS/hyprMac" \
        "$(/usr/bin/plutil -extract ProgramArguments.0 raw "$plist")"
    eq "agent RunAtLoad" true "$(/usr/bin/plutil -extract RunAtLoad raw "$plist")"
    eq "agent KeepAlive" false "$(/usr/bin/plutil -extract KeepAlive raw "$plist")"
    eq "agent ProcessType" Interactive "$(/usr/bin/plutil -extract ProcessType raw "$plist")"
    eq "agent session" Aqua "$(/usr/bin/plutil -extract LimitLoadToSessionType raw "$plist")"
    check "agent loaded" grep -qx "$BID" "$FAKE_STATE/launchd.loaded"
    check "lsregister -f" grep -q "^lsregister -f $HOME/Applications/hyprMac.app" "$FAKE_STATE/calls.log"
    check "tcc reset" grep -q "^tccutil reset Accessibility $BID" "$FAKE_STATE/calls.log"
    check "settings opened" grep -q "^open x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility" "$FAKE_STATE/calls.log"
    check "activateSettings -u" grep -q "^activateSettings -u" "$FAKE_STATE/calls.log"
    check "config created" cmp -s "$HOME/.config/hyprmac/init.lua" "$ROOT/config/init.lua.example"
    check "residue: prefs" test -f "$HOME/Library/Preferences/$BID.plist"
    check "residue: logs" test -f "$HOME/Library/Logs/hyprMac/hyprMac.log"
    check "residue: lock file" test -f "$HOME/Library/Application Support/hyprMac/hyprMac.lock"
    eq "lsregister counts only the installed path (not the plug-in)" \
        "lsregister ~/Applications/hyprMac.app records=1" "$(HYPR_SANDBOX=1 "$SCRIPTS/snapshot.sh" | grep '^lsregister')"
    check "residue: ncprefs" grep -q "$BID" <<<"$(nc_ids)"
    check "app running" test -e "$FAKE_STATE/running"
    eq "cli linked" "$HOME/Applications/hyprMac.app/Contents/Resources/scripts/hyprmac" "$(readlink "$HOME/.local/bin/hyprmac")"
    contains "PATH hint" "$OUT" "to your PATH"

    : >"$FAKE_STATE/calls.log"
    uninst; expect_rc "uninstall" 0
    check "cli link removed" test ! -e "$HOME/.local/bin/hyprmac"
    check "~/.local removed" test ! -e "$HOME/.local"
    contains "verification ran" "$OUT" "rollback verified"
    check "SIGTERM through launchd" grep -q "^launchctl kill SIGTERM gui/501/$BID" "$FAKE_STATE/calls.log"
    check "no pkill needed" test -z "$(grep -E '^pkill -(TERM|KILL)' "$FAKE_STATE/calls.log")"
    check "app stopped" test ! -e "$FAKE_STATE/running"
    check "logs removed" test ! -e "$HOME/Library/Logs/hyprMac"
    check "lock file removed" test ! -e "$HOME/Library/Application Support/hyprMac/hyprMac.lock"
    check "DefaultKeyBinding.dict removed" test ! -e "$HOME/Library/KeyBindings/DefaultKeyBinding.dict"
    check "KeyBindings dir removed" test ! -e "$HOME/Library/KeyBindings"
    eq "press-and-hold deleted" absent "$(pref -g ApplePressAndHoldEnabled)"
    eq "unrelated global pref still kept" '"Dark"' "$(pref -g AppleInterfaceStyle)"
    check "new crash report removed" test ! -e "$HOME/Library/Logs/DiagnosticReports/hyprMac-2026-10-31-120000.ips"
    check "bootout" grep -q "^launchctl bootout gui/501/$BID" "$FAKE_STATE/calls.log"
    check "lsregister -u" grep -q "^lsregister -u" "$FAKE_STATE/calls.log"
    check "defaults delete own domain" grep -q "^defaults delete $BID\$" "$FAKE_STATE/calls.log"
    check "killall usernoted" grep -q "^killall usernoted" "$FAKE_STATE/calls.log"
    check "tcc reset again" grep -q "^tccutil reset Accessibility $BID" "$FAKE_STATE/calls.log"
    check "state dir gone" test ! -e "$HOME/Library/Application Support/hyprMac"
    check "verify dir removed after success" test ! -e "$HOME/Library/Application Support/hyprMac-verify"
    check "no temp dirs left" test -z "$(/bin/ls "$S/tmp")"
    same_fp "clean roundtrip" "$fp"
}

t_upgrade() {
    local fp="$S/fp.before" m1 s1
    sys_fp >"$fp"
    inst; expect_rc "first install" 0
    m1="$(cat "$HOME/$STATE_DIR_REL/manifest")"
    s1="$(cat "$HOME/$STATE_DIR_REL/before.snapshot")"
    make_fake_app "$APP_SRC" 2
    inst; expect_rc "second install (upgrade)" 0
    contains "upgrade path taken" "$OUT" "replacing the app bundle only"
    eq "new app version" 2 "$(cat "$HOME/Applications/hyprMac.app/Contents/Resources/version")"
    eq "manifest unchanged" "$m1" "$(cat "$HOME/$STATE_DIR_REL/manifest")"
    eq "before.snapshot unchanged" "$s1" "$(cat "$HOME/$STATE_DIR_REL/before.snapshot")"
    check "agent reloaded" grep -qx "$BID" "$FAKE_STATE/launchd.loaded"
    uninst; expect_rc "uninstall" 0
    eq "original Stage Manager value restored" true "$(pref com.apple.WindowManager GloballyEnabled)"
    eq "125 removed" absent "$(pref com.apple.symbolichotkeys AppleSymbolicHotKeys.125)"
    same_fp "upgrade roundtrip" "$fp"
}

t_uninstall_without_install() {
    local fp="$S/fp.before"
    sys_fp >"$fp"
    uninst; expect_rc "uninstall" 0
    contains "says nothing to undo" "$OUT" "nothing to undo"
    check "no mutating calls" test -z "$(grep -E "$MUTATING" "$FAKE_STATE/calls.log")"
    same_fp "no-op uninstall" "$fp"
}

t_login_item_disabled() {
    # The app's "Launch at Login" toggle runs `launchctl disable`; uninstall must undo it.
    local fp="$S/fp.before"
    sys_fp >"$fp"
    inst; expect_rc "install" 0
    "$LAUNCHCTL" disable "gui/$UID_VAL/$BID"
    check "label disabled" grep -qx "$BID" "$FAKE_STATE/launchd.disabled"
    : >"$FAKE_STATE/calls.log"
    uninst; expect_rc "uninstall" 0
    check "enabled again" test -z "$(grep -x "$BID" "$FAKE_STATE/launchd.disabled")"
    local en bo
    en="$(grep -n "^launchctl enable gui/$UID_VAL/$BID" "$FAKE_STATE/calls.log" | head -1 | cut -d: -f1)"
    bo="$(grep -n "^launchctl bootout gui/$UID_VAL/$BID" "$FAKE_STATE/calls.log" | head -1 | cut -d: -f1)"
    check "enable call logged" test -n "$en"
    check "bootout call logged" test -n "$bo"
    check "new manifest replays launchd_override after bootout" test "${en:-0}" -gt "${bo:-99}"
    same_fp "login item roundtrip" "$fp"
}

t_hotkey_preexisting() {
    # 118..121: pre-existing Control+1..4 (backed up & replaced with Option+1..4)
    # 122..124: already matching Option+5..7 (untouched)
    # 125: pre-existing disabled custom binding (backed up & replaced with Option+8)
    # 126: absent (added as Option+9, removed on uninstall)
    local c1='{"enabled":true,"value":{"parameters":[49,18,262144],"type":"standard"}}'
    local c2='{"enabled":true,"value":{"parameters":[50,19,262144],"type":"standard"}}'
    local c3='{"enabled":true,"value":{"parameters":[51,20,262144],"type":"standard"}}'
    local c4='{"enabled":true,"value":{"parameters":[52,21,262144],"type":"standard"}}'
    local custom='{"enabled":false,"value":{"parameters":[65535,100,1179648],"type":"standard"}}'
    set_pref com.apple.symbolichotkeys AppleSymbolicHotKeys.118 "$c1"
    set_pref com.apple.symbolichotkeys AppleSymbolicHotKeys.119 "$c2"
    set_pref com.apple.symbolichotkeys AppleSymbolicHotKeys.120 "$c3"
    set_pref com.apple.symbolichotkeys AppleSymbolicHotKeys.121 "$c4"
    set_pref com.apple.symbolichotkeys AppleSymbolicHotKeys.125 "$custom"
    local fp="$S/fp.before"
    sys_fp >"$fp"
    inst; expect_rc "install" 0
    local hk_spec id ch kc
    for hk_spec in "118:49:18" "119:50:19" "120:51:20" "121:52:21" "122:53:23" "123:54:22" "124:55:26" "125:56:28" "126:57:25"; do
        IFS=: read -r id ch kc <<<"$hk_spec"
        eq "$id set to Option" "{\"enabled\":true,\"value\":{\"parameters\":[$ch,$kc,524288],\"type\":\"standard\"}}" \
            "$(pref com.apple.symbolichotkeys AppleSymbolicHotKeys.$id)"
    done
    for id in 118 119 120 121 125; do
        check "manifest backed_up $id" grep -qx "hotkey $id backed_up ;" "$HOME/$STATE_DIR_REL/manifest"
        check "backup plist $id" test -f "$HOME/$STATE_DIR_REL/backups/symbolichotkeys/$id.plist"
    done
    for id in 122 123 124; do
        check "manifest untouched $id" grep -qx "hotkey $id untouched ;" "$HOME/$STATE_DIR_REL/manifest"
    done
    check "manifest absent 126" grep -qx "hotkey 126 absent ;" "$HOME/$STATE_DIR_REL/manifest"
    uninst; expect_rc "uninstall" 0
    eq "118 restored" "$c1" "$(pref com.apple.symbolichotkeys AppleSymbolicHotKeys.118)"
    eq "119 restored" "$c2" "$(pref com.apple.symbolichotkeys AppleSymbolicHotKeys.119)"
    eq "120 restored" "$c3" "$(pref com.apple.symbolichotkeys AppleSymbolicHotKeys.120)"
    eq "121 restored" "$c4" "$(pref com.apple.symbolichotkeys AppleSymbolicHotKeys.121)"
    eq "125 restored" "$custom" "$(pref com.apple.symbolichotkeys AppleSymbolicHotKeys.125)"
    eq "126 removed" absent "$(pref com.apple.symbolichotkeys AppleSymbolicHotKeys.126)"
    same_fp "preexisting 118..126" "$fp"
}

t_stage_manager_values() {
    local v expected
    for v in absent true false 1 2.5 domain-absent; do
        setup_sandbox "stage-$v"
        export HYPR_WM_APPLY_CMD="echo applied >>'$FAKE_STATE/wm-apply.log'"
        case "$v" in
            absent) set_pref com.apple.WindowManager GloballyEnabled null; expected=absent ;;
            true | false) set_pref com.apple.WindowManager GloballyEnabled "$v"; expected="$v" ;;
            1) set_pref com.apple.WindowManager GloballyEnabled 1; expected=1 ;;
            2.5) set_pref com.apple.WindowManager GloballyEnabled 2.5; expected=2.5 ;;
            domain-absent) rm -f "$HOME/Library/Preferences/com.apple.WindowManager.plist"; expected=absent ;;
        esac
        local fp="$S/fp.before"
        sys_fp >"$fp"
        inst; expect_rc "[$v] install" 0
        eq "[$v] stage manager off during install" false "$(pref com.apple.WindowManager GloballyEnabled)"
        uninst; expect_rc "[$v] uninstall" 0
        eq "[$v] restored with exact type" "$expected" "$(pref com.apple.WindowManager GloballyEnabled)"
        eq "[$v] HYPR_WM_APPLY_CMD ran on install and uninstall" 2 "$(wc -l <"$FAKE_STATE/wm-apply.log" | tr -d ' ')"
        if [ "$v" = domain-absent ]; then
            check "[$v] domain removed again" test ! -e "$HOME/Library/Preferences/com.apple.WindowManager.plist"
        fi
        same_fp "stage manager $v" "$fp"
    done
}

t_failure_at_each_step() {
    local s fp
    for s in snapshot state_dir residue_scan app lsregister hotkeys press_and_hold keybindings wm wm_verify config launchagent_plist \
             accessibility launchagent_load open_settings done; do
        setup_sandbox "fail-$s"
        fp="$S/fp.before"
        sys_fp >"$fp"
        export HYPR_FAIL_AT="$s"
        inst
        [ "$RC" != 0 ] || bad "[$s] install should fail"
        contains "[$s] reports step" "$OUT" "install failed during step '$s'"
        case "$s" in snapshot | state_dir) ;; *) contains "[$s] rollback verified" "$OUT" "rollback verified" ;; esac
        check "[$s] no state dir left" test ! -e "$HOME/Library/Application Support/hyprMac"
        same_fp "failure at $s" "$fp"
    done
}

t_failure_of_each_command() {
    local s fp
    for s in "launchctl bootstrap" "lsregister -f" "defaults import com.apple.symbolichotkeys" \
             "defaults write -g ApplePressAndHoldEnabled -bool false" \
             "defaults write com.apple.WindowManager GloballyEnabled -bool false" "tccutil reset" "plutil -lint"; do
        setup_sandbox "fail-shim-$(printf '%s' "$s" | tr ' .' '__')"
        fp="$S/fp.before"
        sys_fp >"$fp"
        export FAKE_FAIL="$s"
        inst
        [ "$RC" != 0 ] || bad "[$s] install should fail"
        contains "[$s] rollback verified" "$OUT" "rollback verified"
        unset FAKE_FAIL
        same_fp "shim failure: $s" "$fp"
    done
}

t_config_preexisting() {
    mkdir -p "$HOME/.config/hyprmac"
    printf 'config = { gaps = { inner = 3 } }\n' >"$HOME/.config/hyprmac/init.lua"
    roundtrip "preexisting config"
    eq "user config kept" 'config = { gaps = { inner = 3 } }' "$(cat "$HOME/.config/hyprmac/init.lua")"
}

t_keep_config() {
    local fp="$S/fp.before"
    sys_fp >"$fp"
    inst; expect_rc "install" 0
    echo "-- edited" >>"$HOME/.config/hyprmac/init.lua"
    KEEP_CONFIG=1 uninst
    expect_rc "uninstall" 0
    contains "verification ran" "$OUT" "rollback verified"
    check "config kept" grep -q -- "-- edited" "$HOME/.config/hyprmac/init.lua"
    check "app removed" test ! -e "$HOME/Applications/hyprMac.app"
    check "state dir removed" test ! -e "$HOME/Library/Application Support/hyprMac"
    eq "stage manager restored" true "$(pref com.apple.WindowManager GloballyEnabled)"
    rm -rf "$HOME/.config"
    same_fp "keep config (minus ~/.config)" "$fp"
}

t_ncprefs_changed_entry() {
    local fp="$S/fp.before" faceTime
    faceTime="$(pref com.apple.ncprefs apps.0)"
    sys_fp >"$fp"
    inst; expect_rc "install" 0
    /usr/bin/python3 -I - "$HOME/Library/Preferences/com.apple.ncprefs.plist" "$BID" <<'PY'
import plistlib, sys
p, bid = sys.argv[1:3]
d = plistlib.load(open(p, "rb"))
for a in d["apps"]:
    if a["bundle-id"] == bid: a["flags"] = 1; a["grouping"] = 2
open(p, "wb").write(plistlib.dumps(d, fmt=plistlib.FMT_BINARY, sort_keys=True))
PY
    uninst; expect_rc "uninstall" 0
    eq "our entry removed, others kept in order" "com.apple.FaceTime com.example.chat" "$(nc_ids)"
    eq "other entry byte-identical" "$faceTime" "$(pref com.apple.ncprefs apps.0)"
    same_fp "ncprefs" "$fp"
}

t_unrelated_hotkey_change() {
    inst; expect_rc "install" 0
    local mine60='{"enabled":false,"value":{"parameters":[32,49,786432],"type":"standard"}}'
    local mine127='{"enabled":true,"value":{"parameters":[97,0,1572864],"type":"standard"}}'
    set_pref com.apple.symbolichotkeys AppleSymbolicHotKeys.60 "$mine60"
    set_pref com.apple.symbolichotkeys AppleSymbolicHotKeys.127 "$mine127"
    uninst; expect_rc "uninstall (soft diff only: 60/127 are unrelated)" 0
    eq "user's 60 change preserved" "$mine60" "$(pref com.apple.symbolichotkeys AppleSymbolicHotKeys.60)"
    eq "user's 127 change preserved" "$mine127" "$(pref com.apple.symbolichotkeys AppleSymbolicHotKeys.127)"
    eq "125 removed" absent "$(pref com.apple.symbolichotkeys AppleSymbolicHotKeys.125)"
    eq "126 removed" absent "$(pref com.apple.symbolichotkeys AppleSymbolicHotKeys.126)"
    eq "119 untouched" '{"enabled":true,"value":{"parameters":[50,19,524288],"type":"standard"}}' \
        "$(pref com.apple.symbolichotkeys AppleSymbolicHotKeys.119)"
}

t_dry_run() {
    local fp="$S/fp.before"
    sys_fp >"$fp"
    inst --dry-run; expect_rc "dry-run install" 0
    contains "prints actions" "$OUT" "[dry-run]"
    contains "prints the bootstrap" "$OUT" "launchctl bootstrap gui/501"
    check "no mutating calls" test -z "$(grep -E "$MUTATING" "$FAKE_STATE/calls.log")"
    same_fp "dry-run install" "$fp"
    inst; expect_rc "real install" 0
    sys_fp >"$S/fp.installed"
    : >"$FAKE_STATE/calls.log"
    uninst --dry-run; expect_rc "dry-run uninstall" 0
    contains "prints undo actions" "$OUT" "[dry-run]"
    check "no mutating calls (uninstall)" test -z "$(grep -E "$MUTATING" "$FAKE_STATE/calls.log")"
    same_fp "dry-run uninstall" "$S/fp.installed"
    uninst; expect_rc "real uninstall" 0
    same_fp "after real uninstall" "$fp"
}

t_uninstall_from_bundle() {
    local fp="$S/fp.before"
    sys_fp >"$fp"
    mkdir -p "$S/repo"
    cp -R "$SCRIPTS" "$S/repo/scripts"
    OUT="$("$S/repo/scripts/install.sh" 2>&1)"; RC=$?
    expect_rc "install from temp repo" 0
    rm -rf "$S/repo"
    local u="$HOME/Applications/hyprMac.app/Contents/Resources/scripts/uninstall.sh"
    check "bundle has uninstall.sh" test -x "$u"
    OUT="$("$u" 2>&1)"; RC=$?
    expect_rc "uninstall from bundle" 0
    contains "verified" "$OUT" "rollback verified"
    check "re-exec temp copy cleaned" test -z "$(/bin/ls "$S/tmp" | grep hyprmac-uninstall)"
    same_fp "in-bundle uninstall" "$fp"
}

t_sandbox_guard() {
    # Decoys: /usr/bin/true is a "real system path" but harmless if the guard
    # were broken. Combined with --dry-run for extra safety.
    local v saved
    for v in DEFAULTS PLUTIL LAUNCHCTL TCCUTIL LSREGISTER ACTIVATE_SETTINGS OPEN PKILL KILLALL PYTHON SECURITY CODESIGN OPENSSL; do
        saved="${!v}"
        export "$v=/usr/bin/true"
        inst --dry-run
        [ "$RC" != 0 ] || bad "guard accepted $v=/usr/bin/true"
        contains "guard names $v" "$OUT" "$v points at a real system path"
        uninst --dry-run
        [ "$RC" != 0 ] || bad "uninstall guard accepted $v=/usr/bin/true"
        OUT="$("$SCRIPTS/snapshot.sh" 2>&1)" && bad "snapshot guard accepted $v"
        OUT="$("$SCRIPTS/sign_identity.sh" create --dry-run 2>&1)" && bad "sign_identity guard accepted $v"
        contains "sign_identity guard names $v" "$OUT" "$v points at a real system path"
        export "$v=$saved"
    done
    # Real HOME is refused too (all commands are inert no-op shims here).
    mkdir -p "$S/inert"
    for v in defaults plutil launchctl tccutil lsregister activateSettings open pkill killall python3 security codesign openssl; do
        printf '#!/bin/sh\nexit 1\n' >"$S/inert/$v"; chmod +x "$S/inert/$v"
    done
    OUT="$(HOME="$(eval "printf '%s' ~$(id -un)")" DEFAULTS="$S/inert/defaults" PLUTIL="$S/inert/plutil" \
        LAUNCHCTL="$S/inert/launchctl" TCCUTIL="$S/inert/tccutil" LSREGISTER="$S/inert/lsregister" \
        ACTIVATE_SETTINGS="$S/inert/activateSettings" OPEN="$S/inert/open" \
        PKILL="$S/inert/pkill" KILLALL="$S/inert/killall" PYTHON="$S/inert/python3" \
        SECURITY="$S/inert/security" CODESIGN="$S/inert/codesign" OPENSSL="$S/inert/openssl" \
        "$SCRIPTS/install.sh" --dry-run 2>&1)" && bad "guard accepted the real HOME"
    contains "guard names HOME" "$OUT" "HOME is the real home directory"
    check "no shim was called" test ! -s "$FAKE_STATE/calls.log"
}

t_verify_detects_divergence() {
    inst; expect_rc "install" 0
    OUT="$("$SCRIPTS/verify_rollback.sh" 2>&1)"; RC=$?
    expect_rc "verify while installed reports differences" 1
    contains "diff printed" "$OUT" "+hotkey 125 {"
    # Leftover user data in the support dir makes uninstall fail verification;
    # everything is kept and install refuses until verify-rollback passes.
    printf 'x' >"$HOME/Library/Application Support/hyprMac/user-data"
    uninst; expect_rc "uninstall with leftover user data in support dir" 1
    contains "uninstall reports divergence" "$OUT" "rollback verification FAILED"
    check "state kept for inspection" test -f "$HOME/Library/Application Support/hyprMac-verify/state/manifest"
    inst; expect_rc "install refuses after a failed verification" 1
    contains "explains" "$OUT" "did not verify"
    rm "$HOME/Library/Application Support/hyprMac/user-data"
    rmdir "$HOME/Library/Application Support/hyprMac"
    OUT="$("$SCRIPTS/verify_rollback.sh" 2>&1)"; RC=$?
    expect_rc "verify passes after the fix" 0
    check "verify dir cleaned" test ! -e "$HOME/Library/Application Support/hyprMac-verify"
}

t_preexisting_residue_and_app() {
    # Data from an earlier dev build, and an unrelated hyprMac.app at the destination.
    mkdir -p "$HOME/Library/Caches/$BID" && echo old >"$HOME/Library/Caches/$BID/old"
    set_pref "$BID" Old '"value"'
    mkdir -p "$HOME/Applications/hyprMac.app/Contents" && echo mine >"$HOME/Applications/hyprMac.app/Contents/marker"
    mkdir -p "$HOME/Library/LaunchAgents"
    : >"$HOME/Library/HTTPStorages/$BID.binarycookies"
    /usr/bin/python3 -I - "$HOME/Library/Preferences/com.apple.ncprefs.plist" "$BID" <<'PY'
import plistlib, sys
p, bid = sys.argv[1:3]
d = plistlib.load(open(p, "rb"))
d["apps"].insert(1, {"bundle-id": bid, "flags": 7, "path": "/old/hyprMac.app"})
open(p, "wb").write(plistlib.dumps(d, fmt=plistlib.FMT_BINARY, sort_keys=True))
PY
    local entry
    entry="$(pref com.apple.ncprefs apps.1)"
    roundtrip "preexisting residue"
    eq "old ncprefs entry restored in place" "$entry" "$(pref com.apple.ncprefs apps.1)"
    eq "ncprefs order" "com.apple.FaceTime $BID com.example.chat" "$(nc_ids)"
    eq "old prefs restored" '"value"' "$(pref "$BID" Old)"
    eq "app's own pref gone" absent "$(pref "$BID" LaunchCount)"
    check "old cache has no new files" test ! -e "$HOME/Library/Caches/$BID/Cache.db"
    eq "old cache kept" old "$(cat "$HOME/Library/Caches/$BID/old")"
    eq "old app restored" mine "$(cat "$HOME/Applications/hyprMac.app/Contents/marker")"
    check "LaunchAgents dir kept" test -d "$HOME/Library/LaunchAgents"
}

t_no_activate_settings() {
    export ACTIVATE_SETTINGS="$S/bin/does-not-exist"
    roundtrip "no activateSettings"
    contains "logout warning" "$OUT" "log out and back in"
}

t_missing_app_src() {
    export APP_SRC="$S/nowhere/hyprMac.app"
    inst; expect_rc "install without APP_SRC" 1
    contains "explains" "$OUT" "no app bundle at"
    check "nothing created" test ! -e "$HOME/Library/Application Support/hyprMac"
}

t_quit_paths() {
    # a) started by launchd: SIGTERM via launchctl kill, no pkill.
    inst; expect_rc "install" 0
    eq "started by launchd" launchd "$(cat "$FAKE_STATE/running")"
    : >"$FAKE_STATE/calls.log"
    uninst; expect_rc "uninstall (launchd)" 0
    check "launchctl kill SIGTERM" grep -q "^launchctl kill SIGTERM gui/501/$BID" "$FAKE_STATE/calls.log"
    check "no pkill -TERM/-KILL" test -z "$(grep -E '^pkill -(TERM|KILL)' "$FAKE_STATE/calls.log")"

    # b) agent loaded but the running copy was started by hand: launchctl kill
    #    has no process, so pkill -TERM.
    setup_sandbox "quit-manual"
    inst; expect_rc "install" 0
    printf manual >"$FAKE_STATE/running"
    : >"$FAKE_STATE/calls.log"
    uninst; expect_rc "uninstall (manual)" 0
    check "pkill -TERM used" grep -q "^pkill -TERM -f " "$FAKE_STATE/calls.log"
    check "no SIGKILL" test -z "$(grep -E '^pkill -KILL' "$FAKE_STATE/calls.log")"
    check "stopped" test ! -e "$FAKE_STATE/running"

    # c) app ignores SIGTERM: SIGKILL after ~3 s.
    setup_sandbox "quit-stubborn"
    local fp="$S/fp.before"
    sys_fp >"$fp"
    inst; expect_rc "install" 0
    touch "$FAKE_STATE/ignore-term"
    : >"$FAKE_STATE/calls.log"
    local t0 t1
    t0="$(date +%s)"
    uninst; expect_rc "uninstall (stubborn)" 0
    t1="$(date +%s)"
    contains "warns before SIGKILL" "$OUT" "did not exit within 3 s; sending SIGKILL"
    check "pkill -KILL used" grep -q "^pkill -KILL -f " "$FAKE_STATE/calls.log"
    check "waited about 3 s" test $((t1 - t0)) -ge 3
    rm -f "$FAKE_STATE/ignore-term"
    same_fp "stubborn app roundtrip" "$fp"

    # d) nothing running: no signals at all. And no Apple Events anywhere.
    setup_sandbox "quit-none"
    inst; rm -f "$FAKE_STATE/running"; : >"$FAKE_STATE/calls.log"
    uninst; expect_rc "uninstall (not running)" 0
    check "no signals sent" test -z "$(grep -E '^(launchctl kill|pkill -(TERM|KILL))' "$FAKE_STATE/calls.log")"
    check "no osascript in the scripts" test -z "$(grep -rl osascript "$SCRIPTS"/*.sh "$SCRIPTS"/lib)"
}

t_lsregister_build_copies() {
    # Spotlight/Finder register build copies on their own, before and during
    # the install. Only the installed path counts.
    "$LSREGISTER" -f "$APP_SRC"
    local fp="$S/fp.before"
    sys_fp >"$fp"
    inst; expect_rc "install" 0
    check "before.snapshot counts 0 installed records" \
        grep -qx "lsregister ~/Applications/hyprMac.app records=0" "$HOME/$STATE_DIR_REL/before.snapshot"
    mkdir -p "$S/other/build" && make_fake_app "$S/other/build/hyprMac.app" 9
    "$LSREGISTER" -f "$S/other/build/hyprMac.app"
    uninst; expect_rc "uninstall with an extra build copy registered" 0
    contains "verified" "$OUT" "rollback verified"
    check "build copies untouched" grep -q "$S/other/build/hyprMac.app" "$FAKE_STATE/lsregister.db"
    "$LSREGISTER" -u "$S/other/build/hyprMac.app"
    same_fp "lsregister build copies" "$fp"
}

t_stage_manager_verify() {
    # Previously on: install reads back 0 and prints the logout/toggle note,
    # also in the final summary; uninstall notes the re-enable.
    inst; expect_rc "install" 0
    contains "readback ok" "$OUT" "GloballyEnabled reads back as off"
    contains "note shown" "$OUT" "Stage Manager change applies after logout or toggle in Control Center"
    contains "note in summary" "$OUT" "note: Stage Manager change applies"
    check "WindowManager never restarted" test -z "$(grep -E '^killall' "$FAKE_STATE/calls.log")"
    uninst; expect_rc "uninstall" 0
    contains "uninstall note" "$OUT" "Stage Manager restored to enabled"

    setup_sandbox "wm-was-off"
    set_pref com.apple.WindowManager GloballyEnabled false
    inst; expect_rc "install (was off)" 0
    not_contains "no note when it was already off" "$OUT" "Stage Manager change applies"

    setup_sandbox "wm-probe"
    export HYPR_WM_ACTIVE_CMD="exit 1"
    inst; expect_rc "install (probe says inactive)" 0
    not_contains "probe overrides heuristic" "$OUT" "Stage Manager change applies"

    setup_sandbox "wm-readback-fails"
    local fp="$S/fp.before"
    sys_fp >"$fp"
    export FAKE_DEFAULTS_IGNORE_WRITE="com.apple.WindowManager"
    inst
    [ "$RC" != 0 ] || bad "install must fail when the value does not read back as off"
    contains "explains" "$OUT" "reads back as '1' after writing false"
    contains "rolled back" "$OUT" "rollback verified"
    same_fp "readback failure" "$fp"
}

t_crash_reports() {
    local old="$HOME/Library/Logs/DiagnosticReports/hyprMac-2026-10-01-090000.ips"
    local other="$HOME/Library/Logs/DiagnosticReports/Finder-2026-10-01-090000.ips"
    echo "dev build crash" >"$old"
    echo "not ours" >"$other"
    mkdir -p "$HOME/Library/Logs/hyprMac" && echo "dev log" >"$HOME/Library/Logs/hyprMac/hyprMac.log"
    local fp="$S/fp.before"
    sys_fp >"$fp"
    inst; expect_rc "install" 0
    contains "pre-existing crash report backed up" "$OUT" "hyprMac-2026-10-01-090000.ips already exists"
    echo "rewritten" >"$old"
    uninst; expect_rc "uninstall" 0
    eq "old crash report restored" "dev build crash" "$(cat "$old")"
    eq "old log restored" "dev log" "$(cat "$HOME/Library/Logs/hyprMac/hyprMac.log")"
    check "new crash report removed" test ! -e "$HOME/Library/Logs/DiagnosticReports/hyprMac-2026-10-31-120000.ips"
    eq "other apps' reports untouched" "not ours" "$(cat "$other")"
    same_fp "crash reports" "$fp"
}

t_make_dry_run() {
    local out
    out="$(env -u DRY_RUN make -s -C "$ROOT" -n install DRY_RUN=1 2>/dev/null | grep 'scripts/install.sh')"
    contains "make install DRY_RUN=1" "$out" "scripts/install.sh --dry-run"
    out="$(env -u DRY_RUN make -s -C "$ROOT" -n install 2>/dev/null | grep 'scripts/install.sh')"
    not_contains "make install" "$out" "--dry-run"
    out="$(env -u DRY_RUN make -s -C "$ROOT" -n uninstall DRY_RUN=1)"
    contains "make uninstall DRY_RUN=1" "$out" "scripts/uninstall.sh --dry-run"
    out="$(env -u DRY_RUN make -s -C "$ROOT" -n uninstall)"
    not_contains "make uninstall" "$out" "--dry-run"
}

t_preflight() {
    local custom='{"enabled":true,"value":{"parameters":[65535,100,1179648],"type":"standard"}}'
    set_pref com.apple.symbolichotkeys AppleSymbolicHotKeys.125 "$custom"
    echo crash >"$HOME/Library/Logs/DiagnosticReports/hyprMac-2026-10-01-090000.ips"
    local fp="$S/fp.before"
    sys_fp >"$fp"
    : >"$FAKE_STATE/calls.log"
    inst --preflight; expect_rc "preflight" 0
    contains "header" "$OUT" "read-only"
    contains "118 untouched" "$OUT" "already ⌥1 (enabled) → left untouched"
    contains "125 replace" "$OUT" "would replace with ⌥8 (backed up, restored on uninstall)"
    contains "126 absent" "$OUT" 'absent → would add ⌥9 "Switch to Desktop 9"'
    contains "press-and-hold" "$OUT" "ApplePressAndHoldEnabled is absent → would set to false"
    contains "DefaultKeyBinding" "$OUT" "DefaultKeyBinding"
    contains "stage manager" "$OUT" "GloballyEnabled = true (bool)"
    contains "agent" "$OUT" "not loaded → would be bootstrapped"
    contains "config" "$OUT" "~/.config/hyprmac        absent"
    contains "activateSettings" "$OUT" "present → shortcut changes apply"
    contains "crash report" "$OUT" "hyprMac-2026-10-01-090000.ips → backed up"
    local sys_calls
    sys_calls="$(grep -E '^(defaults|launchctl|tccutil|lsregister|open|pkill|killall|activateSettings) ' "$FAKE_STATE/calls.log" |
        grep -vE '^(defaults (export|read) |launchctl (print|print-disabled) )')"
    [ -z "$sys_calls" ] || bad "non-read-only calls: $sys_calls"
    check "security: find-identity only" test -z "$(grep -E '^(security|codesign|openssl) ' "$FAKE_STATE/calls.log" | grep -vE '^security find-identity ')"
    contains "no identity line" "$OUT" "signing identity"
    check "defaults export only to stdout" test -z "$(grep -E '^defaults export [^ ]+ [^-]' "$FAKE_STATE/calls.log")"
    check "no temp files" test -z "$(/bin/ls -A "$S/tmp")"
    same_fp "preflight" "$fp"
    # Installed: reports the upgrade path.
    inst; inst --preflight
    contains "upgrade path" "$OUT" "install would only replace the app bundle"
    contains "agent loaded" "$OUT" "loaded → would be reloaded"
    contains "recorded original" "$OUT" "Stage Manager: was bool true → restored on uninstall"
    contains "recorded hotkey" "$OUT" "hotkey 126: was absent → removed on uninstall"
}

MANIFEST_PATH() { printf '%s' "$HOME/$STATE_DIR_REL/manifest"; }

t_c1_manifest_paths_not_trusted() {
    inst; expect_rc "install" 0
    echo precious >"$HOME/Library/precious.txt"
    local fp="$S/fp.tampered"
    printf 'backup residue9 %s ;\n' "$HOME/Library" >>"$(MANIFEST_PATH)"
    sys_fp >"$fp"
    uninst; expect_rc "uninstall refuses a non-allowlisted path" 1
    contains "explains" "$OUT" "not a recognised action"
    same_fp "nothing touched" "$fp"
    # A torn (unterminated) line is refused too.
    /usr/bin/sed -i '' '$d' "$(MANIFEST_PATH)"
    printf 'agent_plist_cre' >>"$(MANIFEST_PATH)"
    uninst; expect_rc "uninstall refuses a torn line" 1
    contains "torn" "$OUT" "incomplete (torn write?)"
    check "~/Library intact" test -f "$HOME/Library/precious.txt"
    check "state kept" test -d "$HOME/$STATE_DIR_REL/backups"
}

t_h1_failed_undo_keeps_state() {
    set_pref "$BID" Old '"user value"'
    local fp="$S/fp.before"
    sys_fp >"$fp"
    inst; expect_rc "install" 0
    FAKE_FAIL="defaults import $BID" uninst
    expect_rc "uninstall with a failing prefs restore" 1
    check "manifest kept" test -f "$(MANIFEST_PATH)"
    check "prefs backup kept" test -f "$HOME/$STATE_DIR_REL/backups/prefs.plist"
    eq "user prefs not lost" '"user value"' "$(pref "$BID" Old)"
    inst; expect_rc "install refuses while an uninstall is unfinished" 1
    uninst; expect_rc "retry" 0
    contains "resumes" "$OUT" "resuming an earlier uninstall"
    eq "prefs restored exactly" '"user value"' "$(pref "$BID" Old)"
    eq "app-added key gone" absent "$(pref "$BID" LaunchCount)"
    same_fp "after retry" "$fp"
}

t_h2_interrupted_uninstall_resumes() {
    mkdir -p "$HOME/Applications/hyprMac.app/Contents" && echo "user's own build" >"$HOME/Applications/hyprMac.app/Contents/marker"
    local fp="$S/fp.before"
    sys_fp >"$fp"
    inst; expect_rc "install" 0
    mkdir -p "$S/pathbin"
    cat >"$S/pathbin/mv" <<'MV'
#!/bin/bash
/bin/mv "$@"; rc=$?
for last in "$@"; do :; done
if [ -n "${KILL_AFTER_MV_TO:-}" ] && [ "$last" = "$KILL_AFTER_MV_TO" ]; then kill -TERM "$PPID"; fi
exit $rc
MV
    chmod +x "$S/pathbin/mv"
    PATH="$S/pathbin:$PATH" KILL_AFTER_MV_TO="$HOME/Applications/hyprMac.app" uninst
    expect_rc "interrupted uninstall" 130
    contains "says how to continue" "$OUT" "re-run 'make uninstall'"
    check "journal written" test -s "$HOME/$STATE_DIR_REL/undone"
    uninst; expect_rc "re-run" 0
    eq "user app survives the re-run" "user's own build" "$(cat "$HOME/Applications/hyprMac.app/Contents/marker" 2>/dev/null)"
    same_fp "after resume" "$fp"
}

t_m4_dict_add_and_merge_import() {
    # Domain exists, AppleSymbolicHotKeys absent; the shim merges on import
    # like the real tool, so top-level removals must use defaults delete.
    set_pref com.apple.symbolichotkeys AppleSymbolicHotKeys null
    set_pref com.apple.symbolichotkeys Other '1'
    roundtrip "merge-import hotkeys"
    check "applied via defaults import" grep -q "^defaults import com.apple.symbolichotkeys " "$FAKE_STATE/calls.log"
    check "dict removed with defaults delete" grep -q "^defaults delete com.apple.symbolichotkeys AppleSymbolicHotKeys" "$FAKE_STATE/calls.log"
    eq "no empty dict left" absent "$(pref com.apple.symbolichotkeys AppleSymbolicHotKeys)"
    eq "unrelated top-level key kept" 1 "$(pref com.apple.symbolichotkeys Other)"
    # Domain absent before install: removed again.
    setup_sandbox "m4-no-domain"
    rm -f "$HOME/Library/Preferences/com.apple.symbolichotkeys.plist"
    roundtrip "no hotkeys domain"
    check "domain removed" test ! -e "$HOME/Library/Preferences/com.apple.symbolichotkeys.plist"
}

t_m9_unverified_exit_3() {
    inst; expect_rc "install" 0
    check "snapshot written" test -s "$HOME/$STATE_DIR_REL/before.snapshot"
    rm -f "$HOME/$STATE_DIR_REL/before.snapshot"
    uninst; expect_rc "uninstall without a snapshot" 3
    contains "says UNVERIFIED" "$OUT" "UNVERIFIED"
    not_contains "no false success" "$OUT" "hyprMac uninstalled"
}

t_m8_refuse_root_and_bad_home() {
    UID_VAL=0 inst --dry-run; expect_rc "UID 0" 1
    contains "root" "$OUT" "do not run hyprMac's installer as root"
    HOME="" inst --dry-run; expect_rc "empty HOME" 1
    contains "empty" "$OUT" "HOME is empty"
    HOME=/ inst --dry-run; expect_rc "HOME=/" 1
    contains "slash" "$OUT" "HOME=/"
    HOME="$S/nope" uninst; expect_rc "missing HOME" 1
    contains "missing" "$OUT" "HOME does not exist"
}

# ---------------------------------------------------- signing identity (opt-in) --
SIGN_ID="$SCRIPTS/sign_identity.sh"
sid() { OUT="$("$SIGN_ID" "$@" 2>&1)"; RC=$?; [ "${VERBOSE:-0}" = 1 ] && printf '%s\n' "$OUT" | sed 's/^/#   | /'; return 0; }
id_hash() { "$SIGN_ID" status; }
calls() { grep -cE "$1" "$FAKE_STATE/calls.log"; }
fake_sig() { cat "$1/Contents/_fakesig" 2>/dev/null || echo unsigned; }
# What `make app` does to the build: sign it.
sign_src() { "$SIGN_ID" sign "$APP_SRC" >/dev/null 2>&1; }

t_sign_identity_lifecycle() {
    local fp="$S/fp.before" h
    sys_fp >"$fp"
    eq "status before" absent "$(id_hash)"
    sid create; expect_rc "create" 0
    h="$(id_hash)"
    case "$h" in [0-9A-F]*) eq "hash is 40 hex" 40 "${#h}" ;; *) bad "no identity after create: $h" ;; esac
    check "imported non-extractable" grep -qE '^security import .* -x( |$)' "$FAKE_STATE/calls.log"
    check "into the login keychain only" grep -q "^security import .* -k $HOME/Library/Keychains/login.keychain-db" "$FAKE_STATE/calls.log"
    check "codesign may use the key" grep -qE "^security import .* -T $S/bin/codesign" "$FAKE_STATE/calls.log"
    contains "next step hint" "$OUT" "make install"
    check "no temp files (private key) left" test -z "$(/bin/ls -A "$S/tmp")"
    # Idempotent.
    : >"$FAKE_STATE/calls.log"
    sid create; expect_rc "create again" 0
    contains "says it exists" "$OUT" "already exists"
    eq "no second import" 0 "$(calls '^security import')"
    eq "same identity" "$h" "$(id_hash)"
    # Remove, twice.
    sid remove; expect_rc "remove" 0
    eq "status after remove" absent "$(id_hash)"
    sid remove; expect_rc "remove again" 0
    contains "nothing to remove" "$OUT" "nothing to remove"
    same_fp "create + remove" "$fp"
}

t_sign_identity_foreign_cert_is_never_deleted() {
    # A certificate with our name that `make sign-identity` did not make.
    local h=0123456789ABCDEF0123456789ABCDEF01234567
    mkdir -p "$FAKE_STATE/identities/$h"
    printf 'hyprMac Local Signing' >"$FAKE_STATE/identities/$h/name"
    printf -- '-----BEGIN CERTIFICATE-----\nsubject=CN = hyprMac Local Signing, O = someone else\n-----END CERTIFICATE-----\n' \
        >"$FAKE_STATE/identities/$h/cert.pem"
    sid create; expect_rc "create keeps it" 0
    contains "treated as existing" "$OUT" "already exists"
    sid remove; expect_rc "remove refuses" 1
    contains "explains" "$OUT" "was not created by 'make sign-identity'"
    eq "still there" "$h" "$(id_hash)"
    eq "no delete call" 0 "$(calls '^security delete-identity')"
}

t_sign_app_picks_identity_or_adhoc() {
    local app="$S/src/hyprMac.app" h
    sid sign "$app"; expect_rc "sign without identity" 0
    eq "ad-hoc" "-" "$(fake_sig "$app")"
    check "exact old codesign call" grep -qx "codesign --force --sign - --options runtime --identifier $BID $app" "$FAKE_STATE/calls.log"
    eq "never asked the keychain to sign" 0 "$(calls '^security (import|delete)')"
    sid create; h="$(id_hash)"
    sid sign "$app"; expect_rc "sign with identity" 0
    eq "signed with the identity" "$h" "$(fake_sig "$app")"
    contains "says so" "$OUT" "signed hyprMac.app with \"hyprMac Local Signing\""
    SIGN_ADHOC=1 sid sign "$app"; expect_rc "SIGN_ADHOC" 0
    eq "SIGN_ADHOC=1 forces ad-hoc" "-" "$(fake_sig "$app")"
    FAKE_SIGN_IDENTITY_FAILS=1 sid sign "$app"; expect_rc "identity signing fails" 0
    contains "warns" "$OUT" "falling back to an ad-hoc signature"
    eq "fell back to ad-hoc" "-" "$(fake_sig "$app")"
    sid sign "$S/nope.app"; expect_rc "missing app" 1
    sid frobnicate; expect_rc "unknown command" 1
}

t_install_without_identity_is_unchanged() {
    local fp="$S/fp.before"
    sys_fp >"$fp"
    inst; expect_rc "install" 0
    eq "no codesign calls" 0 "$(calls '^codesign')"
    eq "no security calls but the read-only lookup" 0 "$(grep -E '^security ' "$FAKE_STATE/calls.log" | grep -vcE '^security find-identity ' || true)"
    eq "bundle untouched (unsigned fake)" unsigned "$(fake_sig "$HOME/Applications/hyprMac.app")"
    contains "preflight says ad-hoc" "$(inst --preflight; printf '%s' "$OUT")" "none → ad-hoc signature"
    : >"$FAKE_STATE/calls.log"
    make_fake_app "$APP_SRC" 2
    inst; expect_rc "upgrade" 0
    check "upgrade resets Accessibility as before" grep -q "^tccutil reset Accessibility $BID" "$FAKE_STATE/calls.log"
    check "upgrade resets Input Monitoring on ad-hoc build" grep -q "^tccutil reset ListenEvent $BID" "$FAKE_STATE/calls.log"
    check "upgrade opens System Settings" grep -q "^open x-apple.systempreferences" "$FAKE_STATE/calls.log"
    eq "nothing signed" 0 "$(calls '^codesign --force')"
    contains "re-enable message" "$OUT" "re-enable hyprMac under Accessibility"
    uninst; expect_rc "uninstall" 0
    same_fp "ad-hoc roundtrip" "$fp"
}

t_install_signs_with_preexisting_identity() {
    local fp="$S/fp.before" h
    sid create; h="$(id_hash)"
    sys_fp >"$fp"
    inst --preflight
    contains "preflight shows identity" "$OUT" "present → the app is signed with it"
    inst; expect_rc "install" 0
    eq "installed app signed with the identity" "$h" "$(fake_sig "$HOME/Applications/hyprMac.app")"
    check "manifest has no identity entry" test -z "$(grep signing_identity "$HOME/$STATE_DIR_REL/manifest")"
    check "snapshot records the identity" grep -q '^signing-identity hyprMac Local Signing present' "$HOME/$STATE_DIR_REL/before.snapshot"
    uninst; expect_rc "uninstall" 0
    contains "verified" "$OUT" "rollback verified"
    eq "identity that existed before install stays" "$h" "$(id_hash)"
    same_fp "pre-existing identity" "$fp"
}

t_identity_created_while_installed_is_removed() {
    local fp="$S/fp.before" h
    sys_fp >"$fp"
    inst; expect_rc "install" 0
    check "snapshot says absent" grep -q '^signing-identity hyprMac Local Signing absent' "$HOME/$STATE_DIR_REL/before.snapshot"
    sid create; expect_rc "create while installed" 0
    contains "mentions update" "$OUT" "make update"
    contains "mentions uninstall" "$OUT" "make uninstall"
    check "recorded in the manifest" grep -qx "signing_identity_created ;" "$HOME/$STATE_DIR_REL/manifest"
    h="$(id_hash)"
    inst --preflight
    contains "preflight shows the recorded entry" "$OUT" "created while installed → removed on uninstall"
    # Upgrade now signs the installed app, and (old build was ad-hoc) resets Accessibility one last time.
    : >"$FAKE_STATE/calls.log"
    sign_src
    inst; expect_rc "upgrade" 0
    eq "installed app signed with the identity" "$h" "$(fake_sig "$HOME/Applications/hyprMac.app")"
    check "old build was ad-hoc: Accessibility reset" grep -q "^tccutil reset Accessibility $BID" "$FAKE_STATE/calls.log"
    check "old build was ad-hoc: Input Monitoring reset" grep -q "^tccutil reset ListenEvent $BID" "$FAKE_STATE/calls.log"
    # A later upgrade keeps the grant.
    : >"$FAKE_STATE/calls.log"
    make_fake_app "$APP_SRC" 3; sign_src
    inst; expect_rc "second upgrade" 0
    contains "keeps the grant" "$OUT" "the Accessibility grant still applies"
    eq "no tccutil reset" 0 "$(calls '^tccutil reset')"
    eq "System Settings not opened" 0 "$(calls '^open ')"
    eq "signed with the identity" "$h" "$(fake_sig "$HOME/Applications/hyprMac.app")"
    uninst; expect_rc "uninstall" 0
    contains "verified" "$OUT" "rollback verified"
    eq "identity removed again" absent "$(id_hash)"
    same_fp "identity created while installed" "$fp"
}

t_upgrade_resigns_unsigned_build_and_tolerates_failure() {
    local h
    inst; expect_rc "install (no identity)" 0
    sid create; h="$(id_hash)"
    make_fake_app "$APP_SRC" 2            # build made before the identity existed: unsigned
    inst; expect_rc "upgrade" 0
    eq "installed copy re-signed" "$h" "$(fake_sig "$HOME/Applications/hyprMac.app")"
    check "codesign on the staged copy" grep -q "^codesign --force --sign $h --options runtime --identifier $BID $HOME/Applications/.hyprMac-update/hyprMac.app" "$FAKE_STATE/calls.log"
    # codesign failing keeps the install working (ad-hoc/unsigned copy stays).
    make_fake_app "$APP_SRC" 3
    FAKE_SIGN_IDENTITY_FAILS=1 inst; expect_rc "upgrade with failing identity signing" 0
    contains "warns" "$OUT" "keeps its ad-hoc signature"
    eq "version 3 installed" 3 "$(cat "$HOME/Applications/hyprMac.app/Contents/Resources/version")"
    uninst; expect_rc "uninstall" 0
    contains "verified" "$OUT" "rollback verified"
    eq "identity created by us while installed is removed" absent "$(id_hash)"
}

t_failure_with_identity_rolls_back() {
    local s fp h
    for s in app lsregister launchagent_load done; do
        setup_sandbox "idfail-$s"
        sid create; h="$(id_hash)"
        fp="$S/fp.before"
        sys_fp >"$fp"
        export HYPR_FAIL_AT="$s"
        inst
        [ "$RC" != 0 ] || bad "[$s] install should fail"
        contains "[$s] rollback verified" "$OUT" "rollback verified"
        eq "[$s] pre-existing identity kept" "$h" "$(id_hash)"
        same_fp "failure at $s with identity" "$fp"
    done
}

t_verify_ignores_snapshots_from_older_versions() {
    inst; expect_rc "install" 0
    # A before-snapshot written before the signing-identity line existed.
    grep -v '^signing-identity ' "$HOME/$STATE_DIR_REL/before.snapshot" >"$S/old.snapshot"
    cp "$S/old.snapshot" "$HOME/$STATE_DIR_REL/before.snapshot"
    uninst; expect_rc "uninstall against an old snapshot" 0
    contains "verified" "$OUT" "rollback verified"
    # The line is compared when the before-snapshot has it.
    inst; expect_rc "install again" 0
    sid create; expect_rc "create while installed" 0
    OUT="$("$SCRIPTS/verify_rollback.sh" 2>&1)"; RC=$?
    expect_rc "verify sees the identity" 1
    contains "diff names the identity" "$OUT" "+signing-identity hyprMac Local Signing present"
}

t_sign_identity_dry_run_and_make() {
    local fp="$S/fp.before" out
    sys_fp >"$fp"
    sid create --dry-run; expect_rc "create --dry-run" 0
    contains "describes the certificate" "$OUT" "self-signed code-signing certificate"
    check "no mutating calls" test -z "$(grep -E "$MUTATING" "$FAKE_STATE/calls.log")"
    eq "no openssl" 0 "$(calls '^openssl')"
    same_fp "dry run" "$fp"
    sid create; sid remove --dry-run; expect_rc "remove --dry-run" 0
    contains "prints the delete" "$OUT" "security delete-identity"
    check "still there" test "$(id_hash)" != absent
    out="$(env -u DRY_RUN make -s -C "$ROOT" -n sign-identity DRY_RUN=1)"
    contains "make sign-identity DRY_RUN=1" "$out" "scripts/sign_identity.sh create --dry-run"
    out="$(env -u DRY_RUN make -s -C "$ROOT" -n sign-identity REMOVE=1)"
    contains "make sign-identity REMOVE=1" "$out" "scripts/sign_identity.sh remove"
    out="$(env -u DRY_RUN make -s -C "$ROOT" -n app)"
    contains "make app signs through the script" "$out" "scripts/sign_identity.sh sign build/hyprMac.app"
    not_contains "make app does not sign the bundle with codesign directly" "$out" "--identifier dev.codesmith28.hyprmac build/hyprMac.app"
}

# ---------------------------------------------- curl installer and hyprmac command --
# Zips the fake app the way release.yml does; $1 is the checksum to write ("" = the real one).
make_zip() {
    /usr/bin/ditto -c -k --sequesterRsrc --keepParent "$APP_SRC" "$S/hyprMac-9.9.9.zip"
    printf '%s  hyprMac-9.9.9.zip\n' "${1:-$(shasum -a 256 "$S/hyprMac-9.9.9.zip" | cut -d ' ' -f 1)}" >"$S/hyprMac-9.9.9.zip.sha256"
}
curl_install() { OUT="$(HYPRMAC_ZIP="$S/hyprMac-9.9.9.zip" /bin/sh "$ROOT/install.sh" 2>&1)"; RC=$?; }

t_curl_installer() {
    local fp="$S/fp.before"
    sys_fp >"$fp"
    make_zip
    DRY_RUN=1 curl_install; expect_rc "dry run" 0
    contains "dry run prints actions" "$OUT" "[dry-run]"
    contains "dry run shows the link" "$OUT" "ln -s"
    same_fp "dry run" "$fp"
    curl_install; expect_rc "install" 0
    check "app installed" test -x "$HOME/Applications/hyprMac.app/Contents/MacOS/hyprMac"
    check "manifest exists" test -f "$HOME/$STATE_DIR_REL/manifest"
    check "cli linked" test -x "$HOME/.local/bin/hyprmac"
    contains "PATH hint" "$OUT" "to your PATH"
    # The CLI uninstalls through the bundle; the manifest removes the link: back to the exact start.
    OUT="$("$HOME/.local/bin/hyprmac" --uninstall 2>&1)"; RC=$?
    expect_rc "hyprmac --uninstall" 0
    check "cli link removed" test ! -e "$HOME/.local/bin/hyprmac"
    same_fp "install then hyprmac --uninstall" "$fp"
}

t_curl_installer_bad_checksum() {
    local fp="$S/fp.before"
    sys_fp >"$fp"
    make_zip "$(printf '0%.0s' $(seq 64))"
    curl_install
    eq "exit code" 1 "$RC"
    contains "says why" "$OUT" "Checksum mismatch"
    same_fp "bad checksum" "$fp"
}

t_hyprmac_cli() {
    local cli="$SCRIPTS/hyprmac" out
    out="$("$cli" 2>&1)"; RC=$?
    expect_rc "no args" 0
    eq "usage lines" 9 "$(printf '%s\n' "$out" | wc -l | tr -d ' ')"
    for a in -h --help; do out="$("$cli" $a 2>&1)"; RC=$?; expect_rc "$a" 0; contains "$a usage" "$out" "usage: hyprmac"; done
    for a in --bogus "--reload now" -x; do out="$("$cli" $a 2>&1)"; RC=$?; expect_rc "$a" 2; contains "$a usage" "$out" "usage: hyprmac"; done
    # --reload sends SIGHUP to the (fake) running app, and complains when there is none.
    out="$(PATH="$S/bin:$PATH" "$cli" --reload 2>&1)"; RC=$?
    expect_rc "reload without the app" 1
    contains "reload message" "$out" "isn't running"
    echo manual >"$FAKE_STATE/running"
    out="$(PATH="$S/bin:$PATH" "$cli" --reload 2>&1)"; RC=$?
    expect_rc "reload" 0
    check "SIGHUP sent" grep -q "^pkill -HUP -x hyprMac" "$FAKE_STATE/calls.log"
}

# curl for `hyprmac --update`: releases/latest is version $1; install.sh only records that it ran.
fake_curl() {
    cat >"$S/bin/curl" <<CURL
#!/bin/sh
echo "\$*" >>"$S/curl.args"
case "\$*" in
    *releases/latest*) printf 'https://github.com/Codesmith28/hyprMac/releases/tag/v$1' ;;
    *) echo 'touch "$S/installer-ran"' ;;
esac
CURL
    chmod +x "$S/bin/curl"
}
app_version() { /usr/bin/plutil -extract CFBundleShortVersionString raw "$ROOT/macos/Resources/Info.plist"; }

t_hyprmac_update() {
    local cli="$APP_SRC/Contents/Resources/scripts/hyprmac" out fp="$S/fp.before"
    sys_fp >"$fp"
    fake_curl "$(app_version)"
    out="$(PATH="$S/bin:$PATH" "$cli" --update 2>&1)"; RC=$?
    expect_rc "same version" 0
    contains "says so" "$out" "already up to date"
    check "installer not run" test ! -e "$S/installer-ran"
    check "install.sh not even fetched" test -z "$(grep install.sh "$S/curl.args")"
    same_fp "same version" "$fp"
    fake_curl 999.0.0
    out="$(PATH="$S/bin:$PATH" "$cli" --update 2>&1)"; RC=$?
    expect_rc "newer release" 0
    contains "fetches install.sh from main" "$(cat "$S/curl.args")" "Codesmith28/hyprMac/main/install.sh"
    check "installer run" test -e "$S/installer-ran"
    printf '#!/bin/sh\nexit 22\n' >"$S/bin/curl"
    out="$(PATH="$S/bin:$PATH" "$cli" --update 2>&1)"; RC=$?
    expect_rc "download failure" 1
}

t_hyprmac_doctor_version_check_config() {
    local cli="$APP_SRC/Contents/Resources/scripts/hyprmac" out
    printf '#!/bin/sh\necho "bin $*"\n' >"$APP_SRC/Contents/MacOS/hyprMac"
    printf '#!/bin/sh\necho "%s"\n' "$S/tmp/" >"$S/bin/getconf"
    chmod +x "$S/bin/getconf"
    out="$("$cli" --version 2>&1)"; RC=$?
    expect_rc "--version" 0
    eq "--version" "hyprMac $(app_version)" "$out"
    eq "--check-config" "bin --check-config" "$("$cli" --check-config 2>&1)"
    eq "--check-config file" "bin --check-config /x y.lua" "$("$cli" --check-config "/x y.lua" 2>&1)"
    eq "doctor without the app" "bin --doctor" "$(PATH="$S/bin:$PATH" "$cli" --doctor 2>&1)"
    echo manual >"$FAKE_STATE/running"
    echo "live report" >"$FAKE_STATE/doctor-report"
    out="$(PATH="$S/bin:$PATH" "$cli" --doctor 2>&1)"; RC=$?
    expect_rc "doctor" 0
    eq "doctor prints the app's report" "live report" "$out"
    check "report deleted" test ! -e "$S/tmp/hyprmac-doctor.txt"
    rm "$FAKE_STATE/doctor-report"
    out="$(PATH="$S/bin:$PATH" "$cli" --doctor 2>&1)"; RC=$?
    expect_rc "doctor without an answer" 1
}

t_upgrade_failure_keeps_old_app() {
    local dest="$HOME/Applications/hyprMac.app" case_name
    inst; expect_rc "install" 0
    for case_name in info signature stage app swap; do
        make_fake_app "$APP_SRC" 2
        : >"$FAKE_STATE/calls.log"
        case "$case_name" in
            info) echo junk >"$APP_SRC/Contents/Info.plist"; inst ;;
            signature) mkdir "$APP_SRC/Contents/_CodeSignature"; FAKE_FAIL="codesign --verify" inst ;;
            *) HYPR_FAIL_AT="upgrade_$case_name" inst ;;
        esac
        expect_rc "[$case_name] upgrade" 1
        eq "[$case_name] old app kept" 1 "$(cat "$dest/Contents/Resources/version")"
        check "[$case_name] app running" test -e "$FAKE_STATE/running"
        check "[$case_name] agent loaded" grep -qx "$BID" "$FAKE_STATE/launchd.loaded"
        check "[$case_name] stage removed" test ! -e "$HOME/Applications/.hyprMac-update"
        eq "[$case_name] grants kept" 0 "$(calls '^tccutil reset')"
        case "$case_name" in
            info | signature | stage | app) eq "[$case_name] app never stopped" 0 "$(calls '^launchctl (kill|bootout)')" ;;
        esac
    done
}

t_upgrade_identical_bundle_keeps_grants() {
    inst; expect_rc "install" 0
    : >"$FAKE_STATE/calls.log"
    inst; expect_rc "same bundle again" 0
    eq "no tccutil reset" 0 "$(calls '^tccutil reset')"
    eq "System Settings not opened" 0 "$(calls '^open ')"
    check "app running" test -e "$FAKE_STATE/running"
    check "stage removed" test ! -e "$HOME/Applications/.hyprMac-update"
}

t_upgrade_with_launch_at_login_off() {
    local fp="$S/fp.before"
    sys_fp >"$fp"
    inst; expect_rc "install" 0
    "$LAUNCHCTL" disable "gui/$UID_VAL/$BID"
    make_fake_app "$APP_SRC" 2
    inst; expect_rc "upgrade" 0
    eq "new version" 2 "$(cat "$HOME/Applications/hyprMac.app/Contents/Resources/version")"
    check "agent loaded" grep -qx "$BID" "$FAKE_STATE/launchd.loaded"
    check "Launch at Login still off" grep -qx "$BID" "$FAKE_STATE/launchd.disabled"
    uninst; expect_rc "uninstall" 0
    same_fp "login off roundtrip" "$fp"
}

t_shared_folders_with_other_files() {
    inst; expect_rc "install" 0
    echo other >"$HOME/.local/bin/uv"
    echo other >"$HOME/.config/other.toml"
    echo other >"$HOME/Library/LaunchAgents/com.example.plist"
    echo '{}' >"$HOME/.config/hyprmac/state.json"
    uninst; expect_rc "uninstall" 0
    contains "warns" "$OUT" "now holds other files"
    not_contains "state.json is not a user edit" "$OUT" "your edited"
    check "other files kept" test -f "$HOME/.local/bin/uv" -a -f "$HOME/.config/other.toml"
    check "config removed" test ! -e "$HOME/.config/hyprmac"
    check "no FAILED marker" test ! -e "$HOME/Library/Application Support/hyprMac-verify"
    inst; expect_rc "reinstall" 0
}

t_interrupted_first_install() {
    local fp="$S/fp.before" m="$HOME/$STATE_DIR_REL/manifest"
    sys_fp >"$fp"
    inst; expect_rc "install" 0
    grep -vx "install_complete ;" "$m" >"$m.tmp"; mv "$m.tmp" "$m"
    inst; expect_rc "install again" 0
    contains "says why" "$OUT" "did not finish"
    not_contains "not treated as an upgrade" "$OUT" "replacing the app bundle only"
    check "completed" grep -qx "install_complete ;" "$m"
    uninst; expect_rc "uninstall" 0
    same_fp "interrupted install roundtrip" "$fp"
}

t_create_desktops_marker() {
    local marker="$HOME/Library/Application Support/hyprMac/create-desktops" fp="$S/fp.before"
    sys_fp >"$fp"
    inst; expect_rc "install" 0
    check "written on a fresh install" test -f "$marker"
    uninst; expect_rc "uninstall" 0
    contains "verified" "$OUT" "rollback verified"
    check "removed by uninstall" test ! -e "$marker"
    HYPR_FAIL_AT="done" inst
    check "removed by rollback" test ! -e "$marker"
    same_fp "marker rollback" "$fp"
    inst; rm "$marker"
    make_fake_app "$APP_SRC" 2
    inst; expect_rc "upgrade" 0
    check "not written on update" test ! -e "$marker"
}

t_curl_installer_arch() {
    local fp="$S/fp.before"
    sys_fp >"$fp"
    make_zip
    printf '#!/bin/sh\necho x86_64\n' >"$S/bin/uname"
    printf '#!/bin/sh\necho 0\n' >"$S/bin/sysctl"
    chmod +x "$S/bin/uname" "$S/bin/sysctl"
    PATH="$S/bin:$PATH" curl_install
    eq "Intel refused" 1 "$RC"
    contains "says why" "$OUT" "Apple silicon"
    same_fp "Intel" "$fp"
    printf '#!/bin/sh\necho 1\n' >"$S/bin/sysctl"
    DRY_RUN=1 PATH="$S/bin:$PATH" curl_install
    expect_rc "Rosetta shell on Apple silicon" 0
}

# ------------------------------- press-and-hold, keybindings, lock, legacy --
t_press_and_hold_values() {
    local v expected mode fp
    for v in absent true int false; do
        setup_sandbox "ph-$v"
        case "$v" in
            absent) set_pref -g ApplePressAndHoldEnabled null; expected=absent; mode=absent ;;
            true) set_pref -g ApplePressAndHoldEnabled true; expected=true; mode=backed_up ;;
            int) set_pref -g ApplePressAndHoldEnabled 1; expected=1; mode=backed_up ;;
            false) set_pref -g ApplePressAndHoldEnabled false; expected=false; mode=untouched ;;
        esac
        fp="$S/fp.before"
        sys_fp >"$fp"
        inst; expect_rc "[$v] install" 0
        eq "[$v] press-and-hold false during install" false "$(pref -g ApplePressAndHoldEnabled)"
        eq "[$v] unrelated global pref kept" '"Dark"' "$(pref -g AppleInterfaceStyle)"
        check "[$v] manifest records $mode" grep -qx "press_and_hold $mode ;" "$HOME/$STATE_DIR_REL/manifest"
        if [ "$mode" = backed_up ]; then
            check "[$v] backup plist exists" test -f "$HOME/$STATE_DIR_REL/backups/press_and_hold.plist"
        fi
        uninst; expect_rc "[$v] uninstall" 0
        eq "[$v] restored with exact value/type" "$expected" "$(pref -g ApplePressAndHoldEnabled)"
        same_fp "press-and-hold $v" "$fp"
    done
    # defaults export -g - works when .GlobalPreferences.plist is absent (returns empty dict plist).
    setup_sandbox "ph-domain-absent"
    rm -f "$HOME/Library/Preferences/.GlobalPreferences.plist"
    eq "export -g - on absent domain returns empty dict" '{}' \
        "$("$DEFAULTS" export -g - | /usr/bin/python3 -I -c 'import json,plistlib,sys; print(json.dumps(plistlib.loads(sys.stdin.buffer.read())))')"
}

t_keybindings_xml_merge_and_restore() {
    mkdir -p "$HOME/Library/KeyBindings"
    /usr/bin/python3 -I - "$HOME/Library/KeyBindings/DefaultKeyBinding.dict" <<'PY'
import plistlib, sys
d = {"~a": "moveWordBackward:", "~z": "noop:", "^f": "moveForward:"}
with open(sys.argv[1], "wb") as f:
    plistlib.dump(d, f, fmt=plistlib.FMT_XML, sort_keys=True)
PY
    cp "$HOME/Library/KeyBindings/DefaultKeyBinding.dict" "$S/orig.dict"
    local fp="$S/fp.before"
    sys_fp >"$fp"
    inst; expect_rc "install (XML merge)" 0
    check "manifest says backed_up" grep -qx "keybindings_dict backed_up ;" "$HOME/$STATE_DIR_REL/manifest"
    check "backup matches original byte-for-byte" cmp -s "$S/orig.dict" "$HOME/$STATE_DIR_REL/backups/DefaultKeyBinding.dict"
    eq "merged XML keeps custom & adds 60 noop" ok "$(/usr/bin/python3 -I - "$HOME/Library/KeyBindings/DefaultKeyBinding.dict" <<'PY'
import plistlib, sys
d = plistlib.load(open(sys.argv[1], "rb"))
want = {"~" + c: "noop:" for c in "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"}
want["~a"] = "moveWordBackward:"
want["^f"] = "moveForward:"
print("ok" if d == want else "bad:%d" % len(d))
PY
)"
    uninst; expect_rc "uninstall (XML restore)" 0
    check "restored byte-for-byte" cmp -s "$S/orig.dict" "$HOME/Library/KeyBindings/DefaultKeyBinding.dict"
    same_fp "keybindings XML merge" "$fp"
}

t_keybindings_openstep_merge_and_restore() {
    mkdir -p "$HOME/Library/KeyBindings"
    # Valid OpenStep ASCII plist: macOS CFPropertyListCreateFromXMLData requires
    # a trailing ';' after every dictionary entry (including the last one before '}').
    cat >"$HOME/Library/KeyBindings/DefaultKeyBinding.dict" <<'DICT'
{
    /* Block comment containing a brace: } */
    "~a" = "moveWordBackward:"; // line comment with }
    "\UF702" = "moveLeft:";
}
DICT
    cp "$HOME/Library/KeyBindings/DefaultKeyBinding.dict" "$S/orig.dict"
    local fp="$S/fp.before"
    sys_fp >"$fp"
    inst; expect_rc "install (OpenStep merge)" 0
    check "manifest says backed_up" grep -qx "keybindings_dict backed_up ;" "$HOME/$STATE_DIR_REL/manifest"
    check "backup matches original byte-for-byte" cmp -s "$S/orig.dict" "$HOME/$STATE_DIR_REL/backups/DefaultKeyBinding.dict"
    check "plutil lint passes merged OpenStep" "$PLUTIL" -lint -s "$HOME/Library/KeyBindings/DefaultKeyBinding.dict"
    check "existing ~a preserved" grep -q '"~a" = "moveWordBackward:";' "$HOME/Library/KeyBindings/DefaultKeyBinding.dict"
    check "existing UF702 preserved with semicolon" grep -q '"\\UF702" = "moveLeft:";' "$HOME/Library/KeyBindings/DefaultKeyBinding.dict"
    check "block comment with brace preserved" grep -q 'Block comment containing a brace: }' "$HOME/Library/KeyBindings/DefaultKeyBinding.dict"
    check "line comment with brace preserved" grep -q 'line comment with }' "$HOME/Library/KeyBindings/DefaultKeyBinding.dict"
    check "missing ~b added" grep -q '"~b" = "noop:";' "$HOME/Library/KeyBindings/DefaultKeyBinding.dict"
    check "missing ~9 added" grep -q '"~9" = "noop:";' "$HOME/Library/KeyBindings/DefaultKeyBinding.dict"
    uninst; expect_rc "uninstall (OpenStep restore)" 0
    check "restored byte-for-byte" cmp -s "$S/orig.dict" "$HOME/Library/KeyBindings/DefaultKeyBinding.dict"
    same_fp "keybindings OpenStep merge" "$fp"
}

t_keybindings_skip_cases() {
    # a) symlink skipped
    mkdir -p "$HOME/Library/KeyBindings"
    printf 'target\n' >"$S/kb-target"
    ln -s "$S/kb-target" "$HOME/Library/KeyBindings/DefaultKeyBinding.dict"
    local fp="$S/fp.before"
    sys_fp >"$fp"
    inst; expect_rc "install (symlink)" 0
    contains "warns symlink" "$OUT" "is a symlink; leaving it untouched"
    check "manifest untouched (symlink)" grep -qx "keybindings_dict untouched ;" "$HOME/$STATE_DIR_REL/manifest"
    check "still symlink" test -L "$HOME/Library/KeyBindings/DefaultKeyBinding.dict"
    uninst; expect_rc "uninstall (symlink)" 0
    same_fp "keybindings symlink" "$fp"

    # b) unparseable skipped
    setup_sandbox "kb-unparseable"
    mkdir -p "$HOME/Library/KeyBindings"
    printf '{{{ not a plist at all\n' >"$HOME/Library/KeyBindings/DefaultKeyBinding.dict"
    fp="$S/fp.before"
    sys_fp >"$fp"
    inst; expect_rc "install (unparseable)" 0
    contains "warns unparseable" "$OUT" "could not be parsed; leaving it untouched"
    check "manifest untouched (unparseable)" grep -qx "keybindings_dict untouched ;" "$HOME/$STATE_DIR_REL/manifest"
    eq "garbage preserved" '{{{ not a plist at all' "$(cat "$HOME/Library/KeyBindings/DefaultKeyBinding.dict")"
    uninst; expect_rc "uninstall (unparseable)" 0
    same_fp "keybindings unparseable" "$fp"

    # c) all target keys already bound -> untouched (custom bindings preserved)
    setup_sandbox "kb-all-present"
    mkdir -p "$HOME/Library/KeyBindings"
    /usr/bin/python3 -I - "$HOME/Library/KeyBindings/DefaultKeyBinding.dict" <<'PY'
import plistlib, sys
d = {"~" + c: "noop:" for c in "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"}
d["~x"] = "customAction:"
with open(sys.argv[1], "wb") as f:
    plistlib.dump(d, f, fmt=plistlib.FMT_XML, sort_keys=True)
PY
    cp "$HOME/Library/KeyBindings/DefaultKeyBinding.dict" "$S/orig.dict"
    fp="$S/fp.before"
    sys_fp >"$fp"
    inst; expect_rc "install (all present)" 0
    contains "leaves custom bindings" "$OUT" "leaving custom bindings untouched"
    check "manifest untouched (all present)" grep -qx "keybindings_dict untouched ;" "$HOME/$STATE_DIR_REL/manifest"
    check "file unchanged" cmp -s "$S/orig.dict" "$HOME/Library/KeyBindings/DefaultKeyBinding.dict"
    uninst; expect_rc "uninstall (all present)" 0
    same_fp "keybindings all present" "$fp"
}

t_lock_file_residue() {
    # Runtime lock file is removed on uninstall so SUPPORT_DIR is removed cleanly.
    local fp="$S/fp.before"
    sys_fp >"$fp"
    inst; expect_rc "install" 0
    check "lock created by fake app" test -f "$HOME/Library/Application Support/hyprMac/hyprMac.lock"
    uninst; expect_rc "uninstall" 0
    check "lock removed" test ! -e "$HOME/Library/Application Support/hyprMac/hyprMac.lock"
    check "SUPPORT_DIR removed" test ! -e "$HOME/Library/Application Support/hyprMac"
    same_fp "runtime lock cleanup" "$fp"

    # Pre-existing lock file is backed up and restored verbatim.
    setup_sandbox "lock-preexisting"
    mkdir -p "$HOME/Library/Application Support/hyprMac"
    printf 'old-pid-123\n' >"$HOME/Library/Application Support/hyprMac/hyprMac.lock"
    fp="$S/fp.before"
    sys_fp >"$fp"
    inst; expect_rc "install (pre-existing lock)" 0
    uninst; expect_rc "uninstall (pre-existing lock)" 0
    eq "old lock restored" "old-pid-123" "$(cat "$HOME/Library/Application Support/hyprMac/hyprMac.lock")"
    same_fp "pre-existing lock roundtrip" "$fp"
}

t_launchd_override_disabled_and_preloaded() {
    mkdir -p "$HOME/Library/LaunchAgents"
    cat >"$HOME/Library/LaunchAgents/$BID.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key><string>$BID</string>
	<key>ProgramArguments</key><array><string>/bin/true</string></array>
</dict>
</plist>
PLIST
    "$LAUNCHCTL" bootstrap "gui/$UID_VAL" "$HOME/Library/LaunchAgents/$BID.plist"
    "$LAUNCHCTL" disable "gui/$UID_VAL/$BID"
    cp "$HOME/Library/LaunchAgents/$BID.plist" "$S/orig-agent.plist"
    local fp="$S/fp.before"
    sys_fp >"$fp"
    inst; expect_rc "install (disabled + preloaded)" 0
    check "manifest records launchd_override disabled" grep -qx "launchd_override disabled ;" "$HOME/$STATE_DIR_REL/manifest"
    check "manifest records launchagent_preloaded" grep -qx "launchagent_preloaded ;" "$HOME/$STATE_DIR_REL/manifest"
    check "enabled during install" test -z "$(grep -x "$BID" "$FAKE_STATE/launchd.disabled" 2>/dev/null)"
    check "new agent loaded" grep -qx "$BID" "$FAKE_STATE/launchd.loaded"
    uninst; expect_rc "uninstall (disabled + preloaded)" 0
    check "old agent plist restored" cmp -s "$S/orig-agent.plist" "$HOME/Library/LaunchAgents/$BID.plist"
    check "old agent reloaded" grep -qx "$BID" "$FAKE_STATE/launchd.loaded"
    check "disabled override restored" grep -qx "$BID" "$FAKE_STATE/launchd.disabled"
    same_fp "disabled + preloaded roundtrip" "$fp"
}

t_legacy_manifest_and_snapshot_compat() {
    local custom='{"enabled":false,"value":{"parameters":[65535,100,1179648],"type":"standard"}}'
    local b64
    b64="$(/usr/bin/python3 -I -c 'import base64,json,plistlib,sys; print(base64.b64encode(plistlib.dumps(json.loads(sys.argv[1]),fmt=plistlib.FMT_BINARY)).decode())' "$custom")"
    set_pref com.apple.symbolichotkeys AppleSymbolicHotKeys.125 "$custom"
    # Build a legacy snapshot lacking launchd-override, global ApplePressAndHoldEnabled,
    # KeyBindings paths, hyprMac.lock, and hotkey 118..124.
    HYPR_SANDBOX=1 "$SCRIPTS/snapshot.sh" |
        grep -Ev '^(launchd-override |global ApplePressAndHoldEnabled |path ~/Library/KeyBindings(/DefaultKeyBinding\.dict)? |soft ls ~/Library/KeyBindings |path ~/Library/Application Support/hyprMac/hyprMac\.lock |hotkey (118|119|120|121|122|123|124) )' \
        >"$S/legacy.snapshot"
    local fp="$S/fp.before"
    sys_fp >"$fp"
    # Simulate an older install: hotkeys 125/126 changed, agent created & disabled, legacy manifest.
    mkdir -p "$HOME/$STATE_DIR_REL/backups" "$HOME/Library/LaunchAgents" "$HOME/Applications"
    cp -R "$APP_SRC" "$HOME/Applications/hyprMac.app"
    "$LSREGISTER" -f "$HOME/Applications/hyprMac.app"
    cat >"$HOME/Library/LaunchAgents/$BID.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key><string>$BID</string>
	<key>ProgramArguments</key><array><string>$HOME/Applications/hyprMac.app/Contents/MacOS/hyprMac</string></array>
</dict>
</plist>
PLIST
    "$LAUNCHCTL" bootstrap "gui/$UID_VAL" "$HOME/Library/LaunchAgents/$BID.plist"
    "$LAUNCHCTL" disable "gui/$UID_VAL/$BID"
    set_pref com.apple.symbolichotkeys AppleSymbolicHotKeys.125 '{"enabled":true,"value":{"parameters":[56,28,524288],"type":"standard"}}'
    set_pref com.apple.symbolichotkeys AppleSymbolicHotKeys.126 '{"enabled":true,"value":{"parameters":[57,25,524288],"type":"standard"}}'
    cp "$S/legacy.snapshot" "$HOME/$STATE_DIR_REL/before.snapshot"
    cat >"$HOME/$STATE_DIR_REL/manifest" <<MAN
hyprmac-manifest 2 ;
dir_created support ;
dir_created state ;
app_installed ;
lsregister ;
hotkey 125 replaced $b64 ;
hotkey 126 absent ;
dir_created launchagents ;
agent_plist_created ;
tcc_reset ;
launchagent_loaded ;
install_complete ;
MAN
    # Upgrade emits the legacy hint.
    inst; expect_rc "upgrade on legacy manifest" 0
    contains "legacy upgrade hint" "$OUT" "predates ⌥1–⌥9 shortcut and special-character setup"
    # Uninstall restores legacy b64 hotkey, runs legacy launchctl enable, verifies legacy snapshot.
    : >"$FAKE_STATE/calls.log"
    uninst; expect_rc "uninstall legacy manifest" 0
    contains "verified against legacy snapshot" "$OUT" "rollback verified"
    eq "125 restored from legacy b64" "$custom" "$(pref com.apple.symbolichotkeys AppleSymbolicHotKeys.125)"
    eq "126 removed" absent "$(pref com.apple.symbolichotkeys AppleSymbolicHotKeys.126)"
    check "legacy launchctl enable ran" grep -q "^launchctl enable gui/$UID_VAL/$BID" "$FAKE_STATE/calls.log"
    check "label enabled after legacy uninstall" test -z "$(grep -x "$BID" "$FAKE_STATE/launchd.disabled" 2>/dev/null)"
    same_fp "legacy manifest roundtrip" "$fp"
}

# ------------------------------------------------------------------ runner --
run_one() { # number name function
    local st="not ok"
    if (
        setup_sandbox "$(printf '%s' "$2" | tr -c 'a-zA-Z0-9\n' '-')"
        CUR_OK=1
        "$3"
        [ "$CUR_OK" = 1 ]
    ) >"$ROOT_TMP/$1.log" 2>&1; then
        st=ok
        : >"$ROOT_TMP/$1.ok"
    fi
    echo "$st $1/$TOTAL - $2"
}

tap() { # name function
    case "$1" in *"$FILTER"*) ;; *) return 0 ;; esac
    N=$((N + 1))
    NAMES[N]="$1"
    # Polling, because macOS's bash 3.2 has no `wait -n`.
    while [ "$(jobs -rp | wc -l)" -ge "$JOBS" ]; do sleep 0.1; done
    run_one "$N" "$1" "$2" &
}

TOTAL="$(sed -n 's/^tap "\([^"]*\)".*/\1/p' "$HERE/run.sh" | grep -cF -- "$FILTER")"
echo "TAP version 13"
echo "1..$TOTAL"
tap "1 clean install then uninstall leaves zero diff" t_clean_roundtrip
tap "2 install twice (upgrade) then uninstall restores originals" t_upgrade
tap "3 uninstall without install is a no-op" t_uninstall_without_install
tap "4 preexisting hotkeys 118..126: replaced backed up & restored, matching untouched, absent added & removed" t_hotkey_preexisting
tap "5 Stage Manager absent/true/false/int/float/no-domain restored exactly" t_stage_manager_values
tap "6 failure injected at each install step rolls back to zero diff" t_failure_at_each_step
tap "6b failure injected in each system command rolls back to zero diff" t_failure_of_each_command
tap "7 pre-existing ~/.config/hyprmac is preserved" t_config_preexisting
tap "8 KEEP_CONFIG=1 keeps the config" t_keep_config
tap "9 changed ncprefs entry removed, other apps untouched" t_ncprefs_changed_entry
tap "10 user changes to unrelated hotkeys 60 and 127 survive uninstall" t_unrelated_hotkey_change
tap "11 --dry-run changes nothing (install and uninstall)" t_dry_run
tap "12 uninstall from the in-bundle script copy without the repo" t_uninstall_from_bundle
tap "13 sandbox guard refuses real command paths and the real HOME" t_sandbox_guard
tap "14 verify_rollback detects divergence" t_verify_detects_divergence
tap "15 pre-existing app data and app bundle are left/restored" t_preexisting_residue_and_app
tap "16 missing activateSettings warns about logout" t_no_activate_settings
tap "17 missing APP_SRC fails before any change" t_missing_app_src
tap "18 quit via SIGTERM (launchd or pkill), SIGKILL after 3 s, never Apple Events" t_quit_paths
tap "19 lsregister counts only the installed path; build copies ignored" t_lsregister_build_copies
tap "20 Stage Manager read-back, visibility note, no WindowManager restart" t_stage_manager_verify
tap "21 logs and crash reports: new ones removed, pre-existing restored" t_crash_reports
tap "22 make install/uninstall DRY_RUN=1 pass --dry-run" t_make_dry_run
tap "23 --preflight is read-only and reports the planned changes" t_preflight
tap "24 C1 manifest paths are allowlisted; tampered/torn manifests are refused" t_c1_manifest_paths_not_trusted
tap "25 H1 a failed undo keeps manifest, journal and backups; retry finishes" t_h1_failed_undo_keeps_state
tap "26 H2 interrupted uninstall is journaled and resumes safely" t_h2_interrupted_uninstall_resumes
tap "27 M4 merge-import hotkeys / defaults delete" t_m4_dict_add_and_merge_import
tap "28 M9 no snapshot means exit 3 UNVERIFIED" t_m9_unverified_exit_3
tap "29 M8 refuses root, empty HOME, HOME=/, missing HOME" t_m8_refuse_root_and_bad_home
tap "30 sign-identity: create is idempotent, remove undoes it, non-extractable key, login keychain only" t_sign_identity_lifecycle
tap "31 sign-identity: a same-named certificate we did not make is never deleted" t_sign_identity_foreign_cert_is_never_deleted
tap "32 make app signing: identity when present, ad-hoc otherwise (and SIGN_ADHOC, failure fallback)" t_sign_app_picks_identity_or_adhoc
tap "33 without an identity install and upgrade behave exactly as before" t_install_without_identity_is_unchanged
tap "34 install signs with a pre-existing identity; uninstall leaves it" t_install_signs_with_preexisting_identity
tap "35 identity created while installed is recorded, keeps the grant on upgrade, removed on uninstall" t_identity_created_while_installed_is_removed
tap "36 upgrade re-signs an unsigned build; a failing sign does not break it" t_upgrade_resigns_unsigned_build_and_tolerates_failure
tap "37 failures with an identity present roll back and keep the identity" t_failure_with_identity_rolls_back
tap "38 verify ignores the signing line of older snapshots, compares it otherwise" t_verify_ignores_snapshots_from_older_versions
tap "39 sign-identity --dry-run and the make targets" t_sign_identity_dry_run_and_make
tap "40 launch-at-login disable is undone (launchctl enable) before the agent is removed" t_login_item_disabled
tap "41 curl installer: local zip, DRY_RUN, CLI link, hyprmac --uninstall restores everything" t_curl_installer
tap "42 curl installer refuses a zip whose checksum does not match" t_curl_installer_bad_checksum
tap "43 hyprmac: usage, unknown flag exits 2, --reload sends SIGHUP, --update fetches install.sh" t_hyprmac_cli
tap "44 ApplePressAndHoldEnabled: absent/true/int/false restored exactly; export -g - on absent domain" t_press_and_hold_values
tap "45 DefaultKeyBinding.dict: XML plist merged and restored byte-for-byte" t_keybindings_xml_merge_and_restore
tap "46 DefaultKeyBinding.dict: OpenStep ASCII with UF7xx & comment brace merged and restored byte-for-byte" t_keybindings_openstep_merge_and_restore
tap "47 DefaultKeyBinding.dict: symlink, unparseable, and all-target-keys-present left untouched" t_keybindings_skip_cases
tap "48 hyprMac.lock: runtime lock removed cleanly; pre-existing lock backed up and restored" t_lock_file_residue
tap "49 pre-existing launchd_override disabled + launchagent_preloaded restored on uninstall" t_launchd_override_disabled_and_preloaded
tap "50 legacy manifest (hotkey 125 replaced b64) and legacy snapshot compatibility" t_legacy_manifest_and_snapshot_compat
tap "51 a failed upgrade keeps the old app running" t_upgrade_failure_keeps_old_app
tap "52 upgrading to an identical bundle keeps the grants" t_upgrade_identical_bundle_keeps_grants
tap "53 upgrade with Launch at Login off works and keeps it off" t_upgrade_with_launch_at_login_off
tap "54 uninstall keeps shared folders other software filled, and reinstall works" t_shared_folders_with_other_files
tap "55 an interrupted first install is undone, not upgraded" t_interrupted_first_install
tap "56 create-desktops marker: fresh install only, removed by uninstall and rollback" t_create_desktops_marker
tap "57 hyprmac --update: same version is a no-op, failed download exits non-zero" t_hyprmac_update
tap "58 hyprmac --doctor, --version, --check-config" t_hyprmac_doctor_version_check_config
tap "59 curl installer refuses Intel, accepts a Rosetta shell" t_curl_installer_arch
wait
i=1
while [ "$i" -le "$N" ]; do
    if [ ! -e "$ROOT_TMP/$i.ok" ]; then
        FAILED=$((FAILED + 1))
        FAILED_NAMES="$FAILED_NAMES
#   - ${NAMES[i]}"
    fi
    if [ -s "$ROOT_TMP/$i.log" ]; then
        echo "# --- ${NAMES[i]}"
        cat "$ROOT_TMP/$i.log"
    fi
    i=$((i + 1))
done
if [ "$FAILED" -gt 0 ]; then
    echo "# FAILED $FAILED of $N:$FAILED_NAMES"
    exit 1
fi
echo "# all $N passed"
