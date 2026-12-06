# Voilà

*Start, focus, finish… voilà.*

A native macOS floating panel for your **Google Tasks**: always on top, with start / pause / resume time tracking and a live progress ring against your estimate. It also shows the day's meetings from your **Google Calendar** and brings up a card with a Join button when one starts.

## Features

- **Always on top**: a floating panel visible on every Space and over full-screen apps. Drag it anywhere; it remembers its position and size.
- **Sidebar** (the sidebar button in the header, or ⋯ → Sidebar): attach the panel to the left or right edge of the screen, flush from the menu bar to the Dock with square corners, instead of floating. The button docks to the nearer edge; the sidebar keeps its own, narrower width (drag its inner edge). **Hide When Not in Use** fades it away about a second after the pointer leaves and brings it back when the pointer touches that edge. Compact mode is off while docked.
- **Standard macOS window**: real traffic lights, so you get the usual close, minimize (⌘M), zoom and the green button's tiling menu, plus a **Window** menu (Close ⌘W, Minimize, Zoom, Show Voilà ⌘0, Compact ⌘⇧C). Closing hides the panel but Voilà keeps running and timers keep counting. Click the **Dock icon** or the menu bar icon to bring it back. Voilà also shows in the Dock and ⌘-Tab.
- **Compact pill**: collapse to a slim pill showing the running task, a large live timer, a breathing focus dot and a progress line along the bottom edge (raspberry once over the estimate); it keeps the panel's width (⤡ or ⌘⇧C to switch). Starting a task collapses to the pill automatically; pausing it expands back to the full panel.
- **Focus card**: start a task (▶). The card shows a live clock and a ring filling toward your estimate, with an orange overtime arc and a `+12m` chip once you go over.
- **One task at a time**: starting a task pauses the running one. Paused tasks keep their time, so you can resume until done.
- **Complete with a flourish**: click the circle and you get a gradient check, a burst of particles and a *« Voilà ! »* badge. "Today" progress is shown at the top.
- **Now / Later**: **Now** is what you're actively working on: you choose it, and it has nothing to do with due dates. Below it, a collapsed **Later** section holds everything else; click it to expand inline. If Later contains tasks due today or overdue, its header shows a red "N due" hint. Now is saved as a small `now` flag in Voilà's notes line (e.g. `⏱ 24m / 1h · now`), so it syncs across Macs. **Completed** is pinned to the bottom edge of the window (next to the + button); click it to reveal recently completed tasks just above. Each row starts with ▶ (click to start; starting a Later task moves it into Now; the running task shows ⚡ and pauses on click). Hover a Later task for ☀︎ Now; hover any task for a green ✓ to complete it (completing removes it from Now). To send a Now task back to Later, drag it onto Later or right-click → Move to Later. You can also drag a task between Now and Later. New tasks go to Later. The Now header shows how many tasks are in Now and, once you finish some, "✓ N done today". The pill and "Up next" use Now.
- **Today view** (calendar button in the header): today's meetings from your Google Calendar sit above your tasks, in time order, with their duration, whether they are internal or external, where they happen and who is in them. The meeting that is on is highlighted with the minutes left; a "now" line between meetings tells you how long you are free; a slim "30m free" marker sits in every later gap of 15 minutes or more; past meetings are dimmed, and meetings you declined are hidden (see Meetings settings below). Your reply shows in how a meeting is drawn, here and on the menu bar timeline: plain when accepted, hatched for Maybe, an outline when you haven't answered, struck through when declined. The list stays compact so your tasks remain in view: the meeting that is on and the next three, with an **N more** line to show the rest of the day; today's meetings that are over are left out. The **‹ Today ›** control in the agenda header steps through the next 14 days, one day at a time, and **Today** brings you back. A **Join** button appears from 10 minutes before the start. Click a meeting to open its card.
- **Meeting card**: when a meeting starts (or a few minutes before, see Meetings settings), a card appears on the monitor where your mouse pointer is, above everything including full-screen apps. It shows the title and time, whether the meeting is **Internal** or **External** (guests from another email domain than yours, which is named), who accepted, said maybe, declined or hasn't replied (in an external meeting, your colleagues and the outside guests are listed in two separate boxes), and the topics (the invite's description and attachments, without the dial-in boilerplate). **Join** opens Zoom or Microsoft Teams directly in their apps, Google Meet in its own app when you have installed it from your default browser (Chrome's **Install Google Meet**; Voilà finds it by itself, and leaves it alone when another browser is your default), and Webex or any other link in your browser; for other providers, Voilà also picks up a link that the invite's description presents as the way in (a link labelled "Join…", or a URL right after words like "Click to join the meeting:"); Joining a meeting, or a meeting you attend beginning, pauses the task in progress (it keeps its time; start it again afterwards). Drag the card by any empty area to move it. The **✕** in its top right corner (or Esc) dismisses it, and it goes away by itself when the meeting ends. The card never takes keyboard focus, so it can't swallow what you are typing. Meetings that start at the same time share one card, side by side, each with its own Join button. No card for all-day events, meetings you declined, or events with nobody but you.
- **Reply from the card**: under the guest list, **Going? Yes / Maybe / No** changes your own reply in one click (your current reply is the filled button). **No** first offers a field for a reason, optional, which goes to the organizer with your reply, as a note does in Google Calendar. For a recurring meeting the reply is for that day's occurrence only. Voilà asks for the permission to edit your calendar events when you connect, and uses it only to send your reply (if you connected before that, Google asks once more in the browser on your first reply). The buttons don't show on your own blocks with no guests.
- **Who is in the meeting**: in the card, colleagues are listed with their picture and their job title and department from your organization's Google directory ("Senior AI Outcomes Manager • 725 Customer COE"), as Google Calendar shows them. Outside guests get a LinkedIn button that opens a people search pre-filled with their name and company (taken from their email domain). Pictures and titles need the directory permission; without it (or if your organization blocks it) the card shows names and initials. If you connected before this existed: ⋯ → Meetings → **Show Colleagues' Job Titles…**.
- **Service icons**: Zoom, Microsoft Teams, Webex and Google Meet show their own icons (in the card, the Today view and the timeline) when their app is installed on your Mac, Google Meet and LinkedIn as web apps included; otherwise a generic camera.
- **Meetings settings** (⋯ menu or menu bar icon → **Meetings**): **Show Meeting Card** at start time, 1, 2, 5 or 10 minutes before, or never; and whether to show meetings you haven't answered, answered Maybe, or declined. **Second Time Zone** (a city from the list, or any zone with **Other Time Zone…**) adds a second column of hours to the menu bar timeline and the meeting's times in that zone on the card. **Internal Email Domains…** lists other domains (a sister company, a domain kept after a merger) whose guests count as internal, like your own domain. A hidden meeting is ignored everywhere (list, card, menu bar countdown). Declined meetings, when shown, are struck through and still get no card or countdown.
- **Prep notes**: an event whose title starts with "Prep" and that starts at the same time as a meeting is treated as your preparation for it, and the Prep event itself is not shown. In the meeting card, the right column then has two tabs: **Description** (the official invite's text) and **Prep notes** (the Prep event's text). If several meetings start then, the one whose title shares the most words with the Prep title is used. Lines written in capitals (such as `WHO IS IN THE ROOM`) become section headings and lines starting with `- ` become bullets; a long brief gets a wider card with a scrolling notes column.
- **Switchable lists**: click the list title.
- **Due dates**: Today / Tomorrow / Next Week / pick a date. Badges show overdue, today and tomorrow.
- **Quick-add shortcuts**: `Write memo ~45m !tomorrow` (`~` sets the estimate; `!today`, `!tomorrow`, `!week` or `!2026-10-20` set the due date).
- **Reorder**: drag a task onto another to drop it just above, or below the last task to send it to the end. Dropping onto a subtask nests it under the same parent. Right-click also offers **Move to Top / Up / Down**. Order syncs to Google Tasks.
- **Click a task title**: a popover to set the estimate in one click (10m to 4h chips, or type a custom value like `1h20`), pick the **due date** (Today, Tomorrow, the next weekdays, Next week, In 2 weeks, or any date from a calendar; **Remove** clears it), rename the task, or reset its tracked time. Due dates are shown as badges and never move tasks between Now and Later.
- **Right-click a task**: start/pause, set an estimate or due date, reset tracked time, rename, delete.
- **Appearance** (⋯ menu or menu bar icon): Match System (follows macOS light/dark, live), Light, or Dark.
- **Auto-updates** (Sparkle): Voilà checks at every launch and daily for new versions and asks before installing ("Install Update" downloads, verifies and relaunches). **Check for Updates…** is in the ⋯ and menu bar menus, with **Check for Updates Automatically** and **Install Updates Automatically** (off by default: installs quietly when Voilà quits).
- **Show in Dock** (⋯ menu or menu bar icon): turn it off to remove Voilà from the Dock and ⌘-Tab. It keeps running and stays reachable from the menu bar icon.
- **Menu bar icon** (the Voilà ring and checkmark when there is nothing to count, ⏱ while a task runs): it counts down to your meetings (a calendar with the time to the next one today, `1h 12m` then `12m`, and `23m left` while it is on, next to the running task's timer; blocks with nobody else invited, like lunch, are not counted). Click it for a **timeline of the day** (the **‹ ›** arrows in its header step through the next 14 days, **Today** comes back, and it reopens on today): hours down the side, one block per meeting drawn to scale (in the colour the event has in Google Calendar, gradient for the one that is on), overlapping meetings side by side, and a line for the current time. Click a block to open its card; a camera button joins it. Below the timeline: Show/Close Panel, Refresh, and **⋯** for Compact, Launch at Login, Show in Dock, Appearance, Meetings settings, Sign Out, Check for Updates and Quit.

### Where the data lives

Everything is in Google Tasks. Time tracking is a single line appended to the task's notes, so it syncs across devices and survives reinstalls:

```
⏱ 42m10s / 1h ▶ 2026-10-03T16:02:11Z
```

`42m10s` is the time spent, `1h` is the estimate, and `▶ <time>` means the timer is running since that time. A timer keeps running even if you quit the app or close your laptop. The app syncs every 60 s, on wake (retrying quietly until the network is back), and on every action.

## 1. Create your Google OAuth client (~5 min, one time)

1. Go to <https://console.cloud.google.com/> and create a project (e.g. "Voila").
2. **APIs & Services → Library**: search **Google Tasks API** and click **Enable**, then do the same for **Google Calendar API** (for the Today view and meeting cards) and **People API** (for colleagues' job titles and pictures in the card).
3. **APIs & Services → OAuth consent screen** (or "Google Auth Platform"):
   - User type **External**, app name "Voilà", your email as support/developer contact.
   - **Audience / Test users**: add your own Gmail address.
   - Scopes: you can skip this; the app requests `.../auth/tasks`, `.../auth/calendar.events.owned` (to read your events and send your replies to invitations) and `.../auth/directory.readonly` itself.
4. **APIs & Services → Credentials → Create credentials → OAuth client ID**:
   - Application type: **Desktop app**, name "Voilà Mac".
   - Copy the **Client ID** and **Client secret**.
5. Launch Voilà, paste both and click **Connect Google Account**. Your browser opens: pick your account and accept. You'll see "Unverified app" because it's your own app in testing mode. Click *Continue*.

> **Which Google account should own the project?** It only *hosts* the OAuth client; every user signs in with their own account and sees their own tasks.
> - **Only ThoughtSpot colleagues**: create it with your Workspace account and choose user type **Internal**. No unverified-app warning, no 7-day expiry, no user cap. Your IT admin may need to allow it.
> - **Anyone**: create it with a dedicated Gmail account (easier to hand over or share ownership via IAM), user type **External**.
>
> In "Testing" status, Google expires refresh tokens after 7 days, so you'd need to reconnect weekly. Set the publishing status to **In production** to avoid that. Without Google verification, an External app shows an "unverified app" warning and is capped at 100 users in total, because the Tasks, Calendar and Directory scopes are *sensitive*. Beyond that, submit it for verification (homepage, privacy policy, verified domain, demo video).

The client secret and refresh token are stored in your macOS Keychain.

If you connected Voilà before it had the Today view, open it (calendar button) and click **Connect Google Calendar**: Google asks once more, now with the calendar permission. Meetings come from your primary calendar and refresh every 5 minutes, and also when you open the panel, switch to the Today view, click Refresh, or wake the Mac.

### Embed the client in the app (so users just click "Connect")

In **Credentials**, click the download icon (⬇) next to your Desktop OAuth client and save the file as `GoogleOAuthClient.json` in the project root (or point `GOOGLE_OAUTH_JSON=/path/to/file.json` at it). `scripts/build.sh` validates it and bundles it into `Voilà.app/Contents/Resources`. The app then skips the Client ID/secret fields entirely. The file is git-ignored, so the credentials never land in source control.

> For installed (desktop) apps, Google treats the client secret as non-confidential: it ships inside every copy of the app, and security comes from the user's own consent plus PKCE. Still, don't post it publicly, so nobody can impersonate your app's consent screen.

## 2. Build & run

Requires macOS 26+ and Xcode 26+ (Swift 6 toolchain).

```bash
./scripts/build.sh --install
```

This builds a release `Voilà.app`, signs it with your Developer ID (ad-hoc if none), installs it to `~/Applications` and launches it. Then turn on **Launch at Login** from the ⋯ menu or the menu bar icon.

For development:

```bash
swift build && VOILA_DEMO=1 .build/debug/Voila
```

`VOILA_DEMO=1` (debug builds only) shows sample tasks without a Google account.

## Release (DMG)

```bash
./scripts/release.sh
```

This produces `dist/Voila-<version>.dmg`: a universal (Apple Silicon + Intel) app signed with your Developer ID and a secure timestamp, plus a drag-to-Applications layout. The version comes from `Resources/Info.plist` (`CFBundleShortVersionString` / `CFBundleVersion`).

To share it with other Macs without Gatekeeper warnings, notarize it. Store your credentials once:

```bash
xcrun notarytool store-credentials voila-notary --apple-id <you@example.com> --team-id 8LDY3JKFJX
```

Then build with `NOTARY_PROFILE=voila-notary ./scripts/release.sh`, which notarizes and staples the DMG.

### Publishing a new version
1. Bump `CFBundleShortVersionString` (e.g. `1.2`) **and** `CFBundleVersion` (build number, always increasing) in `Resources/Info.plist`, then commit.
2. Tag and push: `git tag v1.2 && git push origin v1.2`.
3. The **Release** workflow builds, notarizes, signs the update with the `SPARKLE_PRIVATE_KEY` secret, publishes the GitHub release and adds it to `docs/appcast.xml`, the feed installed copies check for updates.

## Project layout

```
Sources/Voila/
  App/    VoilaApp.swift (entry, menu bar, AppModel), FloatingPanel.swift (always-on-top NSPanel)
  Auth/   GoogleAuth.swift (OAuth + PKCE), LoopbackServer.swift (redirect catcher), Keychain.swift
  Data/   TasksAPI.swift (REST client), TaskStore.swift (state + actions), TimeTracking.swift (notes codec)
  Views/  MainView, TaskRow, CompactPill, OnboardingView, RootView, Theme
scripts/  build.sh, release.sh, make_icon.swift
```

## License

[MIT](LICENSE) © 2026 Francois Lopitaux
