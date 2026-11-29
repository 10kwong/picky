# Picky

A free, minimal macOS browser picker with no menu bar item or Dock icon. Picky is a single Swift program with no third-party dependencies, trial, licence check, networking, or telemetry. Building it requires macOS 12 or later and Apple's command-line developer tools. The build targets the current Mac's architecture.

Built here: `Sources/main.swift`, `Info.plist`, `Makefile`, executable `smoke.sh`, and `build/Picky.app`. [DESIGN.md](DESIGN.md) explains the five implementation decisions; [project memory](docs/PROJECT_MEMORY.md) records the scope.

Build and run from this directory:

```sh
make
open build/Picky.app
```

Launching Picky from Finder, Spotlight, or `make run` opens Settings. Press **⌘,** while Picky is active to open Settings, or **⌘Q** to quit. The **Default Browser** section shows the current `http` and `https` handlers (a green **Default browser** badge when Picky handles both, or the current handler name(s) and **Set as Default Browser**). Click **Set as Default Browser** to route ordinary web links through Picky. macOS may request confirmation, and Settings displays any reported errors inline.

**Private windows.** Hold **⌘** while the picker is open to open the next choice in a private window. The header shows a lock **Private** capsule, the footer reads **⌘ Private · ↵ Open · ⌘C Copy**, and the number keycaps turn accent-colored. Releasing ⌘ turns it off. Click, **Return**, or **1–9** with ⌘ held all open privately. Chrome, Brave, Chromium, Vivaldi, Arc, Orion, Edge, Opera, Firefox, Zen, LibreWolf, Waterfox, Floorp, Mullvad Browser, and Tor Browser get their private-window switch. Safari has no switch, so Picky runs a short AppleScript through `/usr/bin/osascript`: it activates Safari, clicks File → New Private Window (matching localized English, Chinese, Japanese, French, German, and Spanish menu titles) through System Events, then sets the new window's URL (passed as a script argument, never spliced into the script). This needs **Accessibility** permission for Picky (System Settings → Privacy & Security → Accessibility), and macOS asks once to let Picky control Safari and System Events. If the script fails, the picker comes back with "Safari needs Accessibility permission for private windows — choose another browser." Picky is ad-hoc signed, so macOS may ask again after each rebuild.

Opening a link shows only the picker, a 340 pt translucent Command Sheet next to the pointer that flips at screen edges. A read-only host/path header and batch count sit above browser rows with icons, optional profile badges, number badges, and one shared keyboard/hover selection; longer lists scroll. Press **1–9** to open directly, use **↑/↓**, **Tab/⇧Tab**, or **⌃N/J/P/K** to select, and **Return/Enter/Space** to open; hold **⌥** while pressing **1–9**, **Return**, or clicking to open the link and immediately save a host routing rule ("Always open host"); **⌘C** copies the cleaned link(s) to the clipboard and closes the picker; **⌘V** (in the picker), **⌘⇧V** (in the app menu), **Open clipboard** (in Settings), or macOS right-click **Services → Open with Picky** opens valid `http`/`https` URLs from the clipboard or selection; **Home/End** or **⌘↑/⌘↓** jump to the ends, while **Esc**, **⌘.**, **⌘W**, or switching away cancels. Launch starts immediately alongside a short dismiss animation; failures restore the same links with an inline error, and motion respects Reduce Motion. Links received while the sheet is open share the next choice; links arriving during launch wait for another choice.

Browser discovery scans `/Applications`, `/System/Applications`, and `~/Applications`, including subfolders, and accepts bundles declaring `http` or `https` with the `Viewer` role or no explicit role (as in Safari, Chrome, and Edge), plus HTML document support (`public.html`, the `html` extension, or `text/html` MIME type). Developer tools and non-browser editors are automatically placed at the bottom and disabled by default (while still toggleable in Settings). Chromium (`Local State`) and Firefox-family (`profiles.ini`) browser profiles are automatically discovered when multiple or custom-named profiles exist, and cached in `UserDefaults` so cold opens stay fast while background reconciliation checks for updates.

## Settings: browsers, links, and rules

Settings lists the discovered browsers and profiles with live `1–9` shortcut keycaps and on/off switches; drag to reorder (default order: Safari, Edge, Brave, Chrome, Opera, then the rest by name), click **Reset order** to restore the default order, **Rescan** to re-scan installed browsers and profiles immediately, or **Open clipboard** to route copied URLs.

**Links** cleans every arriving link once, before rules and the picker, so the header shows and the browser receives the cleaned URL. Only `http`/`https` links are changed:

- **Unwrap redirect links** (on by default) locally extracts destination URLs (zero network calls, up to 3 hops) from Outlook SafeLinks, Google `/url`, YouTube `/redirect`, Facebook/Instagram/Messenger, Slack, Reddit, Steam, and WeChat redirect wrappers.
- **Strip tracking parameters** (on by default) removes `utm_*`, `mtm_*`, `piwik_*`, `fbclid`, `gclid`, `gbraid`, `wbraid`, `msclkid`, `dclid`, `twclid`, `yclid`, `igshid`, `mc_cid`, `mc_eid`, `_hsenc`, `_hsmi`, `mkt_tok`, `vero_id`, `vero_conv`, `s_cid`, `ef_id`, `_trksid`, `s_kwcid`, `pk_campaign`, `pk_kwd`, `_ga`, `_gl`, `ttclid`, `li_fat_id`, `oly_enc_id`, `oly_anon_id`, `rb_clickid`, `wickedid`, `spm`, and `scm` from the query (names compared case-insensitively). The path, fragment, and other parameters are kept byte-for-byte as they are.
- **Force HTTPS** (off by default) rewrites `http://` to `https://`. Sites or local servers without HTTPS will then fail to load.

**Rules…** opens the Rules window. A rule sends links straight to a browser or browser profile, skipping the picker. Each rule matches the link's host, either by **host suffix** (`example.com` matches `example.com` and `docs.example.com`, not `notexample.com`; pasted URLs or `*.example.com` inputs normalize automatically) or by a **regex** that must match the whole host (case-insensitive; invalid patterns are rejected inline). It can optionally match a **source app** bundle id (for example `com.apple.Terminal`; blank means any app)—use the **Apps** menu next to the source field to select **Any app** or a running app, or enter a bundle id directly. Each rule row displays its target browser's icon, supports in-place editing (click the pencil icon or double-click a row), drag reordering, toggling, and deletion. A live **Test a URL** bar at the top cleans the input and highlights the winning rule row. Hold **⌘** while clicking a link to ignore rules and get the picker. If a rule's browser is missing or fails to open, the link falls back to the picker.

Settings are stored in the `com.wainei.picky` defaults domain: `browserOrder`, `disabledBrowsers`, `explicitlyEnabledBrowsers`, `cachedBrowsers`, `unwrapRedirects`, `stripTracking`, `forceHTTPS`, and `rules` (JSON).

Check a transform or a rule without opening anything (both use the saved settings):

```sh
build/Picky.app/Contents/MacOS/Picky --transform-test 'https://example.com/?utm_source=x&id=7#top'
build/Picky.app/Contents/MacOS/Picky --rules-test 'https://docs.example.com/' com.apple.Terminal   # or - for any app
```

`--transform-test` prints the cleaned URL. `--rules-test` prints the browser a rule would open, or `picker`.

Check private-window handling without opening anything:

```sh
build/Picky.app/Contents/MacOS/Picky --private-test com.apple.Safari     # osascript and its arguments
build/Picky.app/Contents/MacOS/Picky --private-test com.google.Chrome    # executable and switch
build/Picky.app/Contents/MacOS/Picky --private-flag-test                 # live ⌘ state on a real picker
```

`--private-test` prints one `executable` line and one `arg` line per argument, or `unsupported`. `--private-flag-test` presents a picker, posts ⌘ down and up `flagsChanged` events to it, and checks the capsule, footer hint, keycaps, and an unchanged panel frame.

Print discovered browsers as `name<TAB>bundle id` without launching the picker:

```sh
build/Picky.app/Contents/MacOS/Picky --list-browsers
```

Try the picker without changing your default or fetching a page:

```sh
open -a "$PWD/build/Picky.app" 'about:blank'
```

Build, launch, verify the ad-hoc signature, check that the app is running and registered for `http`, and print the current `http` and `https` defaults:

```sh
./smoke.sh
```

The smoke check never changes the system default. It stops this directory's running copy before rebuilding, requires discovery to include Safari and Chrome and exclude ChatGPT and Picky, and leaves the rebuilt Picky running. It succeeds whether Picky or another app is the current handler, exits non-zero on failure, and ends with a one-line `PASS` or `FAIL` verdict. Its generated six-line Swift checker uses `LSCopyDefaultHandlerForURLScheme`; compiler deprecation warnings for this explicitly requested API are expected. All build files, temporary compiler files, and module caches are placed under `build/`. Launching and URL registration necessarily use macOS services. `make clean` removes generated files; quit Picky before cleaning or rebuilding a running copy.

Run `./verify/verify.sh` from an Accessibility-enabled terminal to check Settings, the picker, keyboard shortcuts, and the private-window hooks. It verifies Picky's `UIElement` process type with `lsappinfo` and queries the live Accessibility trees for the app's status items and Dock tiles.

Accepted limitations:

1. Rules match only the host and source app, not the path. Without a matching rule, each batch gets a picker when a browser is available. If discovery finds none, **Retry** scans again and **Cancel** discards the batch.
2. Profile discovery reads Chromium `Local State` and Firefox-family `profiles.ini` files for qualifying apps in `/Applications`, `/System/Applications`, and `~/Applications`.
3. No background clipboard polling; clipboard URLs are read only on explicit user action (**⌘V**, **⌘⇧V**, **Open clipboard**, or macOS **Services → Open with Picky**), and links are cleaned locally without network requests.

## Source layout

- `Sources/main.swift` — app bootstrap and the hidden `--list-browsers` / `--snapshot` (`--private`, `--always-open`, `--batch`) / `--settings-snapshot` / `--rules-snapshot` / `--transform-test` / `--rules-test` / `--private-test` / `--private-flag-test` / `--bench-present` test hooks
- `Sources/AppDelegate.swift` — URL intake, cached discovery, link cleaning and rule routing, presentation, registration, Services/clipboard intake
- `Sources/PickerUI.swift` — picker panel, profile-aware rows, command sheet, `⌘` Private & `⌥` Always-open modes, springs
- `Sources/Settings.swift` — cached browser preferences model and the SwiftUI settings window
- `Sources/Links.swift` — local redirect unwrapping, URL hygiene transform, `Rule` model, `RuleStore` and matching
- `Sources/Rules.swift` — SwiftUI Rules window with in-place editing and live URL match tester
- `Sources/Support.swift` — look constants, spring helper, display options, small view helpers
- `Sources/Browsers.swift` — `Browser` / `BrowserProfile` model, profile discovery, batch private launching, and Safari AppleScript

`make` compiles `Sources/*.swift`. The app icon is `Assets/AppIcon.icns` (source: `Assets/icon-1024.png`).
