# AGENT.md

How to install Mac Agency. If a user asks you to install it, follow these steps from the repository root.
For what the app does, see [README.md](README.md).

## Requirements

- macOS with the system Python (`/usr/bin/python3`, 3.9 or later). No third-party packages.
- Xcode Command Line Tools (`swiftc`, `codesign`, `iconutil`). If missing, ask the user to run `xcode-select --install`.
- At least one supported agent: Claude Code, Codex CLI, GitHub Copilot CLI or Antigravity CLI.

## Steps

1. **Confirm the location.** The installed hooks and app point to this repository's `bin/` and `app/` by absolute path.
   If the repository is moved or deleted, Mac Agency stops working. Confirm with the user that the repository will stay here
   (if it is moved later, run the install again).

2. **Build and test.** Keep this order: the notifier reuses the menu bar app's icon.
   ```sh
   ./app/build.sh
   ./notifier/build.sh
   /usr/bin/python3 -m unittest
   ```
   If a build or a test fails, stop and report it to the user.

3. **Install the agent hooks.** Show the user the dry run first, then install. By default every installed agent is set up;
   `--agent` limits it to one.
   ```sh
   python3 install.py install --dry-run
   python3 install.py install [--agent claude|codex|copilot|antigravity]
   ```
   - Each changed config file is backed up as `<file>.<timestamp>.bak`.
   - If Claude Code already has claudebar hooks, the install is refused (notifications would show twice).
     Ask the user; to replace them, add `--replace-claudebar`.
   - If an agent's version is outside the supported range, the install is refused. Do not work around it; tell the user.

4. **Install the menu bar app.** Copies it to `~/Applications`, registers it to start at login, and starts it now.
   ```sh
   python3 install.py app install
   ```

5. **Claude usage (optional).** Records Claude Code's rate limits through its status line so the menu can show them.
   It is refused if another status line is already set; ask the user in that case.
   ```sh
   python3 install.py statusline install
   ```

6. **Check.** Run `python3 install.py doctor` and summarize the result for the user.

7. **Tell the user:**
   - When the first notification appears, allow notifications for **AgentNotifier**.
   - In System Settings → Notifications → AgentNotifier, set the style to **Alerts**, or notifications disappear after 5 seconds.
   - Restart agent sessions that are already running so they pick up the hooks.
   - To reopen the app after quitting it, open **MacAgency** from Spotlight, Launchpad or `~/Applications`.

## Update

After pulling a new version, rebuild and reinstall:
```sh
./app/build.sh            # also restarts the menu bar app if it is installed
./notifier/build.sh
python3 install.py install [--agent ...]
```

## Uninstall

```sh
python3 install.py uninstall [--agent claude|codex|copilot|antigravity]   # agent hooks
python3 install.py app uninstall                                          # menu bar app and login item
python3 install.py statusline uninstall                                   # Claude usage status line
```

Each command accepts `--dry-run`.

Mac Agency never reads or writes the macOS keychain and makes no network requests.
