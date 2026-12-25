<p align="center"><img src="docs/images/icon.png" width="128" alt="Mac Agency icon"></p>

English | [한국어](README.ko.md)

# Mac Agency

**Your agents will follow your screen.**

Tired of switching screens to approve every action of your agents? Just click the icon and press yes or no.
How many tokens are left? Check with your eyes.

Mac Agency is a simple menu bar app for people who are too lazy to switch screens, or who just love working from the couch.

Works with **Claude Code**, **Codex CLI**, **GitHub Copilot CLI**, **Antigravity CLI** and **Kiro CLI** on macOS.

## Install

Tell your agent:

> Read AGENT.md and install Mac Agency.

That's all. When the first notification shows up, click **Allow**.

Or download the app:

1. Unzip `MacAgency-<version>.zip` from Releases and open **MacAgency**.
2. macOS says it can't check the app. Go to System Settings → Privacy & Security and click **Open Anyway**.
   (The app isn't signed with an Apple developer ID. You only do this once per version.)
3. Click **Install**. The app copies itself to `~/Applications` and connects to your agents.

Uninstall from ⚙ Settings → **Uninstall MacAgency…**. Nothing else to install: the app has everything it needs.

## Features

<p align="center">
  <img src="docs/images/menu.png" width="380" alt="Menu bar">
  &nbsp;
  <img src="docs/images/settings.png" width="380" alt="Settings">
</p>

- **Approve from anywhere.** When an agent asks for permission, a notification pops up and the request lands in the menu bar.
  Press **Approve** or **Deny**. No need to find the right terminal tab.
- **Reply when it's done.** When an agent finishes, type the next instruction right in the card and it keeps going.
- **Token gauge.** Session and weekly usage for each agent, with time until reset, always one click away.
- **Pin a session.** Pinned sessions stay in the menu bar: <code>?</code> waiting for approval, <code>!</code> waiting for you,
  <code>–</code> working. Glance and know who needs you.
- **Just ask your agent to pin it.** Say "pin this session to the menu bar" and your agent does it
  (Claude Code, Codex and Copilot).
- **Progress on the card.** Say "keep me posted on your progress in the menu bar" and your agent pins the session and
  updates its card with the current task and step (e.g. 3/7) as it goes, without notifications. The first time,
  Claude Code asks you to allow the `update_progress` tool; choose always allow.
- **Start a new session with +.** Pick a folder, and a new terminal opens with your agent running.
- **Hands on the keyboard.** Set a shortcut in Settings to open the menu from anywhere (no extra permission).
  In the menu: <kbd>⇥</kbd> next agent, <kbd>1</kbd>–<kbd>9</kbd> pick a session (<kbd>⌘1</kbd>–<kbd>⌘9</kbd> while typing a reply),
  <kbd>↩</kbd> approve, send a reply or jump to the session's window, <kbd>⌫</kbd> deny, <kbd>esc</kbd> close.
  <kbd>↩</kbd> waits half a second after a card appears, so nothing gets approved unread.
- **Your order.** Drag agents in Settings to reorder the menu.
- **Quiet when you're watching.** Looking at the terminal already? Mac Agency stays out of your way.
- **No keychain.** Usage comes from files your agents already write on your Mac. The one exception is Copilot,
  which doesn't record its limits locally: if `gh` (GitHub CLI) is logged in to github.com, Mac Agency asks GitHub
  through it every 10 minutes. `gh` signs the request; Mac Agency never sees a token. Turn it off in Settings →
  "Fetch Copilot limits from GitHub" to keep everything offline.
- **Notifications from your own scripts.** Any program or hook can show one:
  `~/Applications/MacAgency.app/Contents/MacOS/macagency-cli notify --title "Deployed" --message "Took 3 min" --from deploy-script`.
  Add `--activate com.apple.Terminal` (a bundle identifier) to choose the app a click opens. Mute a sender in Settings →
  "Notifications by app".
- **Korean and English.**

The robot in your menu bar (<img src="docs/images/menubar.png" width="16" alt="">) shows how many requests are waiting.

## Good to know

- **Keep the menu bar app running.** Notifications and approvals go through it. When you quit it, Mac Agency stays
  out of the way and your agents ask in the terminal as usual.
- **Back in the terminal, Mac Agency steps aside.** When you switch to the terminal app your agent runs in, its
  notification is withdrawn and a waiting "Task complete" reply is handed back to the terminal. While a reply is
  waiting, the agent can't take input typed in the terminal, so this keeps your terminal usable.
  - It goes by which app is in front, not by tab or pane: another tab of the same terminal app counts as back.
  - The app must stay in front for a moment (Settings → "Time back in the terminal", 2.0 s by default), so swiping
    past a full-screen terminal doesn't count.
  - Approval requests stay answerable either way; the terminal shows its own prompt at the same time.
- **Replies from the menu are not quite typed messages.** Your agent receives them through its hook, as hook
  feedback. Some safety checks treat that as weaker than a message you typed: for example, Claude Code's auto mode
  may refuse a `git push` asked for in a menu reply. For sensitive requests (push, delete, deploy), type them in the
  terminal.

That's it. Happy lounging.
