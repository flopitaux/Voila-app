# Google OAuth verification: submission kit

Everything needed to take Voilà's OAuth client from "unverified" to verified in Google Cloud Console (Google Auth Platform). Requirements checked against Google's documentation on 2026-12-05.

Voilà asks for three scopes. None is on Google's restricted list (Gmail, Drive, Fit, Chat…), so there is **no security assessment (CASA)**: only brand verification, then sensitive-scope verification (Google says up to 10 days).

## 1. Status

| Requirement | Status |
|---|---|
| Public homepage that describes the app and why it asks for Google data | Ready: `docs/index.html` ("How Voilà uses your Google account") |
| Privacy policy on the same domain, linked from the homepage | Ready: `docs/privacy.html` |
| Privacy policy says how data is accessed, used, stored, shared; Limited Use statement | Ready (sections 1 to 5) |
| Terms of service | Ready: `docs/terms.html` |
| In-app privacy notice | Ready: onboarding states what is accessed and links to the policy |
| Revoke on sign-out | Ready: `GoogleAuth.signOut()` calls Google's revoke endpoint |
| Domain ownership in Search Console | Done on 2026-12-15: `voila-app.dev` is a verified Domain property of the Voilà account (DNS TXT record), see 2 |
| Console branding | Done: verified and published on 2026-12-15 with the `voila-app.dev` URLs |
| Console Data Access page | Done: scopes, justification and video link saved |
| Scope justifications | Done: the short text in 4 is in the Console |
| Demo video | Done: `https://youtu.be/4whQRKyurTE` (Unlisted; keep it online until the review ends) |
| **Data access verification** | **Approved: Google's email arrived on 2026-12-20** (submitted on 2026-12-18) for `tasks`, `calendar.events.owned` and `directory.readonly`. A new scope, or any change to the consent screen configuration, needs a new verification request |

## 2. Domain

Google requires the homepage to be "hosted on a verified domain you own", verified in Search Console by an owner or editor of the Cloud project.

Google's branding check refused `https://flopitaux.github.io/Voila-app/` ("not registered to you") on 2026-12-15, although the Voilà Google account is a verified owner of `https://flopitaux.github.io/` in Search Console. A github.io address does not pass.

The site therefore moves to **`https://voila-app.dev/`** (registered at Cloudflare on 2026-12-15). It is still hosted on GitHub Pages from `docs/`; `docs/CNAME` sets the domain.

Done on 2026-12-15:

- Cloudflare DNS, all records "DNS only" (grey cloud): four A records for `@` to `185.199.108.153`, `185.199.109.153`, `185.199.110.153`, `185.199.111.153`, and a CNAME `www` to `flopitaux.github.io`.
- `docs/CNAME` pushed, custom domain set in the repository's Pages settings, "Enforce HTTPS" on. `.dev` only works over HTTPS.
- Search Console: `voila-app.dev` added as a Domain property with the Voilà account and verified with a TXT record. Do not remove that record.

With the new domain, the Console branding passed verification the same day.

GitHub redirects the old `flopitaux.github.io/Voila-app/` addresses to the new domain, so installed copies still find the appcast. The appcast URL in `Resources/Info.plist` and the privacy link in `OnboardingView.swift` point at the new domain from the next release.

## 3. Console settings

Sign in to the Cloud project that owns the client in `GoogleOAuthClient.json`.

**Branding**
- App name: `Voilà` (must match the consent screen in the video)
- Logo: `assets/logo/voila-icon-128.png` (Google wants a square 120x120; `docs/logo-256.png` also works)
- User support email and developer contact: an address you read
- Home page: `https://voila-app.dev/`
- Privacy policy: `https://voila-app.dev/privacy.html`
- Terms: `https://voila-app.dev/terms.html`
- Authorized domain: `voila-app.dev`

**Audience**: External, publishing status **In production**.

**Data Access**: add the three scopes below and check that each shows the "sensitive" marker (the Console is the authority on classification). Enabled APIs: Google Tasks API, Google Calendar API, People API.

Publish branding first; Google only accepts the data-access request once branding is published.

## 4. Scope justifications

The Console's Data Access page has one justification box for all three scopes, limited to 1,000 characters. Paste this:

```text
tasks: Voilà is a macOS task panel for Google Tasks. The user lists, creates, renames, completes, reorders, reschedules and deletes tasks, and the time tracked on a task is saved in its notes. These are writes, so tasks.readonly is not enough.

calendar.events.owned: Voilà shows the day's meetings from the user's primary calendar, and a card with the guests and a Join button. In the card the user can reply Yes, Maybe or No; Voilà then patches only the user's own attendee entry. It never creates or deletes events. No read-only scope allows events.patch, and this is the narrowest scope that does.

directory.readonly: for guests in the user's own Workspace organization, the card shows their picture, job title and department, read with people.searchDirectoryPeople. That method accepts only this scope. Nothing is written.

Voilà has no backend: Google data goes only between the user's Mac and Google.
```

The longer versions below are for the reviewer's follow-up emails, if they ask for more detail.

**`https://www.googleapis.com/auth/tasks`**
> Voilà is a macOS task panel for Google Tasks. It lists the user's task lists and tasks, and lets the user create, rename, complete, reopen, reorder, reschedule and delete tasks. It also saves the time the user tracks on a task as one line in that task's notes so it syncs across their devices. All of these write to Google Tasks, so tasks.readonly is not enough.

**`https://www.googleapis.com/auth/calendar.events.owned`**
> Voilà shows the user's meetings of the day next to their tasks (Today view and menu bar timeline) and shows a card with the guests, description and a Join button when a meeting starts. In that card the user can answer the invitation with Yes, Maybe or No, with an optional note to the organizer; Voilà then updates only the user's own attendee entry (responseStatus and comment) on that event. It never creates or deletes events and changes nothing else. It works on the user's primary calendar only, which is why it asks for the owned-calendars scope rather than calendar.events or calendar. Replying needs events.patch, which no read-only scope allows (calendar.events.owned.readonly, calendar.events.freebusy), and this scope is the narrowest one events.patch accepts for the user's own calendar.

**`https://www.googleapis.com/auth/directory.readonly`**
> For a meeting's guests who belong to the user's own Google Workspace organization, Voilà shows their profile picture, job title and department in the meeting card, as Google Calendar does. It calls people.searchDirectoryPeople with the guest's email address and reads only emailAddresses, organizations and photos. This is the only scope that method accepts. Nothing is written, and the result is kept only on the user's Mac.

**If asked how data is handled**
> Voilà is a desktop app with no backend. Google user data goes only between the user's Mac and Google's APIs. The refresh token is in the macOS Keychain. Nothing is sent to the developer, no person reads the data, and it is not used for advertising or to train AI models.

### Calendar scope: the narrowest that works

Voilà reads and replies on `calendars/primary` only, so it asks for the "calendars you own" scope instead of the all-calendars ones. One scope, `calendar.events.owned`, covers both reading (`events.list`) and replying (`events.patch`), so all three permissions are asked together at sign-in. Accounts that granted the older scopes keep working.

Google recommends, but does not require, asking for a permission at the moment it is needed. A reviewer may ask why the edit permission is requested up front; the answer is that replying to invitations is a main feature of the meeting card, shown on every invitation.

## 5. Demo video

Upload to YouTube as **Unlisted** and paste the link in the form. Use a Google Workspace test account (the directory part shows nothing on a plain Gmail account) with a few tasks, one meeting with a colleague and an outside guest starting in a few minutes, and one invitation not yet answered. Record in English, with the consent screen's language (bottom left) set to English. Narration or captions help.

1. **The app (10 s).** Show `https://voila-app.dev/`, then launch a signed-out Voilà: the onboarding with the app name, what it accesses and the Privacy Policy link.
2. **Consent (30 s).** Click **Connect Google Account**. In the browser, **click the address bar and widen the window so the `client_id=` part of the URL is readable**. Show the consent screen with the name "Voilà" and the three permissions, and accept.
3. **Tasks scope (40 s).** Tasks appear. Add a task, rename it, start its timer, complete it, drag one to reorder. Open tasks.google.com to show the same changes there.
4. **Calendar read-only scope (30 s).** Open the Today view and the menu bar timeline. Let the meeting card appear; point at the title, guests, description and Join button.
5. **Directory scope (15 s).** In the card, point at a colleague's picture, job title and department.
6. **Replying (20 s).** On the unanswered invitation, click **Yes**. Show the reply filled in Voilà, then the same reply in Google Calendar.
7. **Sign out (10 s).** ⋯ → **Sign Out of Google**, and say that it revokes access.

## 6. Submit

1. Push the site changes (privacy policy dated December 5, 2026) and release a build with the in-app policy link, so the reviewer sees what the video shows.
3. Console: fill Branding, publish, wait for brand verification (minutes to 2 or 3 business days).
4. Console: Data Access → add scopes, justifications, video link → submit.
5. Answer the reviewer's emails quickly; they go to the developer contact address and the request lapses if left unanswered.
