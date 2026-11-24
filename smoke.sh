#!/bin/bash
set -euo pipefail
cd -- "$(dirname -- "$0")"

verdict() {
    result=$?
    if [ "$result" -eq 0 ]; then
        printf 'PASS: Picky built, signed, browser discovery checked, running, and registered for http; %s; default unchanged by smoke.\n' "$handlers"
    else
        printf 'FAIL: Picky smoke check failed (exit %s).\n' "$result" >&2
    fi
}
trap verdict EXIT

# Stop this directory's app before replacing its signed executable.
pkill -f "^$PWD/build/Picky.app/Contents/MacOS/Picky$" || true
make
plutil -lint build/Picky.app/Contents/Info.plist
# The file provider can restore Finder metadata after signing; clear it before verification.
xattr -dr com.apple.ResourceFork build/Picky.app
xattr -dr com.apple.FinderInfo build/Picky.app
codesign --verify --deep build/Picky.app  # non-strict: iCloud re-attaches FinderInfo

build/Picky.app/Contents/MacOS/Picky --list-browsers > build/browsers.tsv
awk -F '\t' '
    $2 == "com.apple.Safari" { safari = 1 }
    $2 == "com.google.Chrome" { chrome = 1 }
    $1 ~ /ChatGPT|Picky/ || $2 == "com.openai.codex" || $2 == "com.wainei.picky" { unwanted = 1 }
    END { if (!safari || !chrome || unwanted) {
        print "Browser discovery must include Safari and Chrome, and exclude ChatGPT and Picky" > "/dev/stderr"
        exit 1
    } }
' build/browsers.tsv

# Six lines: check the live app and registration, then only READ both defaults.
cat > build/check-handler.swift <<'SWIFT'
import AppKit
import CoreServices
let identifier = "com.wainei.picky"
guard !NSRunningApplication.runningApplications(withBundleIdentifier: identifier).isEmpty else { fputs("Picky is not running\n", stderr); exit(1) }
guard let handlers = LSCopyAllHandlersForURLScheme("http" as CFString)?.takeRetainedValue() as? [String], handlers.contains(identifier) else { fputs("Picky is not registered for http\n", stderr); exit(1) }
for scheme in ["http", "https"] { guard let handler = LSCopyDefaultHandlerForURLScheme(scheme as CFString)?.takeRetainedValue() as String? else { fputs("No default handler for \(scheme)\n", stderr); exit(1) }; print("\(scheme): \(handler == identifier ? "Picky" : "another app (\(handler))")") }
SWIFT
TMPDIR="$PWD/build/tmp" xcrun swiftc -module-cache-path build/module-cache \
    build/check-handler.swift -o build/check-handler
open -g "$PWD/build/Picky.app"

# Launch Services registration can finish shortly after open returns.
handlers=""
for attempt in {1..25}; do
    if handlers=$(build/check-handler 2>build/check-handler.log); then
        handlers=${handlers//$'\n'/; }
        exit 0
    fi
    sleep 0.2
done
cat build/check-handler.log >&2
exit 1
