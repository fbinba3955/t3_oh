# T3 Code for HarmonyOS NEXT

**English** · [简体中文](./README.zh-CN.md)

**t3_oh 0.1.0** is an unofficial, native ArkTS and ArkUI port of the T3 Code mobile client. Use a phone, foldable or tablet to continue a coding session, approve a command or review a diff. Your computer runs T3 Code and the agents, and keeps the project files. The app currently uses Simplified Chinese.

![T3 Code on a HarmonyOS tablet in dark mode, with threads on the left, a conversation in the middle and a code diff on the right](./docs/images/tablet-workspace.png)

*Tablet view with the workspace open. This screenshot shows an earlier navigation layout. The workspace now starts collapsed, and Usage replaces Tasks in the default navigation bar.*

## Connect to a computer

Start T3 Code on the computer and configure an agent there. Choose either connection method in the app.

- **Direct pairing** — In the desktop app, open **Settings → Sharing & access** and create a pairing link. Tap **扫码配对** to scan the QR code, or paste the full link. The device must be able to reach the address in the link. An address alone cannot authorize a connection.
- **T3 Connect** — Enable T3 Connect on the computer. In the app, sign in with an email verification code or your T3 account password, then select the computer.

Open an existing thread or start one with or without a project. On subsequent launches, the thread list opens while the app reconnects to the saved host. The host selector shows the connection status.

The official T3 Connect relay and direct pairing over USB port forwarding have been tested. A LAN or Tailscale can provide a route to the host, but neither route has been verified for this port.

## Features

| Area | What you can do |
| --- | --- |
| Hosts and threads | Switch computers, add project directories, search and filter threads, group by project and archive in bulk. |
| Conversation | Stream replies, browse paged history, resume reading, keep drafts, attach photos and files, reference project files with `@`, and copy messages or code. |
| Agent controls | Choose a provider, model, reasoning effort and permissions. Review plans, answer questions, enter secrets in a masked form and approve commands. Steer a run, queue follow-ups or stop it. Use `/goal` and `/compact` when supported. |
| Work review | Inspect tool output, command logs, file changes and subagents. Browse, search and download files, check Git status, compare one turn, the whole thread or the working tree, and send line-specific feedback to the agent. |
| Previews | View images, video, PDF and HTML. Interact with development sites through the browser running on the host. |
| Usage | Check remaining limits and reset times by account. View tokens and estimated costs by model for today, the last 7 days or the last 30 days. Missing sources and unpriced activity are flagged. |
| Tasks and settings | View background work, manage scheduled tasks and receive local notifications while connected. Adjust the navigation bar, appearance, font size, tool expansion and model defaults. |

### Navigation and shortcuts

- **Navigation bar** — Threads, Usage and Settings appear by default. In **设置 → 底栏显示**, toggle Usage and Tasks independently. Threads and Settings stay visible. Settings also provides links to both optional pages. The collapsed tablet sidebar follows the same preferences.

- **Bell** — Off by default. Tap it for a single list with running threads first. Within each group, the newest **user message** comes first. Streaming replies do not reorder threads. Turn it off to restore your pinned section and project grouping. The device remembers the preference independently of notifications.
- **Thread menu** — Long-press or right-click a row to pin, rename, fork from the latest turn, archive, restore or delete a thread. The agent icon and model appear at the lower right of the row. A small badge distinguishes instances of the same agent.
- **Conversation** — The workspace starts collapsed. Open it from the conversation toolbar or follow a file link. The edit and trash icons on a goal prepare the corresponding command for review before sending.

## Verification and limits

Of 83 planned features, 78 have had their main flow tested. Checks covered phone, foldable and tablet emulators and a physical tablet.

- **Partially tested** — Automatic reconnection and T3 Connect still need checks during network changes. Single-choice and free-text answers worked. Multiple selection needs a provider that sends a real `multiSelect` question.
- **Implemented, awaiting end-to-end verification** — Provider-supplied public reasoning summaries and third-party MCP sign-in, including the browser callback.
- **Outside this release** — Direct file editing, Git write operations, PR and issue management, interactive terminals, remote device control, workflows, MCP server management and embedded MCP apps. The app also lacks provider account setup, thread sharing, voice input and read-aloud, and push notifications after exit.

## Build

Open the repository root in DevEco Studio with the HarmonyOS API 26 SDK. The [entry module](./entry/src/main/ets/) targets API 26 and supports API 21 or later. Configure your own debug signing for the `default` product and run `entry` on an emulator or device. Release signing and physical foldables have not been verified.

## Upstream and license

The port targets [T3 Code v0.1.18](https://github.com/pingdotgg/t3code/tree/v0.1.18). [apps/mobile](https://github.com/pingdotgg/t3code/tree/v0.1.18/apps/mobile) informed the mobile features. [packages/contracts](https://github.com/pingdotgg/t3code/tree/v0.1.18/packages/contracts) and [packages/client-runtime](https://github.com/pingdotgg/t3code/tree/v0.1.18/packages/client-runtime) informed the [native protocol implementation](./entry/src/main/ets/protocol/). It uses the original T3 orchestration protocol v2 over HTTP and WebSocket (Effect RPC). No changes to the T3 host are required.

Agent icons come from [the upstream model picker](https://github.com/pingdotgg/t3code/tree/v0.1.18/apps/mobile-nitro/src/features/modelPicker/icons). This project retains the [upstream MIT license](https://github.com/pingdotgg/t3code/blob/v0.1.18/LICENSE). See [LICENSE](./LICENSE) for the full text and copyright notice.
