# kfiducia/AeroSpace fork

Kyle's fork of [AeroSpace](https://github.com/nikitabobko/AeroSpace). It adds
**drag-and-drop split**: drag a tiled window over another one and a preview shows where it will land.
Drop near either end of the target's long side to split it in half across its short side; drop in
the middle 20% to swap the two windows (dashed outline + ⇄ on both). The layout changes only on
mouse up. Config key: `experimental-drag-and-drop-split` (on by default in this fork).

It's the AeroSpace that runs on **studio**, installed by nix-config. Other Macs run the official cask.

## Branches

| Branch | Base | Use |
|---|---|---|
| `kf-stable` | `v0.21.3-Beta` release | **The daily driver.** What studio runs. This file lives here. |
| `drag-drop-split` | upstream `main` | The feature as an upstream contribution. Not for daily use. Its build scripts need `swiftly` (nix-config installs it on fork hosts; once per Mac: `swiftly init --no-modify-profile --assume-yes --skip-install`, then `swiftly install` in the checkout). |
| `kf-daily` | upstream `main` | Retired: unreleased upstream code crashed at startup (2026-12-10). |

Why not upstream `main` for daily use: it's far past the last release, and its unreleased
workspace/monitor rewrite crashed on studio (`Workspace.workspaceMonitorInfo` `orDie` in
`layoutWorkspaces`). Base the daily driver on a **release tag**.

## How it's installed (nix-config)

Xcode can't run inside a nix build, so the app is built and signed **outside** nix and nix pins the
result:

- `home/aerospace.nix` in nix-config pins a GitHub release of this repo by `version` + `hash`
  (`aerospaceFork`). On the hosts in `useAerospaceFork` (studio) it copies the app to
  `~/Applications/AeroSpace.app` and links the CLI at `~/.local/bin/aerospace`. It never restarts
  AeroSpace; the new build is used from the next restart.
- `modules/homebrew.nix` skips the `nikitabobko/tap/aerospace` cask on those hosts (both copies
  share the bundle id `bobko.aerospace`, so the cask would win Spotlight/Dock/`open -a`).
- The helper scripts, Hammerspoon (`init.lua`, `layout_memory.lua`) and `chrome-here` all try
  `~/.local/bin/aerospace` before the Homebrew paths.

The app is signed with Kyle's **Apple Development** identity, so macOS keeps the Accessibility
permission across releases. (Signing ad hoc would lose it on every rebuild.)

## How to update

### Pick up a change to the fork

1. Work in `~/github/AeroSpace.worktrees/kf-stable` (branch `kf-stable`). Run the tests:
   `swift test --filter DragDropSplitTest` (or plain `swift test`; 0.21.3's `swift-test.sh` hides
   the counts, so look for `Executed N tests`).
2. Commit (signed) and push.
3. `./install-kf.sh --release` builds the app + universal CLI, checks signatures/architectures/git
   hash, tags the commit (`kf-v<version>`, signed), publishes a GitHub release and prints:
   ```
   version = "0.21.3-kf.<hash>";
   hash = "sha256-…";
   ```
4. In nix-config, paste those two lines into `aerospaceFork` in `home/aerospace.nix`. Check
   `nix build ~/github/nix-config#darwinConfigurations.studio.system --no-link`, commit and push
   to `main` (it auto-deploys within the hour, or `sudo darwin-rebuild switch --flake ~/github/nix-config#studio`).
5. Switch to it: `./install-kf.sh --restart-only`. It saves which workspace each window is on,
   quits AeroSpace, opens `~/Applications/AeroSpace.app` by path and puts the windows back
   (workspaces only; tile splits/sizes inside a workspace aren't restored).

### Pick up a new upstream release

1. `git fetch upstream --tags`, then rebase or re-port the drag-and-drop commits onto the new
   release tag (new branch, e.g. `kf-stable-0.22`). The feature lives in
   `Sources/AppBundle/mouse/dragDropSplit.swift` plus small hooks in `moveWithMouse.swift`,
   `GlobalObserver.swift` and the config key in `Config.swift`/`parseConfig.swift`. Internal APIs
   change between releases (`Point` vs `CGPoint`, window-id types, test framework); fix and test.
2. `install-kf.sh` follows the release's own `build-release.sh`; check it still matches.
3. Then steps 2–5 above.

### Quick local loop (no release, no nix)

`./install-kf.sh` builds and installs into `~/Applications` without touching the running AeroSpace;
`./install-kf.sh --restart` also switches to it. A build installed this way isn't overwritten by
nix: the nix activation only replaces copies it installed itself
(`~/.local/state/aerospace/fork-version`). Release and re-pin to return to the nix-managed build.

## Go back to the official AeroSpace

In nix-config, remove the host from `useAerospaceFork` (`home/aerospace.nix`) and from
`wantsAerospaceCask` (`modules/homebrew.nix`), deploy, then quit AeroSpace and open
`/Applications/AeroSpace.app`. Re-grant Accessibility to it (different signature).

## Gotchas

- **A new signature needs a fresh Accessibility grant.** AeroSpace waits for it before starting its
  server, so everything (CLI, Hammerspoon bar, helper scripts) gets "connection refused" until
  it's on: System Settings → Privacy & Security → Accessibility.
- **Every restart loses the layout.** AeroSpace keeps window→workspace placement only in memory.
  Use `--restart-only`/`--restart`, which save and restore it.
- **Debug builds use a different socket** (`/tmp/bobko.aerospace.debug-$USER.sock`), so the
  helper scripts can't reach them unless `AEROSPACE_BIN` points at the debug CLI.
- **Release zips must not contain `._*` files.** nix's unzip writes them into the bundle and breaks
  the code signature. `install-kf.sh` zips with `ditto --norsrc --noextattr` and refuses otherwise.
