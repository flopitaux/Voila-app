import Foundation

/// One event of the user's primary Google Calendar, as returned by the Calendar API v3.
struct GEvent: Decodable {
    struct When: Decodable {
        var dateTime: String?
        var date: String?      // all-day events
    }
    struct Person: Decodable {
        var email: String?
        var displayName: String?
        var responseStatus: String?
        var isSelf: Bool?
        var resource: Bool?    // meeting rooms

        enum CodingKeys: String, CodingKey {
            case email, displayName, responseStatus, resource
            case isSelf = "self"
        }
    }
    struct Conference: Decodable {
        struct EntryPoint: Decodable {
            var entryPointType: String?
            var uri: String?
        }
        struct Solution: Decodable { var name: String? }
        var entryPoints: [EntryPoint]?
        var conferenceSolution: Solution?
    }
    struct Attachment: Decodable {
        var title: String?
        var fileUrl: String?
        var mimeType: String?
    }

    struct ExtendedProperties: Decodable {
        /// Properties only this copy of the event has (Google calls them "private").
        var personal: [String: String]?

        enum CodingKeys: String, CodingKey { case personal = "private" }
    }
    /// The private property in which Voilà notes the colour it gave an event.
    static let colorMarker = "voilaColor"
    /// The private property that marks a focus block Voilà created.
    static let focusMarker = "voilaFocus"
    /// On a block that holds time for a task: the task's id.
    static let taskMarker = "voilaTask"
    /// On a block copied from the other Google account: the source event and what Voilà set.
    static let syncMarker = "voilaSync"
    /// "1" on every copied block, so they can be listed on their own.
    static let syncFlag = "voilaSyncBlock"

    let id: String
    var recurringEventId: String?
    var extendedProperties: ExtendedProperties?
    var summary: String?
    var description: String?
    var location: String?
    var status: String?
    var eventType: String?
    var transparency: String?   // "transparent" when the event is marked "free"
    var visibility: String?     // "private", "public"; absent for the calendar's default
    var colorId: String?   // "1"…"11" when the event has its own colour
    var htmlLink: String?
    var hangoutLink: String?
    var start: When?
    var end: When?
    var organizer: Person?
    var attendees: [Person]?
    var conferenceData: Conference?
    var attachments: [Attachment]?
}

struct CalendarError: LocalizedError {
    let status: Int
    let message: String
    /// The token doesn't carry the calendar permission (connected before it existed, or unticked).
    var isMissingScope: Bool {
        status == 403 && (message.localizedCaseInsensitiveContains("insufficient")
                          || message.localizedCaseInsensitiveContains("scope"))
    }
    /// Google is throttling or briefly unavailable: worth trying again after a pause.
    var isTransient: Bool {
        status == 429 || status == 500 || status == 503
            || (status == 403 && (message.localizedCaseInsensitiveContains("rate limit")
                                  || message.localizedCaseInsensitiveContains("quota")))
    }
    var errorDescription: String? {
        isTransient ? "Google Calendar is busy right now. Try again in a moment."
                    : "Google Calendar error \(status): \(message)"
    }
}

/// Client for the Google Calendar REST API v3 (primary calendar only). It reads events. What it
/// writes: the user's own reply to an invitation; when colouring by type is on, the colour of
/// the user's own copy of an event; and, when focus time is protected, the focus blocks it
/// creates itself (it never moves or deletes any other event).
@MainActor
final class CalendarAPI {
    private let auth: GoogleAuth
    private let base = URL(string: "https://www.googleapis.com/calendar/v3/")!

    init(auth: GoogleAuth) { self.auth = auth }

    /// The primary calendar's name as Google gives it with its events: the account's address.
    private(set) var calendarName: String?

    /// Events overlapping `from ..< to`, recurring ones expanded, ordered by start time.
    /// `privateProperty` ("key=value") keeps only the events that carry that private property.
    /// `matching` keeps the events whose title, description or guests contain that text.
    func events(from: Date, to: Date, privateProperty: String? = nil, matching: String? = nil) async throws -> [GEvent] {
        struct Page: Decodable {
            var summary: String?
            var items: [GEvent]?
            var nextPageToken: String?
        }
        var all: [GEvent] = []
        var pageToken: String?
        repeat {
            var query = [
                "timeMin": ISO8601.format(from), "timeMax": ISO8601.format(to),
                "singleEvents": "true", "orderBy": "startTime", "maxResults": "250",
            ]
            if let pageToken { query["pageToken"] = pageToken }
            if let privateProperty { query["privateExtendedProperty"] = privateProperty }
            if let matching { query["q"] = matching }
            let page = try JSONDecoder().decode(Page.self, from: await get("calendars/primary/events", query: query))
            if let summary = page.summary { calendarName = summary }
            all += page.items ?? []
            pageToken = page.nextPageToken
        } while pageToken != nil
        return all
    }

    /// Sets the user's own reply on one event (for a recurring meeting, that occurrence only), with
    /// an optional note for the organizer. Google tells the organizer, as it does from Calendar.
    func respond(eventID: String, email: String, status: String, comment: String) async throws {
        // `attendeesOmitted` changes this one guest and leaves the rest of the list as it is.
        var me: [String: Any] = ["email": email, "responseStatus": status]
        if !comment.isEmpty { me["comment"] = comment }
        let body = try JSONSerialization.data(withJSONObject: ["attendeesOmitted": true, "attendees": [me]])
        _ = try await get("calendars/primary/events/\(eventID)", query: ["sendUpdates": "all"], patch: body)
    }

    /// Sets the colour of an event (nil goes back to the calendar's colour) and notes it in a
    /// private property, so a colour set by Voilà can be told from one picked by hand. Both
    /// belong to the user's own copy of the event: guests see nothing and nobody is notified.
    func setColor(eventID: String, colorID: String?) async throws {
        let value: Any = colorID.map { $0 as Any } ?? NSNull()
        let body = try JSONSerialization.data(withJSONObject: [
            "colorId": value, "extendedProperties": ["private": [GEvent.colorMarker: value]],
        ])
        _ = try await get("calendars/primary/events/\(eventID)", query: ["sendUpdates": "none"], patch: body)
    }

    // MARK: Focus blocks

    /// `asFocusTime` makes it an event of Google's own "Focus time" type rather than a plain one.
    private func focusBody(title: String, start: Date, end: Date, asFocusTime: Bool = false) throws -> Data {
        func when(_ date: Date) -> [String: String] {
            ["dateTime": ISO8601.format(date), "timeZone": TimeZone.current.identifier]
        }
        var body: [String: Any] = [
            "summary": title, "start": when(start), "end": when(end),
            "reminders": ["useDefault": false],   // a block is not something to be reminded of
            "extendedProperties": ["private": [GEvent.focusMarker: Meeting.focusMarker(start: start, end: end, title: title)]],
        ]
        if asFocusTime {
            body["eventType"] = "focusTime"
            body["transparency"] = "opaque"   // Google requires a focus time event to be "busy"
            // Holding the time is all Voilà does: it never declines an invitation for the user.
            body["focusTimeProperties"] = ["autoDeclineMode": "declineNone"]
        }
        return try JSONSerialization.data(withJSONObject: body)
    }

    /// Set once Google refuses the "Focus time" type (it exists only on some Google Workspace
    /// plans, not on personal accounts): from then on the blocks are created as plain events.
    private var focusTimeRefused = false

    /// False once Google has refused the "Focus time" type for this account.
    var offersFocusTime: Bool { !focusTimeRefused }

    /// Creates a block of Google's "Focus time" type, or returns nil when the account doesn't
    /// have that type (nothing is created then).
    func createFocusTimeBlock(title: String, start: Date, end: Date) async throws -> GEvent? {
        guard !focusTimeRefused else { return nil }
        do {
            let body = try focusBody(title: title, start: start, end: end, asFocusTime: true)
            let made = try JSONDecoder().decode(GEvent.self, from: await get("calendars/primary/events", query: [:], patch: body, method: "POST"))
            // Accepted but made a plain event: asking again would give the same.
            if made.eventType != "focusTime" { focusTimeRefused = true }
            return made
        } catch let error as CalendarError where (error.status == 400 || error.status == 403)
                    && !error.isTransient && !error.isMissingScope {
            focusTimeRefused = true
            return nil
        }
    }

    /// Creates a block with nobody invited, marked as Voilà's. It is of Google's "Focus time"
    /// type where the account has it, and a plain event otherwise.
    func createFocusBlock(title: String, start: Date, end: Date) async throws -> GEvent {
        if let made = try await createFocusTimeBlock(title: title, start: start, end: end) { return made }
        let body = try focusBody(title: title, start: start, end: end)
        return try JSONDecoder().decode(GEvent.self, from: await get("calendars/primary/events", query: [:], patch: body, method: "POST"))
    }

    /// Moves one of Voilà's blocks to another slot.
    func moveFocusBlock(eventID: String, title: String, start: Date, end: Date) async throws -> GEvent {
        let body = try focusBody(title: title, start: start, end: end)
        return try JSONDecoder().decode(GEvent.self, from: await get("calendars/primary/events/\(eventID)", query: [:], patch: body))
    }

    // MARK: Time held for a task

    /// Creates a block with nobody invited that holds time for a task.
    func createTaskBlock(title: String, taskID: String, start: Date, end: Date) async throws -> GEvent {
        func when(_ date: Date) -> [String: String] {
            ["dateTime": ISO8601.format(date), "timeZone": TimeZone.current.identifier]
        }
        let body = try JSONSerialization.data(withJSONObject: [
            "summary": title, "start": when(start), "end": when(end),
            "extendedProperties": ["private": [GEvent.taskMarker: taskID]],
        ])
        return try JSONDecoder().decode(GEvent.self, from: await get("calendars/primary/events", query: [:], patch: body, method: "POST"))
    }

    // MARK: Blocks copied from the other account

    /// What a copied block is made of.
    struct SyncBlock {
        var source: String
        var title: String
        var start: Date
        var end: Date
        var isAllDay = false
        var isFree = false
        /// Google's visibility: "private" hides the title from everyone else, "default" follows
        /// how the calendar is shared.
        var visibility = "private"
    }

    private func syncBody(_ block: SyncBlock) throws -> Data {
        func when(_ date: Date) -> [String: Any] {
            block.isAllDay ? ["date": Meeting.dayString(date), "dateTime": NSNull(), "timeZone": NSNull()]
                : ["dateTime": ISO8601.format(date), "timeZone": TimeZone.current.identifier, "date": NSNull()]
        }
        return try JSONSerialization.data(withJSONObject: [
            "summary": block.title, "start": when(block.start), "end": when(block.end),
            "visibility": block.visibility,
            "transparency": block.isFree ? "transparent" : "opaque",
            "reminders": ["useDefault": false],
            "extendedProperties": ["private": [
                GEvent.syncMarker: Meeting.syncMarker(source: block.source, start: block.start, end: block.end, title: block.title,
                                                       allDay: block.isAllDay),
                GEvent.syncFlag: "1",
            ]],
        ])
    }

    /// Creates a block with nobody invited that stands for an event of the other account.
    func createSyncBlock(_ block: SyncBlock) async throws -> GEvent {
        try JSONDecoder().decode(GEvent.self, from: await get("calendars/primary/events", query: [:],
                                                              patch: try syncBody(block), method: "POST"))
    }

    /// Moves, renames or re-shares one of those blocks after its source event or the settings changed.
    func updateSyncBlock(eventID: String, _ block: SyncBlock) async throws -> GEvent {
        try JSONDecoder().decode(GEvent.self, from: await get("calendars/primary/events/\(eventID)", query: [:],
                                                              patch: try syncBody(block)))
    }

    func deleteEvent(eventID: String) async throws {
        _ = try await get("calendars/primary/events/\(eventID)", query: ["sendUpdates": "none"], method: "DELETE")
    }

    /// Pauses before each new try when Google throttles a request ("Rate Limit Exceeded"), as
    /// Google asks: about 1, 2 and 4 seconds, with some jitter.
    private static let backoff: [Double] = [1, 2, 4]

    private func get(_ path: String, query: [String: String], patch: Data? = nil, method: String? = nil) async throws -> Data {
        var attempt = 0
        while true {
            do {
                return try await send(path, query: query, patch: patch, method: method)
            } catch let error as CalendarError where error.isTransient && attempt < Self.backoff.count {
                try await Task.sleep(for: .seconds(Self.backoff[attempt] + Double.random(in: 0...0.5)))
                attempt += 1
            }
        }
    }

    /// `patch` is the JSON body, sent as PATCH unless `method` says otherwise (POST, DELETE).
    private func send(_ path: String, query: [String: String], patch: Data? = nil, method: String? = nil,
                      retry: Bool = true) async throws -> Data {
        var comps = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        comps.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        // "+" in a time zone offset must not be read as a space.
        comps.percentEncodedQuery = comps.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        var request = URLRequest(url: comps.url!)
        if let patch {
            request.httpMethod = "PATCH"
            request.httpBody = patch
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let method { request.httpMethod = method }
        request.setValue("Bearer \(try await auth.validAccessToken(forceRefresh: !retry))",
                         forHTTPHeaderField: "Authorization")
        let (data, response) = try await GoogleSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 && retry { return try await send(path, query: query, patch: patch, method: method, retry: false) }
        guard (200..<300).contains(status) else {
            let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])
                .flatMap { ($0["error"] as? [String: Any])?["message"] as? String }
                ?? HTTPURLResponse.localizedString(forStatusCode: status)
            throw CalendarError(status: status, message: message)
        }
        return data
    }
}
