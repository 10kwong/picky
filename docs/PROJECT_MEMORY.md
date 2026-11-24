# Project memory

## Minimal local browser picker

- Status: accepted.
- Context: The user requested a free Velja replacement with the core URL-to-browser picker only.
- Current state: Picky uses one Swift/AppKit source and a plain Makefile. [DESIGN.md](../DESIGN.md) records the initial decisions. All project outputs stay in this directory. The app has no networking, telemetry, licence logic, or dependencies.
- Reasoning: Native Launch Services and a picker panel handle URL routing. The original menu-bar item was superseded by the background lifecycle below.
- Alternatives: SwiftPM, routing rules, profiles, and clipboard handling are outside the requested scope. The initial AppKit-only decision still applies to the picker. The Settings redesign uses SwiftUI hosted in AppKit.
- Evidence/source: User task, 2026-11-22; implementation and executable verification are described in [README.md](../README.md).
- Verification: Final `./smoke.sh` passed compilation, signature verification, launch, and HTTP registration without changing either default handler. A local AppKit harness passed discovery (including Safari, Chrome, and Edge), icon/layout checks, original-URL batching, number-key and button dispatch, and Esc cleanup. Native visual inspection was unavailable because the computer-use tool timed out.
- Revisit when: The user requests additional routing behaviour or macOS changes its default-handler APIs.

## Browser URL roles

- Status: accepted.
- Context: Initial strict `Viewer` filtering omitted Safari, Chrome, and Edge on this Mac.
- Current state: Web URL declarations qualify when the role is `Viewer` or absent; explicit other roles are excluded. HTML document support is also required (`public.html`, the `html` extension, or `text/html` MIME type). Scan `/Applications`, `/System/Applications`, and `~/Applications`; open the discovered bundle URL directly.
- Reasoning: Installed browser Info.plists omit this optional field, so requiring it prevents the core picker from showing common browsers.
- Evidence/source: Direct inspection of the three installed bundles on 2026-11-22 and the local AppKit check.
- Discovery also includes hidden entries: macOS marks `/Applications/Safari.app`, a symlink into the system Cryptex, as hidden. Skipping hidden files omitted Safari. The original URL-only rule admitted ChatGPT; the HTML requirement supersedes that rule following [hydrogen-review.md](../hydrogen-review.md) and the user's fix request on 2026-11-22. Velja still qualifies; no browser catalogue is maintained.
- Verification: `--list-browsers` and the extended smoke check include Safari and Google Chrome, and exclude ChatGPT and Picky.
- Audit follow-up: Validate the declared executable before claiming a bundle identifier and disable running-application substitution when opening. This lets a working copy follow a broken duplicate and honors the selected installation. See [bug-audit-sol.md](../bug-audit-sol.md).
- The picker scans on a background queue so URL delivery stays responsive. Arrivals share the in-flight scan and appear together. The CLI and snapshot paths scan synchronously. Folder symlinks are walked using canonical paths to stop loops, with app bundle contents excluded.
- Revisit when: Browser metadata changes or the user requests excluding other qualifying URL/HTML handlers.

## Consent and picker completion

- Status: accepted.
- Context: The independent review found synchronous default-handler checks racing macOS consent, lost URLs on browser launch failure, and shortcuts consumed by the URL field editor.
- Current state: Set `http`, then `https`, through the macOS 12 `NSWorkspace` completion API and alert only on actual errors. Hide the picker during launch, retain URLs until success, restore on failure, and retain arrivals during launch for the next choice. Handle Esc and unmodified 1–9 in `PickerPanel.sendEvent(_:)`; activate before showing the panel, using `NSApp.activate()` on macOS 14 or later.
- Reasoning: Completion results determine success; ordering a panel out preserves its pending batch. One panel event override intercepts keys before the field editor. A callback from a cancelled picker must not alter a newer picker.
- Alternatives: The previous immediate handler re-read, closing before launch completion, and dual keyboard overrides are superseded.
- Evidence/source: [hydrogen-review.md](../hydrogen-review.md), user instructions dated 2026-11-22, warning-free macOS 12-targeted app build, and a local AppKit harness with controlled workspace completions. The harness verifies error-only alerts, exact bundle URL dispatch, failure retry, keyboard focus, and in-flight batching without changing system defaults. The smoke check passes; its existing read-only handler checker still emits deprecation warnings.
- Audit follow-up: Serialize the two registration calls and group their results if either fails. Defer those alerts until the picker has closed and the queue is empty. Links received during an alert wait in memory. Empty discovery offers Retry or Cancel so links can survive a rescan. See [bug-audit-sol.md](../bug-audit-sol.md).
- The [second audit](../reaudit-sol.md) moved empty discovery into the Command Sheet. The panel snapshots its URL batch so Cancel removes only that prefix, while Retry and programmatic closure preserve the queue. The panel ignores key repeats. Starting a registration attempt clears queued errors from earlier attempts.
- Revisit when: macOS changes these completion or event-delivery contracts.

## Signing in this folder

- Status: accepted.
- Context: The file provider adds Finder metadata to the generated `.app`, which ad-hoc signing rejects.
- Current state: Before signing, remove only `com.apple.FinderInfo` and `com.apple.ResourceFork` recursively from the generated bundle. Remove Finder metadata last, immediately before signing, because the file provider can restore it between cleanup commands. Smoke clears the same two metadata attributes immediately before strict signature verification; the signature check itself remains unchanged.
- Reasoning: Clearing all extended attributes also removes provider metadata, provoking the provider to restore the forbidden Finder attribute during signing. Selective removal preserves the provider marker.
- Evidence/source: Local signing failures, attribute inspection, and successful selective cleanup on 2026-11-22.
- Revisit when: Signing fails after this targeted cleanup.

## Command Sheet picker

- Status: accepted; supersedes the titled button panel and modal launch-failure alert described in the original implementation.
- Context: The user selected the Command Sheet direction from [redesign-neon.md](../redesign-neon.md) on 2026-11-22.
- Current state: One Swift/AppKit file implements the 340 pt borderless floating sheet, pointer-display placement, custom 42 pt rows, shared hover/keyboard selection, read-only URL summary and batch pill, inline launch errors, semantic appearance updates, and Reduce Motion-aware transitions. Browser discovery and asynchronous default registration retain the Hydrogen fixes.
- Reasoning: A vertical command surface keeps browser names readable and supports both direct number shortcuts and list navigation without a search field. Launch starts before dismissal; completion waits for the animation so a fast failure cannot be hidden by an older dismiss callback. URLs remain intact until successful opening or cancellation.
- Alternatives: Switcher Dock and Pointer Popover were rejected in the supplied design spec. Component height arithmetic takes precedence over its inconsistent example totals: four rows yield 266 pt, nine yield 486 pt, and overflow yields 465 pt, plus 28 pt when showing an error.
- Evidence/source: User redesign request and [redesign-neon.md](../redesign-neon.md); generated local AppKit harness `build/check-command-sheet.swift` checks geometry, keyboard focus, scrolling, hover guard, original-URL batches, failure recovery, and asynchronous defaults. Light/dark view renders were inspected. `make` and `./smoke.sh` passed; smoke verified signing, Safari/Chrome discovery and exclusions, launch, and HTTP registration while leaving both defaults unchanged.
- Audit follow-up: Only the current panel handles input. Repeats still navigate, and Shift can produce number shortcuts on layouts such as AZERTY. Row tooltips show full names and the launch error gives a separate recovery instruction. The 340 pt sheet shrinks within the display's visible frame when needed. See [bug-audit-sol.md](../bug-audit-sol.md).
- The [second audit](../reaudit-sol.md) restored the 373 pt viewport cap for lists above nine rows. A fading panel continues to intercept clicks, while its ownership and dismissal guards reject input. A local AppKit probe verified the viewport heights, WindowServer hit-testing during the fade, and the discovery and registration recovery paths.
- The first URL in a pending batch captures the pointer before discovery starts. The sheet opens 14 pt to its right and below, flips at the display's visible edges, and clamps to a 12 pt inset to clear the menu bar and Dock. This supersedes the upper-third placement in DESIGN.md.
- Revisit when: Browser counts or accessibility requirements outgrow the compact list, or macOS changes panel behavior.

## Glass settings and private browsing

- Status: accepted.
- Context: The user requested clearer Liquid Glass, native settings, and modifier-triggered private browsing.
- Current state: The frame-restoring Settings window hosts SwiftUI with a live Command Sheet preview. Changes persist immediately in the `com.wainei.picky` defaults domain. The retained panel reloads its appearance on each presentation and snapshots the private modifier when forming a new batch. The picker defaults to clear glass and a 24 pt radius. An absent `glassTint` lets macOS supply the tint, superseding the previous neutral default. Explicit colors saved by the old Settings window carry forward as overrides. Before macOS 26 the panel uses popover material and Settings disables its glass controls.
- The Tint row offers System, Blue, Purple, Pink, and Graphite. System removes `glassTint`, and the other swatches save the corresponding system `NSColor` archive. Older custom colors stay active in the preview and picker until the user chooses a swatch. A local probe verified persistence and live preview updates for all five swatches.
- The preview and visible panel observe workspace display accessibility changes. The panel also re-reads those flags before each presentation. Reduce Transparency uses an opaque window-color surface with a 0.5 pt border. Increase Contrast raises the border alpha to 0.28 and the selected-row fill alpha to 0.12 in light mode or 0.18 in dark mode. Semantic colors continue to follow macOS.
- Reasoning: Capture global modifier flags at URL delivery so discovery latency cannot change the result. Contiguous links with the same mode share a picker and preserve arrival order. Command plus 1–9 requests private browsing for that choice independently of the configured modifier.
- Launch behavior: Normal opens use Launch Services. Private opens pass the URL and the browser's private switch directly to the discovered executable on a background queue. Unsupported browsers keep the picker open with an inline error.
- Update 2026-11-23: Private mode is live while the picker is open. It mirrors ⌘ through `flagsChanged` on the key panel, and the arrival flags only group links. Safari opens privately through `/usr/bin/osascript`: activate, ⌘⇧N through System Events, then set the URL from `argv`. This needs Accessibility, and a failure restores the picker with an inline banner. `--private-test` prints the command and `--private-flag-test` checks the live state.
- Evidence/source: User request dated 2026-11-22 and implementation in [Sources/main.swift](../Sources/main.swift). The hidden `--private-test` command reports the resolved executable and sample arguments.
- Verification: `make`, `./smoke.sh`, and `./verify/verify.sh` passed. A local AppKit harness exercised Settings, mixed batches, the Safari error, and asynchronous process launch with test executables.
- On macOS 26.7 the redesign passed the same three checks. A local probe simulated workspace flags and verified system tint, explicit overrides, live accessibility updates, and panel reuse. The hidden `--settings-snapshot <path>` command exported 460 × 560 pt Settings content for visual checks.
- Revisit when: A supported browser changes its command-line interface, or macOS provides an argument-aware equivalent for opening URLs in private windows.

## Picker motion and session caching

- Status: accepted.
- Context: The user requested spring motion inspired by Pulse and lower presentation latency.
- Current state: One panel and sheet are retained for the process. Rows rebuild when browser URLs or names change. Icons are cached by bundle URL. Discovery runs asynchronously on the first open and after Retry, and its result is cached for the session. Queue delivery waits for the reusable panel to finish dismissing.
- Reasoning: Reuse removes discovery and allocation work from warm opens. Core Animation holds the compensated cursor-facing pivot in the presentation layer because AppKit can reset the backing layer's anchor. Window opacity controls when dismissal completes. Reduce Motion applies transition endpoints synchronously.
- Evidence/source: User request dated 2026-11-22 and the implementation in [Sources/main.swift](../Sources/main.swift). The hidden `--bench-present` runs 20 presentations and measures URL delivery to order-in.
- Verification: `make`, `./smoke.sh`, and `./verify/verify.sh` passed. An AppKit harness checked the spring pivots, first-key input, row and icon reuse, queued links through Retry, and synchronous Reduce Motion transitions.

## Background lifecycle and default browser settings

- Status: accepted. Supersedes the original menu bar item and the deferred registration alert.
- Context: The user requested a Dock-free and menu-bar-free Picky on 2026-11-22.
- Current state: `LSUIElement=1` and `.accessory` apply throughout the process. AppKit's untitled-window request and reopen callback show Settings. URL delivery opens the picker and hides any open Settings window. The app menu supplies Settings and Quit keyboard shortcuts when active.
- Reasoning: AppKit delivers plain opens and URL opens through separate callbacks, so no launch timer is needed. Settings shows the current `http` and `https` handlers, owns the serialized registration, and reports completion errors inline without interrupting the picker.
- Evidence/source: [Sources/main.swift](../Sources/main.swift) and [verify/verify.sh](../verify/verify.sh). Verification checks the workspace app's Launch Services process type and live Accessibility trees with Settings and the picker visible.
- Verification: `make`, `./smoke.sh`, and `./verify/verify.sh` passed on macOS 26.7. `lsappinfo` reported `ApplicationType=UIElement`. Accessibility reported zero status items and zero Picky Dock tiles with either window visible. Plain launch, reopen, cold and warm URL delivery, Esc, ⌘, and ⌘Q passed.
