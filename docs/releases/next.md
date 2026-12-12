Changes since 0.0.5:

- **Notifications come from the menu bar app.** Mac Agency no longer runs a separate notifier app: allow notifications for **MacAgency** when macOS asks (System Settings → Notifications → MacAgency, style **Alerts**). The old AgentNotifier entry can be removed.
- **Quit the menu bar app to turn Mac Agency off.** While it is quit, hooks step aside right away and your agents ask in the terminal as usual. If the app quits while a request is waiting, the request goes back to the terminal immediately instead of waiting for the timeout.
- **Claude usage follows the session that just got a response.** With several Claude Code sessions open, the menu no longer jumps to an older value when an idle session redraws its status line. A window past its reset time shows as reset.
