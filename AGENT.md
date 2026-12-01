# AGENT.md

How to install Mac Agency. If a user asks you to install it, follow these steps from the repository root.
For what the app does, see [README.md](README.md).

## Requirements

- macOS, with any of Claude Code, Codex CLI, GitHub Copilot CLI or Antigravity CLI installed.
- Command Line Tools for Xcode (`swiftc`, and the system `/usr/bin/python3`). Check with `xcode-select -p`.
  If it fails, run `xcode-select --install`, ask the user to click **Install** in the dialog, and wait until it finishes.

## Steps

1. **Confirm the location.** The installed hooks and app point to this repository by absolute path.
   If the repository is moved or deleted, Mac Agency stops working. Confirm with the user that it will stay here.

2. **Preview** and show the user what will change:
   ```sh
   /usr/bin/python3 install.py setup --dry-run
   ```
   Ask whether they want Claude Code usage shown in the menu (adds `--statusline`, which sets Claude Code's status line).

3. **Install:**
   ```sh
   /usr/bin/python3 install.py setup [--statusline] [--agent claude|codex|copilot|antigravity]
   ```
   It builds the apps, runs the tests, installs the agent hooks, registers the `macagency` MCP server
   (lets the agent pin its own session; Claude Code, Codex and Copilot), installs the menu bar app to `~/Applications`
   (starts at login), and runs a health check. Changed config files are backed up as `<file>.<timestamp>.bak`.
   It never overwrites something it doesn't own: if a step is refused (✗), stop and show the message to the user.

4. **Tell the user:**
   - When the first notification appears, allow notifications for **AgentNotifier**.
   - In System Settings → Notifications → AgentNotifier, set the style to **Alerts**, or notifications disappear after 5 seconds.
   - Restart agent sessions that are already running so they pick up the hooks.

## Update

After pulling a new version, run step 3 again.

## Uninstall

```sh
/usr/bin/python3 install.py uninstall        # agent hooks and the MCP server
/usr/bin/python3 install.py app uninstall    # menu bar app and login item
/usr/bin/python3 install.py statusline uninstall
```

Each command accepts `--dry-run`. Mac Agency never reads or writes the macOS keychain and makes no network requests.
