# T3 Code for HarmonyOS NEXT

**English** · [简体中文](./README.zh-CN.md)

**T3oh 0.1.0** is an unofficial, native ArkTS and ArkUI port of the T3 Code mobile client. Use a phone, foldable or tablet to continue a coding session, approve a command or review a diff. Your computer runs T3 Code and the agents, and keeps the project files. The app currently uses Simplified Chinese.

![T3 Code on a HarmonyOS tablet in dark mode, with threads on the left, a conversation in the middle and a code diff on the right](./docs/images/tablet-workspace.png)

*This screenshot shows an earlier tablet layout. The current wide layout uses a left navigation rail and opens the workspace on demand.*

## Connect to a computer

Start T3 Code on the computer and configure an agent there. Choose either connection method in the app.

- **Direct pairing** — In the desktop app, open **Settings → Sharing & access** and create a pairing link. Tap **扫码配对** to scan the QR code, or paste the full link. The device must be able to reach the address in the link. An address alone cannot authorize a connection.
- **T3 Connect** — Enable T3 Connect on the computer. In the app, sign in with an email verification code or your T3 account password, then select the computer.

Open an existing thread or start one with or without a project. On subsequent launches, the thread list opens while the app reconnects to the saved host. The row below search shows connection progress or recovery actions, then switches to the project filter.

### Choosing a route

By default, T3oh tries each computer’s paired LAN and Tailscale addresses **at the same time** on startup. The first connection to authenticate and open a WebSocket wins. Each attempt has a 3.5-second timeout. T3 Connect is the fallback when no paired route is available or all direct attempts fail.

1. **Pair once.** If you first connected through T3 Connect, a supported host can offer **启用快速直连** (Quick direct pairing). Review the computer and addresses, then tap **授权并启用** to pair the reachable addresses. The app saves each grant in HarmonyOS secure storage and renews it directly with the computer.
2. **Add another route.** Tap the host name in the upper left. Even while connected over LAN, you can find a Tailscale address advertised by the same computer. Choose **直接配对** to authorize it without interrupting the active direct connection. If the menu shows **扫码配对**, use a QR code or a full pairing link from the computer. Each address needs its own pairing to work independently of T3 Connect.
3. **Switch or refresh.** Choose a paired route in the host menu to switch after it connects. Use **刷新线路** to rediscover addresses over the current connection. In multi-host mode, each computer has its own route menu.

Under **设置 → 连接与线路**, choose whether to prefer direct connections, enable LAN or Tailscale, detect network changes or allow T3 Connect as a fallback. Pair a direct address before disabling the fallback. Signing out removes quick pairings created through that account from this device. Pairings made with a QR code or pasted link remain.

Open **连接电脑主机** to see the active route, connection status, reported T3 Code version and last connection time. When the host is offline, saved version details are labeled as cached.

### View threads from several computers

Tap the host name in the upper left, choose **多主机模式** (Multi-host mode), select two or more computers and tap **确认选择**. Each computer appears once, even if it has several routes. The app remembers your selection. To return to one computer, open the same menu and tap its name under **已选主机**.

- **Find a thread** — Search and filter across the selected computers. Each row shows its host. Project groups sit under their respective computers, so projects with the same name stay separate. Pinned threads share one section. Tap the bell to sort all hosts together with running threads first.
- **Work on the right computer** — Open a thread to use its host’s models, files and diffs. Messages and approvals go to that computer. The pending requests bar combines requests from online hosts. When starting a thread, tap the host name to choose a different computer before picking a project. Usage and Host Tasks each show one computer at a time.
- **Check connections** — Choose **刷新全部线路** to recheck routes independently for each host. If one computer disconnects, its cached threads remain readable. Wait for it to reconnect before sending messages or approving requests. Other hosts stay available.

## Features

| Area | What you can do |
| --- | --- |
| Hosts and threads | View threads from one or more computers, add project directories, search and filter threads, group by project and archive in bulk. |
| Conversation | Stream replies, browse paged history, resume reading, keep drafts, attach photos and files, reference project files with `@`, and copy messages or code. |
| Agent controls | Choose a provider, model, reasoning effort, speed and permissions. Review plans, answer questions, enter secrets in a masked form and approve commands. Steer a run, queue follow-ups or stop it. Use `/goal` and `/compact` when supported. |
| Work review | Inspect tool output, command logs, file changes and subagents. Browse, search and download files, check Git status, compare one turn, the whole thread or the working tree, and send line-specific feedback to the agent. |
| Previews | View images, video, PDF and HTML. Interact with development sites through the browser running on the host. |
| Usage | Check remaining limits and reset times by account. View tokens and estimated costs by model for today, the last 7 days or the last 30 days. Missing sources and unpriced activity are flagged. |
| Tasks and settings | View background work, manage scheduled tasks and receive local notifications while connected. Adjust the navigation bar, appearance, font size, tool expansion and model defaults. |

### Navigation and shortcuts

Threads, Usage, Settings, Host Tasks and **连接电脑主机** (Connect to a computer) have transparent headers at the top of the page. As you scroll, content gradually blurs as it passes behind the header. Titles and buttons stay sharp. Scroll back to the top to clear the blur.

- **Switch hosts** — Long host names are shortened in the toolbar. Tap the name at the top left to see the full name and switch connections. A check mark identifies the current route. Choose **连接电脑主机** at the bottom of the menu to pair or manage computers.
- **Navigation bar** — Threads, Usage and Settings appear by default. In **设置 → 底栏显示**, toggle Usage and Tasks independently. Threads and Settings stay visible. Settings also provides links to both optional pages. At 840 vp and above, a 54 vp navigation rail follows those preferences. Usage, Tasks and Settings use the full area beside it.
- **Project filter** — Tap **全部项目** below the search box. Find a project by name or path, or choose **无项目** for threads without a project. Counts reflect the current thread search and status filter. Tap × beside the project to clear only that filter.
- **Project groups** — With Latest off and threads grouped by project, long-press or right-click **全部项目** to expand or collapse all groups, including pinned threads and threads without a project.
- **Project icons** — Project groups, Latest, the project filter and the new thread picker show the emoji, monogram or Lucide icon set on the computer. If you haven't set one, the app asks the project's host for its favicon. A colored abbreviation appears while the image loads or if none is available. Each host has its own thumbnail cache.
- **Pinned threads** — Tap **置顶** beside the project selector to see only pinned threads. Tap again to clear the filter. The count follows your project and search. Latest keeps running threads first and hides settled threads in this group too.
- **Scrolling** — Swipe up in a long thread list to hide the search box, project filter and floating bottom bar. Swipe down to bring them back. At 600–839 vp, the list scrolls behind the floating bar to the bottom of the screen. Extra space at the end lets you scroll the last thread and footer above the bar. The footer shows thread, project and environment counts across the selected computers, plus the number of matches when filtering.
- **Bell** — Off by default. Tap the bell next to the new thread button for a single list with running threads first. Within each group, the newest **user message** comes first. Streaming replies do not reorder threads. Turn it off to restore your pinned section and project grouping. The device remembers the preference independently of notifications.
- **Subtasks** — Open subtasks from the top of their parent conversation. The parent shows the running count. Pending approvals and questions still open the relevant subtask directly. Forks remain separate threads.
- **Pending requests** — Tap the strip above the search field to jump to a pending request. Use its menu to choose among multiple requests. Batch actions are in the filter menu.
- **Conversation** — Goals, subtasks and file changes share a horizontal row. Expand a goal to edit or clear it. Review the command before sending. When space is tight, the composer keeps attachments and a More button on the left. The menu contains file references when available, quick commands and Plan mode.
- **Commands and tools** — Consecutive tool calls and commands collapse into a group showing the latest entry. Tap **+N** to expand it. Messages, questions and approvals stay separate.
- **Workspace** — At 600 vp and above, you can collapse the thread list to give the conversation more room. Open it from the toolbar or a file link. At 600–839 vp, tap a diff line to append a reference to your draft and close the drawer. The app does not send the draft. Wider windows can show the workspace alongside the conversation.

### Model and execution controls

Tap the model in the conversation header to open **模型与执行控制**. Choose a provider instance, then select a model by name.

- **Remaining quota** — Each instance shows the percentage left in its first reported quota window. Green means above 50%, orange means 20–50% and red means below 20%. If the host has no data, the percentage is hidden. Open Usage for all windows and reset times.
- **Reasoning and speed** — Swipe horizontally through the reasoning levels. Speed is a separate setting. Depending on the model and provider, the host may offer Standard (标准), Fast (快速) or Ultrafast (极速). If the host offers no speed control, the row stays hidden. Switching models or instances resets both settings to the new model’s defaults.
- **Scope and sync** — Apply changes to the current thread or save them as defaults for new threads on this host. Confirmed thread settings survive an app restart. The next message sends them to the host. Reopening the thread restores the host’s settings and keeps any pending local changes.

### Thread actions

Look beside the timestamp at the top right for the current status. Blue means running, light blue means a question needs an answer, orange means approval or another action is needed, and red means the run failed. Other states leave the space clear. Batch selection hides the dots and shows checkboxes on the left.

The lower right of each row shows the instance badge (if available), agent icon and model name, in that order. Swipe to reveal buttons, then tap one to act. Swipe actions are disabled in batch selection and the archive.

| Gesture | Action |
| --- | --- |
| Swipe right and tap the pin | Pin or unpin the thread. |
| Swipe left and tap Copy | Choose the thread ID, branch or path. The path uses the worktree directory when available, otherwise the project directory. Missing fields are disabled. |
| Swipe left and tap the checkmark or undo icon | Mark a thread as settled (搞定) or undo it. Threads that are running or waiting for input cannot be marked as settled. |
| Long-press or right-click | Rename, fork from the latest turn, archive or delete. Archived threads can be restored or deleted. |

Finishing a run leaves the thread in Latest. Marking it as settled hides it from Latest, including search results and project counts. Choose **筛选和排序 → 已搞定** to see settled threads and undo the action. Turn off Latest to see them alongside other threads.

### Conversations, diffs and tasks

- **Edit a queued message** — Tap **查看** beside **排队中**, then the pencil next to an editable user message. Saving changes only its text. The model, attachments, queue position and current draft stay intact. If the host has started, removed or changed the message, copy your edits from the dialog.
- **Drafts and send confirmation** — T3oh saves text and attachment references as you type. Before sending, it also saves the message identifiers. If that write fails, the draft stays editable and the message stays on the device. If the connection drops before the host confirms receipt, T3oh checks the original message ID and never resends automatically. If **发送待确认** remains, check the conversation on the computer before tapping **已核对**.
- **Thread links** — Once a reply finishes, tap a plain `t3-thread://v2/…` link to open a known, unarchived thread on any selected host. Addresses in code blocks stay as text.
- **Multiple choice** — Questions show the maximum number of selections when the host sets a limit. If the limit drops after reconnecting, your choices stay selected so you can remove extras before submitting.
- **Diffs** — Under **设置 → 代码差异**, choose whether to follow the host’s whitespace setting, ignore whitespace or show it. You can also collapse files by default and toggle colors for added and removed lines. Change whitespace handling directly in the workspace or tap a file header to collapse it. Totals include collapsed files.
- **Scheduled tasks** — The app warns you if another device changed or deleted a task while you were editing it. When saving a legacy task with an interval shorter than one minute, confirm the change to one minute.

### Next prompt suggestions

Turn on **设置 → 外观与展示 → 下一句建议** to receive suggestions for the open conversation. This preference is off by default and saved on this device. The host must also have prompt suggestions enabled.

After the latest turn finishes, a suggestion from the host appears in gray if the composer has no text or attachments. The **长按填入** hint sits on its own line at the lower left.

- Long-press for half a second or right-click to copy the suggestion into your draft. The cursor moves to the end. Edit the text and tap **发送** when ready.
- Tap to type your own message. Typing a space inserts a space. Unused suggestions stay out of drafts and the conversation cache.

## Privacy, storage and notifications

On a physical device, HarmonyOS presents the [T3oh privacy policy](https://agreement-drcn.hispace.dbankcloud.cn/index.html?lang=zh&agreementId=2116017234886280576). The app checks consent for the current version before reading saved credentials, connecting to a host or starting background sync. Reopen the policy under **设置 → 隐私政策**.

- **Local previews** — The app caches the thread list and recent conversation text on this device. When a preview is available, you can read it while the host syncs. Wait for live data before sending messages or acting on requests. Clear previews under **设置 → 缓存与诊断 → 会话缓存**. This keeps drafts and paired computers.
- **Refreshing a thread** — When you reopen a cached thread, existing messages move up to make room for new rows, which slide in from the left. The transition skips history restoration and streaming updates. On return to the foreground, the app applies only the latest thread list and conversation snapshots received in the background.
- **Usage cache** — Today’s trend uses hourly data when available. The 7-day and 30-day views use daily totals. Token counts and estimated costs share a local summary for each account, host, date range and time zone. You can view it offline. While the report is open, it refreshes every minute. Clear it under **设置 → 缓存与诊断 → 用量缓存**. Quotas still come from the live host.
- **Background sync** — Off by default. Enable **设置 → 在线通知 → 后台保活** and allow notifications to see a live status notification while connected. One background task checks each connected host’s thread list every 30 seconds. More hosts and longer lists can increase battery and data use. Returning to the foreground stops periodic requests and releases the running lock. Three consecutive failed checks stop background sync.
- **Event alerts** — Choose completion, failure, approval and question notifications separately. In multi-host mode, each alert names the computer that sent it. Alerts require a live connection and stop when the app exits.

## Verification and limits

The main flow has been tested for 78 of the 83 features on the original checklist. Checks covered emulators, a physical tablet and a foldable phone. On the foldable, checks included system consent, opening the hosted policy, reconnecting over Tailscale and syncing with the screen off.

- **Threads** — A foldable phone showed the transition from both disk and memory previews to live messages. Emulator checks covered both swipe directions, copying the thread ID and opening the long-press menu. Pinning, settling and undoing these actions by swipe still need device verification.
- **Multi-host and direct connections** — A foldable phone showed two computers online over LAN. After the route discovery update, logs showed a Tailscale address for each computer. Pairing the second route, startup with both routes available, cloud fallback, credential renewal and delivery to the intended host still need end-to-end checks.
- **Drafts and queued edits** — Storage failures, lost acknowledgments and simultaneous edits from two devices still need verification. The app checks the host queue before saving. Another device can still change the item between that check and the write.
- **Thread list layout** — The signed debug build installed on a foldable phone. Project icons, status dots and scrolling behind the floating bar at 600–839 vp still need visual checks on the device.
- **Model picker** — Speed changes and synchronization with the host still need device verification.
- **Headers** — On a foldable phone in dark mode, scrolling and returning to the top worked in Threads, Usage, Settings and the connection screen. Switching between Quotas, Token and Cost also worked. The Host Tasks list fit on one screen, so only its transparent header was verified.
- **Next prompt suggestions** — The setting persisted across emulator restarts. The editing gestures were verified with sample suggestions. Delivery from a live host still needs verification.
- **Partially tested** — Switching from the relay to Tailscale worked on a physical phone. Wi-Fi to cellular handoff, long screen-off sessions and consent after a policy update still need verification. Single-choice and free-text answers worked. Multiple selection needs a provider that sends a real `multiSelect` question.
- **Implemented, awaiting end-to-end verification** — Provider-supplied public reasoning summaries and third-party MCP sign-in, including the browser callback.
- **Outside this release** — Direct file editing, Git write operations, PR and issue management, interactive terminals, remote device control, workflows, MCP server management and embedded MCP apps. The app also lacks provider account setup, thread sharing, voice input and read-aloud, and push notifications after exit.

## Build

Open the project root in DevEco Studio with the HarmonyOS API 26 SDK. The [entry module](./entry/src/main/ets/) targets API 26 and supports API 21 or later. Configure your own signing credentials for the `default` product and run `entry`. Keep signing files and passwords local.

- **Debug** — [hvigorfile.ts](./hvigorfile.ts) adds the hosted policy URL to the build manifest. Use a physical device for the system consent flow. A debug emulator can run without the hosting service. If you build a fork, replace the T3oh policy link with your own.
- **Release** — The build omits the debug policy URL. Configure and associate the policy in AppGallery Connect before distribution. Without a current hosted declaration the app stays on the privacy check screen. Both build modes compile. Store distribution has not been verified.

## Upstream and license

The port targets [T3 Code v0.1.18](https://github.com/pingdotgg/t3code/tree/v0.1.18). [apps/mobile](https://github.com/pingdotgg/t3code/tree/v0.1.18/apps/mobile) informed the mobile features. [packages/contracts](https://github.com/pingdotgg/t3code/tree/v0.1.18/packages/contracts) and [packages/client-runtime](https://github.com/pingdotgg/t3code/tree/v0.1.18/packages/client-runtime) informed the [native protocol implementation](./entry/src/main/ets/protocol/). It uses the original T3 orchestration protocol v2 over HTTP and WebSocket (Effect RPC). No changes to the T3 host are required.

Agent icons come from [the upstream model picker](https://github.com/pingdotgg/t3code/tree/v0.1.18/apps/mobile-nitro/src/features/modelPicker/icons). This project retains the [upstream MIT license](https://github.com/pingdotgg/t3code/blob/v0.1.18/LICENSE). See [LICENSE](./LICENSE) for the full text and copyright notice.

Custom project icons use bundled vector paths from `lucide-react` 0.564.0. See the [Lucide and Feather license notices](./entry/src/main/resources/rawfile/lucide-LICENSE.txt).
