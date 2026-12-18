# Steam Accessible

An AppleScript applet that always runs Steam with `-cef-force-accessibility -gamepadui`. The README is the user-facing page; keep it to setup, a short explanation, and uninstalling.

## Source

- `src/main.applescript`: the applet. Opening it runs `steam-a11y.sh show`; a `steam://` link runs `steam-a11y.sh <link>`.
- `src/steam-a11y.sh`: does the work. Starts Steam with the focus guard, restarts Steam if it runs without the flags or without the focus guard loaded (checked with `lsof`), watches for two minutes after a launch for Steam relaunching itself through Launch Services without the guard (it does after installing an update at startup) and restarts it once, reclaims the `steam://` handler after Steam takes it back on every start, routes Steam's game shortcuts in `~/Applications` through the app, and has an `uninstall` command. Logs to `~/Library/Logs/steam-a11y.log`.
- `src/focus-guard.m`: a library `steam-a11y.sh` loads into Steam with `DYLD_INSERT_LIBRARIES`. It blocks Steam's own requests to become the active app unless a Steam process is already in front or the user just clicked or typed into it, follows Steam into the helper processes it starts from its bundle, and keeps itself out of everything else, games included. Logs what it blocks to the same log. NotProton (a Steam add-on) loads through `DYLD_INSERT_LIBRARIES` in Steam.app's `LSEnvironment`, which `open --env` would replace, so `steam-a11y.sh` prepends that value; when NotProton is loaded the guard leaves passing the list on to NotProton's own spawn hooks, since the two sets of hooks otherwise drop NotProton. Steam still comes forward once at launch; that activation happens inside AppKit's launch path, not through a hookable call.
- `src/set-url-handler.swift`: makes an app the default for a URL scheme.
- `src/Info.plist`: claims the `steam` scheme and hides the Dock icon. `__VERSION__` is filled from `VERSION`.
- `src/entitlements.plist`: lets the hardened app send Steam the quit Apple Event.

## Building

- `./build.sh` builds `build/Steam Accessible.app`, signed with Developer ID and the hardened runtime. `SIGN_IDENTITY=- ./build.sh` signs ad hoc.
- `./build.sh --install` also replaces `/Applications/Steam Accessible.app`.
- `./build.sh --release` also notarizes, staples, and writes `dist/Steam-Accessible-<version>.zip`, using the notarytool keychain profile `notary` (or `NOTARY_PROFILE`).
