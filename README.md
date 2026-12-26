# NotchPeek

NotchPeek is a small Mac app that sits at the top center of your screen, around the notch, and shows what your Claude Code and Codex sessions are doing. It is for people who run several of these sessions at once and want to see which ones are busy, which may be waiting, and how much of the usage limit is gone.

- The bar shows an estimated active-session count and the 5 hour and 7 day usage for each tool. Recent Codex transcripts without a matching process appear as idle.
- Hovering opens a list of sessions with their folder, status and a short preview of the latest message.
- The bar glows orange when a session looks like it is waiting for you. This is a guess from words in the transcript, so it can be wrong.
- Each session has a button that brings its terminal app to the front. It raises the app, not the exact window or tab.

It only watches. It never types into a terminal or answers a prompt, it has no network code, and it asks for no macOS privacy permissions.

## What you need

- An Apple Silicon Mac with macOS 15 or later.
- Apple's Command Line Tools (`xcode-select --install`) or Xcode. They include the Swift compiler and `python3`.

The build and the tests were checked on macOS 27.0.1 (Command Line Tools) and macOS 26.7.3 (Xcode). macOS 15 is the version the app is built for, but it has not been tried there. The app was launched and seen to read sessions and Codex usage. Hovering, the orange glow, the panel buttons and the terminal button have not been tried by hand.

The app is not signed with an Apple Developer ID and is not notarized. The build script signs it only for your own Mac (an ad hoc signature), so build it yourself instead of passing the built app around.

## Install

```bash
git clone https://github.com/blizzardbase/notchpeek-app.git
cd notchpeek-app
./scripts/build_app.sh
mkdir -p ~/Applications
cp -R build/NotchPeek.app ~/Applications/
open ~/Applications/NotchPeek.app
```

There is no Dock or menu bar icon. Look at the top center of the screen, just below the camera housing on notched displays, and move the pointer over the bar. You can also open `NotchPeek.xcodeproj` in Xcode and run the `NotchPeek` scheme.

## Claude Code usage

Codex usage appears on its own. Claude Code only hands its usage numbers to a status line command, so to see them you click **Enable Claude usage** in the panel. That does three things:

1. Saves a one-time backup of `~/.claude/settings.json` at `~/.claude/settings.json.notchpeek-backup`. Later installations keep that first backup.
2. Copies a small helper script to `~/Library/Application Support/NotchPeek/`.
3. Saves your current `statusLine` for restoration and sets `settings.json` to run the helper. If you already had a status line command, the helper passes Claude Code's JSON input to it through a non-login `/bin/sh` and shows its output. The helper keeps any existing `refreshInterval`. With no interval set, Claude Code runs it on its [usual status line events](https://code.claude.com/docs/en/statusline#when-the-status-line-updates). Any network requests or other side effects of your existing command still happen when it runs.

The app rewrites `settings.json` with its keys sorted. If that file is a symlink, it becomes a regular file.

Start a new Claude Code session afterwards. The numbers appear after its first reply, and some plans do not report them. Each usage window shows as unavailable once its reported reset time passes, until Claude Code sends fresh data.

## What it reads and writes

It reads the process list, the working folder of each Claude Code or Codex process, and the session files under `~/.claude` and `~/.codex`. In `~/Library/Application Support/NotchPeek/`, the Claude usage capture stores session IDs, working directories, model display names, and context and rate-limit usage when available. The app log records scan times, counts, and usage percentages and restarts after 1 MB.

## Remove

1. If you enabled Claude usage, open the panel and click **Disable**. Confirm your previous status line works in Claude Code before deleting the backup or the app's support files. If restoration fails, keep those files while you check `~/.claude/settings.json` and the backup.
2. Click **Quit** in the panel.
3. Delete the app and its files:

```bash
rm -rf ~/Applications/NotchPeek.app
rm -rf ~/Library/Application\ Support/NotchPeek
rm -f ~/.claude/settings.json.notchpeek-backup
```

## Tests

```bash
./scripts/test.sh
```

The tests run in a temporary home folder. They cover installing, updating and removing the status line helper, recovery when Claude settings cannot be read, usage for both tools, and session detection. Both overlay states were rendered off screen with a simulated notch safe area. A physical notched display has yet to be tested.

## Credits

The notch panel and one ID check follow [notchcode](https://github.com/billxby/notchcode), which takes its panel from [DynamicNotchKit](https://github.com/MrKai77/DynamicNotchKit). Both are MIT licensed; see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

NotchPeek is not made or endorsed by Anthropic or OpenAI.

## License

[MIT](LICENSE). Parts by other people keep their own licences, listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
