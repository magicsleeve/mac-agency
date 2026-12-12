# AGENT.md

How to install Mac Agency. If a user asks you to install it, follow these steps from the repository root.
For what the app does, see [README.md](README.md).

Mac Agency is a single macOS app (`MacAgency.app`). Installing copies it to `~/Applications`, and the agent hooks,
the MCP server and the status line all point into that copy, so the repository can be moved or deleted afterwards.
If the user already has a `MacAgency-<version>.zip` from Releases, they can just open the app and click **Install**;
the steps below build the same app from source.

## Requirements

- macOS 13 or later, with any of Claude Code, Codex CLI, GitHub Copilot CLI, Antigravity CLI or Kiro CLI installed.
- To build from source: Command Line Tools for Xcode (`swift`). Check with `xcode-select -p`.
  If it fails, run `xcode-select --install`, ask the user to click **Install** in the dialog, and wait until it finishes.

## Steps

1. **Build and test:**
   ```sh
   ./core/test.sh        # Swift tests
   ./app/package.sh      # → dist/MacAgency.app and dist/MacAgency-<version>.zip
   ```

2. **Preview** and show the user what will change:
   ```sh
   dist/MacAgency.app/Contents/MacOS/macagency-cli install --dry-run
   ```
   Ask whether they want Claude Code usage shown in the menu (adds `--statusline`, which sets Claude Code's status line).

3. **Install:**
   ```sh
   dist/MacAgency.app/Contents/MacOS/macagency-cli setup [--statusline]
   ```
   It copies the app to `~/Applications`, installs the agent hooks, registers the `macagency` MCP server
   (lets the agent pin its own session; Claude Code, Codex and Copilot), starts the menu bar app at login,
   and runs a health check. Changed config files are backed up as `<file>.<timestamp>.bak`.
   It never overwrites something it doesn't own: if a step is refused (✗), stop and show the message to the user.

4. **Tell the user:**
   - Allow notifications for **MacAgency** when macOS asks.
   - In System Settings → Notifications → MacAgency, set the style to **Alerts**, or notifications disappear after 5 seconds.
   - Keep the menu bar app running: while it is quit, Mac Agency stays out of the way and agents ask in the terminal.
   - Restart agent sessions that are already running so they pick up the hooks.

## Update

After pulling a new version, run steps 1 and 3 again. The installed app is replaced and restarted.

## Uninstall

```sh
~/Applications/MacAgency.app/Contents/MacOS/macagency-cli remove
```

Or ⚙ Settings → **Uninstall MacAgency…** in the menu. It removes the hooks, the MCP server, the status line, the login item
and the app; settings and history in `~/Library/Application Support/macagency` are kept.

Mac Agency never reads or writes the macOS keychain. The only network request is the optional Copilot limit lookup through
the user's own `gh` (Settings → Usage).
