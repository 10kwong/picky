#!/bin/bash
# Independent verification of Picky, written after the Hydrogen review.
# Checks browser discovery, registration, and the background app lifecycle.
set -uo pipefail
cd -- "$(dirname -- "$0")/.."

fail=0
step() { printf '\n== %s\n' "$1"; }
ok()   { printf 'ok   %s\n' "$1"; }
bad()  { printf 'FAIL %s\n' "$1"; fail=1; }

app="$PWD/build/Picky.app"
executable="$app/Contents/MacOS/Picky"
stop_picky() {
    pkill -f "^${executable}$" 2>/dev/null || true
    for _ in {1..50}; do
        pgrep -xf "$executable" >/dev/null || return 0
        sleep 0.1
    done
    return 1
}
wait_for_pid() {
    for _ in {1..50}; do
        picky_pid=$(pgrep -xf "$executable") && return 0
        sleep 0.1
    done
    return 1
}
check_window() {
    local label=$1 mode=$2 info
    info=$(lsappinfo info -only applicationtype,bundlepath "$picky_pid")
    printf '%s\n' "$info" | sed 's/^/     /'
    if [[ "$info" == *'"ApplicationType"="UIElement"'* && "$info" == *"\"LSBundlePath\"=\"$app\""* ]] &&
       build/check-lifecycle "$picky_pid" "$mode"; then
        ok "$label"
    else
        bad "$label"
    fi
}
trap stop_picky EXIT

step "build"
stop_picky || { bad "stop the workspace copy before building"; exit 1; }
mkdir -p build/tmp
export TMPDIR="$PWD/build/tmp"
build_log=build/picky-verify-build.log
if make >"$build_log" 2>&1; then ok "make"; else bad "make (see $build_log)"; tail -5 "$build_log"; fi
codesign --verify --deep build/Picky.app 2>/dev/null && ok "codesign verify" || bad "codesign verify"  # non-strict: iCloud re-attaches FinderInfo

step "discovery rule (review P1.2)"
list=$(build/Picky.app/Contents/MacOS/Picky --list-browsers 2>/dev/null)
printf '%s\n' "$list" | sed 's/^/     /'
grep -qi "^Safari" <<<"$list"  && ok "Safari listed"  || bad "Safari missing"
grep -qi "Chrome"  <<<"$list"  && ok "Chrome listed"  || bad "Chrome missing"
grep -qi "ChatGPT" <<<"$list"  && bad "ChatGPT admitted (non-browser)" || ok "ChatGPT excluded"
grep -qi "^Picky"  <<<"$list"  && bad "Picky lists itself" || ok "Picky not self-listed"

step "private windows"
safari=$("$executable" --private-test com.apple.Safari)
grep -qx $'executable\t/usr/bin/osascript' <<<"$safari" && grep -qx $'arg\ton run argv' <<<"$safari" &&
    [ "$(tail -1 <<<"$safari")" = $'arg\thttps://example.com/a?q=%22x%22&y=\'1\'' ] &&
    ok "Safari: osascript, URL passed as the last argv item" || bad "Safari private arguments"
grep -qx $'arg\t--incognito' <<<"$("$executable" --private-test com.google.Chrome)" && ok "Chrome: --incognito" || bad "Chrome private switch"
grep -qx $'arg\t-private-window' <<<"$("$executable" --private-test org.mozilla.firefox)" && ok "Firefox: -private-window" || bad "Firefox private switch"
[ "$("$executable" --private-test com.example.none)" = unsupported ] && ok "unknown browser unsupported" || bad "unknown browser"
flag=$("$executable" --private-flag-test) && ok "live ⌘: $flag" || bad "live ⌘: $flag"

step "registration"
handlers=$(swift -e 'import AppKit; import CoreServices
let h = LSCopyAllHandlersForURLScheme("http" as CFString)!.takeRetainedValue() as! [String]
print(h.contains("com.wainei.picky") ? "registered" : "missing")
let d = LSCopyDefaultHandlerForURLScheme("http" as CFString)!.takeRetainedValue() as String
print("default=" + d)' 2>/dev/null)
printf '%s\n' "$handlers" | sed 's/^/     /'
grep -q registered <<<"$handlers" && ok "registered for http" || bad "not registered for http"

step "Settings, URL picker, and background UI"
if xcrun swiftc -module-cache-path build/module-cache verify/check-lifecycle.swift -o build/check-lifecycle; then
    if open -n "$app" && wait_for_pid; then
        check_window "plain launch shows Settings without a Dock tile or status item" settings
        if open -a "$app" 'about:blank'; then
            check_window "URL delivery to a running Picky shows only the picker" picker
            build/check-lifecycle "$picky_pid" escape && ok "Esc closes the picker" || bad "Esc closes the picker"
        else
            bad "deliver a URL to the running app"
        fi
        if open -a "$app"; then
            check_window "reopen without a URL shows Settings" settings
        else
            bad "reopen the running app"
        fi
    else
        bad "launch the workspace copy without a URL"
    fi

    if stop_picky && open -n -a "$app" 'about:blank' && wait_for_pid; then
        check_window "cold URL launch shows only the picker, without a Dock tile or status item" cold-picker
        if build/check-lifecycle "$picky_pid" escape && open -a "$app" 'about:blank' &&
           build/check-lifecycle "$picky_pid" picker; then
            check_window "⌘, opens Settings while Picky is active" settings-shortcut
            build/check-lifecycle "$picky_pid" quit-shortcut && ok "⌘Q quits Picky" || bad "⌘Q quits Picky"
        else
            bad "dismiss and reopen the picker for shortcut checks"
        fi
    else
        bad "launch the workspace copy with a URL"
    fi
else
    bad "compile the Accessibility check"
fi

printf '\n'
if [ "$fail" -eq 0 ]; then echo "VERDICT: PASS — all checks green"; else echo "VERDICT: FAIL — see lines above"; fi
exit "$fail"
