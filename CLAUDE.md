# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

gdsync syncs **one** Google Drive folder with a local folder on Linux. It has three parts that share the same state files: a Bash CLI/sync engine (`gdsync`), a GTK4/libadwaita desktop app (`gdsync_app/`), and packaging/release tooling. User-facing text (UI, CLI, docs) is in Spanish.

## Commands

CI (`.github/workflows/release.yml`) runs lint and tests before anything is released:

```bash
bash -n gdsync gdsync-desktop packaging/*.sh
shellcheck -S error gdsync gdsync-desktop packaging/*.sh
python3 -m py_compile gdsync_app/*.py
python3 -m unittest discover -s tests -v                                 # all tests (no GTK needed)
python3 -m unittest tests.test_hardening.TestUpdater.test_apply_refuses_downgrade   # single test
```

`tests/test_hardening.py` redirects HOME/XDG dirs to a temp dir and puts a fake `systemctl` on PATH. It tests Bash functions by extracting them from `gdsync` with `sed -n '/^name()/,/^}/p'`, so keep each Bash function's closing `}` at column 0. Tests must never reach the real systemd user manager or the user's config.

Run from source:

```bash
./gdsync-desktop              # desktop app (same as ./gdsync ui); --background = tray only
./gdsync <cmd>                # CLI: setup|sync|dry-run|resync|status|logs|enable|disable|version
```

Build packages (output goes to `dist/`):

```bash
bash packaging/build-deb.sh
bash packaging/build-appimage.sh      # downloads appimagetool into build/ if missing
bash packaging/build-arch.sh          # pacman package; needs bsdtar + zstd (no makepkg, so CI can build it)
bash packaging/make-update-json.sh    # needs all three artifacts; writes update.json + SHA256SUMS
```

To try the app without touching the real config, point it at temporary dirs:
`XDG_CONFIG_HOME=/tmp/x/config XDG_STATE_HOME=/tmp/x/state RCLONE_CONFIG=~/.config/rclone/rclone.conf ./gdsync-desktop`

The app is a single instance (`io.github.gdsync`). Quit a running copy from the tray menu before launching a new one, or the launch only re-activates the old process.

## Architecture

**The sync engine is the Bash script `gdsync`, not the Python app.** It wraps `rclone bisync` and writes the systemd user units (`gdsync.service` is a oneshot, `gdsync.timer` repeats it). Periodic sync therefore keeps running when the app is closed. The Python app is a front-end: it shells out to `gdsync` and `rclone`, and it reads the state the script writes.

Shared state, read and written by both sides:
- `~/.config/gdsync/config`: `KEY=value` lines written with bash `printf %q`. Bash `source`s it; Python parses it with `shlex` (`core.read_config/write_config`). The keys are `REMOTE_NAME`, `REMOTE_PATH`, `LOCAL_PATH`, `INTERVAL`, `PROXY`. Every writer must keep `PROXY` (bash `save_config`, `core.save_config`).
- `~/.config/gdsync/filters.txt`: rclone filter rules.
- `~/.local/state/gdsync/bisync/`: rclone bisync workdir. If no `*.lst` file exists, the next sync runs `--resync`. Changing the folder pair or the filters **deletes this dir** on purpose (`core.reset_bisync_state`), because bisync requires a resync after either change.
- `~/.local/state/gdsync/sync.log`: rclone log. The app reads it to show live activity (`core.LogFollower`) and to find the last result, by looking for the `Bisync successful` / `Bisync aborted` lines.
- `~/.local/state/gdsync/update.json`: the cached update manifest. The CLI and the app share it.

`gdsync_app/` modules:
- `core.py`: all logic that has no UI. It handles config, rclone calls, systemd queries (`systemctl --user show`), the `Status` dataclass with its `state` property (`ok|syncing|error|paused|setup`), and `Job`, which runs a subprocess in a background thread with callbacks. "Sync now" runs `systemctl --user start gdsync.service` when the unit exists, so it never overlaps a timer run.
- `tray.py`: a hand-written StatusNotifierItem + `com.canonical.dbusmenu` server over Gio D-Bus. GTK4 has no tray API, and AppIndicator libraries are GTK3-only. Menu item ids are 1-based list indices. Call `set_menu()` to rebuild the menu; it bumps the layout revision.
- `window.py`: the Adw window with four ViewStack pages (status, folder, activity, settings). `bg(fn, done, err)` runs blocking work in a thread and returns the result on the GTK thread through `GLib.idle_add`. Never call rclone or systemctl on the GTK thread.
- `main.py`: the `Adw.Application`. It uses `hold()` so the app stays alive in the tray, polls status every 4 s, owns the current `Job`, and wires the tray, notifications, autostart and updates together. Closing the window only hides it.
- `updater.py`: update checks and self-update.
- `conflicts.py`: no UI. Scans the local folder for bisync conflict copies (`name.conflictN.ext`, made by `--conflict-loser num --suffix-keep-extension`) and for duplicate siblings (`x`, `x (1)`, `x (1) (1)`, or names with `:?*"<>|` / trailing spaces that Drive for Windows/macOS rewrites, which makes the copies multiply every round). Resolves them on the local side only (trash, rename, merge folders); the next sync carries the change to Drive. Every path goes through `ensure_inside` (must be under `LOCAL_PATH`, never the root itself). `drive_url` gets the Drive web link by listing the parent folder with rclone.
- Automatic cleanup (setting `auto_clean` in `desktop.json`, default on): after each scan the app runs `conflicts.auto_clean`, which keeps the newest version, trashes the rest and syncs again. Anything in use (editor lock file or modified < 5 min ago) is skipped and left for the dialog.
- `resolver.py`: the Adw.Dialog for `conflicts.py` (side-by-side preview, text diff, open in Drive). The app rescans after each successful sync and refuses actions while a sync is running.

**Files in use:** `cmd_sync` calls `postpone_if_busy` first. If `busy_files` finds an editor lock (`.~lock.x#`, `~$x`, `.x.swp`, `.#x`; locks older than 12 h are ignored), a file open for writing (`/proc/*/fdinfo`) or one modified in the last `BUSY_AGE` s, the whole run is skipped and a `Sync pospuesto: archivo en uso:` line goes to the log, for at most `POSTPONE_MAX` (1 h). Per-file `--exclude` is not an option: the excluded file drops out of the bisync listings and the next run reports it as a conflict. `$STATE_DIR/force-once` (the app's "Sincronizar ya") skips the wait once.

**Proxy (`PROXY` key, Ajustes › Conexión, `gdsync proxy URL|off|test`):** `scheme://[user[:pass]@]host:port` with http, https, socks4, socks4a, socks5, socks5h; `valid_proxy` (bash) and `core.check_proxy` must accept the same set. It is exported as `HTTPS_PROXY`/`HTTP_PROXY` for rclone and curl (Go speaks http(s)/socks5; socks5h is sent as socks5, Go already resolves DNS remotely). Go has no SOCKS4, so socks4/4a go through a local HTTP CONNECT bridge (`socks4_bridge_py`, run as `gdsync proxy-bridge` by the app or in the background by `use_proxy`), bound to 127.0.0.1 and exiting when its parent dies. The app applies the proxy in `core.apply_proxy` (called from `get_status`); `os.environ` is set too, except for socks5, so the updater's urllib also uses it. Network errors in `diagnose` offer the `proxy` action.

**Google login (`add-remote`/`reauth` jobs, `gdsync auth`):** both run `rclone config reconnect` with the user's own OAuth client in `RCLONE_DRIVE_CLIENT_ID/SECRET`. They are saved to the remote only after the login succeeds (`core.finish_login`), so a failed login never breaks a working account. A failed login leaves a remote without token: `list_remotes` reports it as `connected: False` and it doesn't count as an account. `check_client` (Python) and `valid_client` (bash) must accept the same values. `diagnose_login` explains failures; rclone listens on port 53682, so an orphan login blocks the next one.

**Same-name duplicates in Drive:** Drive allows several files with one name; rclone ignores them (`Duplicate object found`) and Drive for Windows/macOS downloads them as `x (1)`, `x (2)`… which come back every round. After a successful sync whose log shows that notice, `dedupe_remote` runs `rclone dedupe --dedupe-mode newest` (extras go to the Drive trash; same-name folders are merged).

**Paths come from the file's own location.** `core.PROJECT_DIR` is the parent of the package, which holds `gdsync`, `VERSION` and `data/icons`. The same code runs from three layouts: a source checkout, the `.deb` (`/usr/lib/gdsync/`, with symlinks in `/usr/bin`), and the AppImage (`$APPDIR/usr/lib/gdsync/`). `updater.install_kind()` tells them apart by checking `$APPIMAGE` and the `/usr/lib/gdsync` prefix; the pacman package shares the `.deb` layout plus a `PACKAGE` marker file. The launchers `cd` into the lib dir before `python3 -m gdsync_app`, because `-m` puts the current directory first on `sys.path`.

**AppImage caveat:** the mount path is temporary. So `gdsync enable` copies the CLI to `~/.local/share/gdsync/cli/` when it runs inside an AppImage, and the systemd unit's `ExecStart` points at that copy. The app re-runs `gdsync enable` at startup whenever the timer is enabled, so the units follow the installed version after an update.

## Versioning, releases and mandatory updates

- `VERSION` is the single source of truth for the version. The Python package reads it at import time and the CLI reads it next to the script. Don't hardcode versions anywhere else.
- Every push to `main` runs CI. If the tag `v$(cat VERSION)` does not exist yet, CI builds the .deb, the AppImage and the Arch package, generates `update.json` and `SHA256SUMS`, test-installs the .deb, and runs `gh release create`. **Bumping `VERSION` is what publishes a release.**
- `release.json` sets `min_supported` and `advisory`. Clients below `min_supported` are blocked:
  - The app shows a dialog that cannot be closed and refuses to start sync jobs.
  - The CLI's `security_gate` (called from `sync` and `resync`) exits with an error. It checks the network at most every 6 h and falls back to the cache when offline.
  - For a security fix, set `min_supported` to the new `VERSION`. `make-update-json.sh` fails if `min_supported` is greater than `VERSION`.
- The repo is `Dotngnix/gdsync` (the account used to be `CamiloFerreira`; GitHub redirects). The updater only accepts asset URLs under `https://github.com/Dotngnix/gdsync/releases/download/` or the legacy `CamiloFerreira` prefix; `make-update-json.sh` keeps announcing the legacy prefix because clients < 1.5.0 accept only that one. Every asset must match its SHA-256 before it is installed. The AppImage replaces itself atomically; the .deb is installed with `pkexec apt-get install`, the Arch package with `pkexec pacman -U`. After an update, the app relaunches through a detached `sh -c "sleep 1.5; exec …"` so the single-instance lock is free.

## Security invariants (covered by tests — keep them)

- The CLI **never `source`s the config**. `load_config` parses it with Python `shlex` and accepts only the known keys. `save_config` (bash `squote`) and `core.write_config` (`shlex.quote`) must stay format-compatible.
- `check_local_path` (bash) and `core.check_local_path` (Python) implement the same rule. The local folder must be inside HOME, or under `/media`, `/mnt` or `/run/media`. It can never be HOME itself, and never a config or credentials dir (`.ssh`, `.gnupg`, `.config`, `.local`, …). Symlinks are resolved before the check. If you change one implementation, change the other too.
- Everything written into systemd units goes through `validate_config` and `sd_escape`. `%` and `$` are systemd specifiers.
- Config and filters are written atomically with mode 0600; the CLI runs with `umask 077`.
- `gdsync install-rclone` pins the version from `version.txt` and verifies the zip against rclone's `SHA256SUMS`.
- The updater refuses downgrades. An asset URL must sit under this repo's `releases/download/v<announced version>/`, and its SHA-256 must match. Cached and remote `update.json` files are validated before use.
- CI: the default token permission is read-only, actions are pinned by commit SHA, and appimagetool is pinned to a version with its SHA-256 (`packaging/build-appimage.sh`). When you bump either one, update the hash as well.

## Conventions

- Never pass rclone config secrets to the UI; `list_remotes` returns only the name, the type and two booleans (`connected`, `own_client`).
- rclone lives in `~/.local/bin` (installed by `gdsync install-rclone`, minimum `RCLONE_MIN=1.66.0`). Distro packages are too old for the bisync flags we use. `core.ENV` prepends `~/.local/bin` to `PATH` for every subprocess.
- Adw rows treat titles and subtitles as markup, so wrap dynamic text in `GLib.markup_escape_text`.
- Target platform is GTK 4.14 and libadwaita 1.5 (Ubuntu 24.04). Don't use APIs newer than these.
