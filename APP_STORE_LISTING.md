# Mac App Store listing: draft

A draft of everything App Store Connect asks for before **Add for Review**, for the record
"Voilà: Tasks & Calendar" (Apple ID 6854474734, version 2.2.0). Nothing here has been entered
or submitted. Lines marked **You** need a decision or an action that only you can take.

## 1. Product page

### Name (30 max)

```
Voilà: Tasks & Calendar
```

Already set. "Voilà" alone is taken on the store.

### Subtitle (30 max)

```
Your day, always on top
```

Alternative, if you want the word in the subtitle: `For Google Tasks & Calendar`. Apple sometimes
refuses another company's name in the subtitle, so the first one is the safer choice.

### Promotional text (170 max, can be changed without a new review)

```
Your tasks and your meetings in one calm panel that stays on top. Start a task, see the time against your estimate, and join the next meeting in one click.
```

### Description (4,000 max)

```
Start, focus, finish… voilà.

Voilà puts your Google Tasks and your Google Calendar in one panel that stays on top of everything, on every Space and over full-screen apps. What you are working on, who you are meeting next, and the time you have left for the rest.

ONE PANEL FOR WHAT YOU DO NOW
• Now and Later: Now is what you are working on, everything else waits in Later.
• A focus timer: start a task and a ring fills toward your estimate. One task runs at a time, and joining a meeting pauses it for you.
• Topics: type #topic and your list becomes a tree, one coloured branch per subject.
• Quick add: "Write memo ~45m !tomorrow #launch" sets the estimate, the due date and the topic as you type.
• A floating panel, a sidebar docked to a screen edge, or a slim pill with just the running task and its timer.

A CARD WHEN THE MEETING STARTS
• At start time, or a few minutes before, a card appears on the screen you are looking at, with one button to join in Zoom, Google Meet, Microsoft Teams or Webex.
• Who accepted, declined or hasn't replied, with their picture and job title.
• Answer Yes, Maybe or No from the card.
• Attached files and the links in the description, one click away.

PLAN THE DAY
• The Day view draws your day as a calendar, with every free stretch of your working hours next to the tasks that are due.
• Drag a task onto a free stretch to hold that time on your calendar, or let Plan the Day place them all.
• At a glance: how many meetings, the time they take, the free time left, and whether your tasks fit in it.

THE MENU BAR
• A countdown to your next meeting, and the minutes left once it is on.
• Click for a timeline of the day, drawn to scale. Step through the next 14 days.

SEE WHERE YOUR TIME GOES
• Insights adds up the week or the last 30 or 60 days: hours in meetings and in focus, by type of meeting and by person.
• A 1:1 view with the last and the next 1:1 with each person, and a list of things to raise with them.

A CALENDAR THAT LOOKS AFTER ITSELF
Each of these is off until you turn it on.
• Colors by type: 1:1, team meeting, external, focus, travel.
• Focus time protection: when free time runs low, Voilà holds what is left with focus blocks, and removes them when time frees up.
• Calendar sync: connect a second Google account and its events appear on your calendar as busy blocks.

YOUR DATA STAYS YOURS
Voilà runs on your Mac and talks only to Google. There is no Voilà server: your tasks and events are never sent to us, sold or shared, and there are no ads. Time tracking is saved as a short line in the task's notes, so it follows you to your phone and the web through Google Tasks. The app sends anonymous usage counts (which features are used, never their content), which you can turn off in Settings.

Voilà needs a Google account. It asks for three permissions: your tasks, the events on the calendars you own, and, for work accounts, your organization's directory (read-only).

Voilà is an independent app. Google Calendar, Google Tasks and Google Meet are trademarks of Google LLC.
```

### Keywords (100 max, comma-separated, no spaces after commas)

```
todo,to-do,meetings,focus,timer,time tracking,planner,agenda,menu bar,schedule,day,1:1,pomodoro
```

"tasks" and "calendar" are left out on purpose: words in the name are already searched.
"google" is left out too: Apple can refuse another company's name among the keywords, and the
description carries it.

### URLs and copyright

| Field | Value |
|---|---|
| Support URL | `https://github.com/flopitaux/Voila-app/issues` |
| Marketing URL | `https://voila-app.dev/` |
| Privacy Policy URL | `https://voila-app.dev/privacy.html` |
| Copyright | `2026 Francois Lopitaux` |

**You:** the support URL must lead to a way to reach you. GitHub issues does, but asks for a
GitHub account; a contact address on voila-app.dev would be friendlier to reviewers.

### Categories

Primary **Productivity**, secondary **Business**.

### Screenshots

Not made yet. One to ten, at 2880 × 1800, 2560 × 1600, 1440 × 900 or 1280 × 800. Suggested set,
from demo data: the panel with a running task; the meeting card; the Day view; the menu bar
timeline; Insights.

## 2. App Privacy answers

**Do you or your third-party partners collect data from this app?** Yes.

Only the anonymous usage counts leave the Mac for a service of yours (PostHog). What Voilà
reads from Google goes from Google to the Mac and back, never to you, so by Apple's definition
it is not "collected" and is not declared.

| Data type | Collected | Purpose | Linked to the user | Used for tracking |
|---|---|---|---|---|
| Usage Data ▸ Product Interaction | Yes | Analytics | No | No |
| Identifiers ▸ Device ID | Yes | Analytics | No | No |
| Everything else (contact info, contacts, user content, location, diagnostics…) | No | | | |

The identifier is the random ID made on the Mac for the usage counts. It is not an Apple or
hardware identifier; "Device ID" is the closest of Apple's categories (my reading). The same two
types are declared in `Resources/PrivacyInfo.xcprivacy`.

**You:** the privacy policy on the site should not contradict the store version. It is worth
rereading it once for mentions of the direct download and of automatic updates.

## 3. Age rating

Every content question: **None** / **No** (violence, sexual content, profanity, drugs, gambling,
horror, medical information, contests).

| Capability question | Answer |
|---|---|
| Unrestricted web access | No (links open in your own browser) |
| User-generated content | No |
| Messaging or chat | No |
| Advertising | No |
| Parental controls, age assurance | No |

Expected rating: **4+**.

## 4. Pricing, availability and compliance

| Field | Value |
|---|---|
| Price | Free |
| Availability | All countries and regions |
| Export compliance | Answered by the app (`ITSAppUsesNonExemptEncryption` = false: HTTPS only) |
| Content rights | No third-party content |

**You:**
- **EU trader status** (Business section) must be declared, or the app is not offered in the EU.
- **China mainland:** App Store Connect shows two notices for it (a security assessment and a
  declaration about AI-generated content). Leaving China mainland out of the availability avoids
  both.

## 5. App Review information

### Sign-in

The reviewer can't get past the first screen without a Google account, and the sample-data mode
does not exist in the store build.

**You:** create a Google account for review, with a few tasks and calendar events in it, and
enter its user name and password in **App Review Information ▸ Sign-in required**. A plain
gmail.com account is enough; the directory features then stay hidden, which the note says.

### Notes for the reviewer

```
Voilà is a client for Google Tasks and Google Calendar. It needs a Google account: please use the demo account above.

HOW TO SIGN IN
1. Open Voilà and click "Connect Google Account".
2. Your default browser opens Google's sign-in page. Sign in with the demo account and allow the permissions.
3. The browser shows "Voilà is connected to Google Tasks. You can close this tab." and Voilà shows the account's tasks.

Sign-in follows Google's recommended flow for desktop apps (OAuth 2.0 with PKCE and a loopback redirect): Google sends the browser back to a one-shot listener on 127.0.0.1, which is why the app has the com.apple.security.network.server entitlement. The listener accepts nothing else and closes as soon as sign-in ends or after 5 minutes.

WHAT TO EXPECT
• The panel floats above other windows, full-screen apps included. This is the purpose of the app. It can be closed (the red button or Command-W) and brought back from the Dock or the menu bar icon.
• When a meeting in the demo account's calendar starts, a card appears with a Join button.
• Colleagues' job titles and the organization views only appear with a Google Workspace account. The demo account is a personal one, so they are hidden.

DATA
The app talks to Google's APIs directly. There is no server of ours and no account with us. Anonymous usage counts (feature names only) go to PostHog and can be turned off in Settings ▸ General ▸ Privacy.

SIGNING OUT AND DELETING DATA
Settings ▸ General ▸ Sign Out of Google revokes the app's access at Google and deletes everything the app kept on the Mac. The app creates no account, so there is no account to delete.
```

### Contact

**You:** first name, last name, phone number and email for App Review.

## 6. Before pressing Add for Review

Entered in App Store Connect on 2026-12-30 (saved, nothing submitted):

- [x] Promotional text, description, keywords, support and marketing URLs, copyright
- [x] Subtitle, categories (Productivity, Business), content rights
- [x] Notes for the reviewer
- [x] Build 2.2.0 (20) selected on the version page
- [x] Age rating answered: 4+
- [x] Privacy policy URL and the two data types, published
- [x] Price: free
- [x] Six screenshots uploaded (assets/appstore)
- [x] Availability: 174 regions, all except China mainland; future regions included

- [x] Demo Google account (dvoilaapp) with sample meetings and tasks, and review contact entered
- [x] EU trader status declared: non-trader
- [x] Release option: automatic after approval

**Submitted for review on 2026-12-30.** Status: Waiting for Review.
