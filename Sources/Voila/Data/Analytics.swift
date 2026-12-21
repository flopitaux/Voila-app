import Foundation
import os

/// Anonymous usage counts, sent to PostHog (US cloud): which features are used, on which version.
///
/// What is sent: an event name ("task_completed"), a few fixed words or numbers about it (which
/// column, yes/no), the app and macOS versions, and a random ID made on this Mac. Never a task or
/// meeting title, a name, an email address, a note, a link, or anything else read from Google.
/// Every value passes through `Value`, which has no case for free text, so a title can't be sent
/// by mistake. On unless turned off in Settings ▸ General ▸ Privacy; nothing is sent in a build
/// without a project key, nor on demo data.
enum Analytics {
    /// What may go with an event: a yes/no, a number, or one of a few fixed words.
    enum Value {
        case flag(Bool)
        case count(Int)
        case word(StaticString)

        fileprivate var json: Any {
            switch self {
            case .flag(let value): value
            case .count(let value): value
            case .word(let value): "\(value)"
            }
        }
    }

    private static let offKey = "analyticsOff"
    private static let idKey = "analyticsID"
    private static let endpoint = URL(string: "https://us.i.posthog.com/batch/")!

    /// The project key, written into Info.plist by scripts/build.sh from PostHogKey.txt. Empty: off.
    private static let key: String = {
        let key = (Bundle.main.object(forInfoDictionaryKey: "PostHogKey") as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return key.hasPrefix("phc_") ? key : ""
    }()
    private static let isDemo = ProcessInfo.processInfo.environment["VOILA_DEMO"] == "1"
    /// VOILA_ANALYTICS_PRINT=1 prints what would be sent instead of sending it (debug builds).
    private static let prints: Bool = {
        #if DEBUG
        ProcessInfo.processInfo.environment["VOILA_ANALYTICS_PRINT"] == "1"
        #else
        false
        #endif
    }()

    static var isAvailable: Bool { !key.isEmpty || prints }
    static var isOn: Bool { !UserDefaults.standard.bool(forKey: offKey) }

    /// Turning it off drops what is waiting and forgets this Mac's ID; back on makes a new one.
    static func setOn(_ on: Bool) {
        if on {
            UserDefaults.standard.removeObject(forKey: offKey)
            track("analytics_turned_on")
        } else {
            queue.withLock { $0.removeAll() }
            UserDefaults.standard.set(true, forKey: offKey)
            UserDefaults.standard.removeObject(forKey: idKey)
        }
    }

    /// A random ID for this installation: it says "the same Mac as before", and nothing else.
    private static var installID: String {
        if let id = UserDefaults.standard.string(forKey: idKey) { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: idKey)
        return id
    }

    private static let queue = OSAllocatedUnfairLock(initialState: [[String: Any]]())
    private static let timestamp = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let common: [String: Any] = [
        "app_version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
        "app_build": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
        "os_version": {
            let v = ProcessInfo.processInfo.operatingSystemVersion
            return "\(v.majorVersion).\(v.minorVersion)"
        }(),
        "$lib": "voila-mac",
        // No person profile, and no location worked out from the address the request comes from.
        "$process_person_profile": false,
        "$geoip_disable": true,
    ]

    static func track(_ event: StaticString, _ properties: [String: Value] = [:]) {
        guard isAvailable, isOn, !isDemo || prints else { return }
        let id = installID
        var all = common
        for (name, value) in properties { all[name] = value.json }
        all["distinct_id"] = id
        let item: [String: Any] = ["event": "\(event)", "distinct_id": id, "properties": all,
                                   "timestamp": Date().formatted(timestamp)]
        let waiting = queue.withLock { items -> Int in
            if items.count < 200 { items.append(item) }   // offline for long: keep the first ones
            return items.count
        }
        if waiting >= 20 || prints { flush(); return }
        // Sent a few seconds later, so several events in a row go together and little is lost on quit.
        let alreadyPlanned = planned.withLock { planned -> Bool in
            defer { planned = true }
            return planned
        }
        if !alreadyPlanned {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5) {
                planned.withLock { $0 = false }
                flush()
            }
        }
    }
    private static let planned = OSAllocatedUnfairLock(initialState: false)
    private static let log = Logger(subsystem: "com.lopitaux.Voila", category: "analytics")

    /// Sends what is waiting: five seconds after an event, every minute, and when the app quits.
    static func flush() {
        let batch = queue.withLock { items -> [[String: Any]] in
            defer { items.removeAll() }
            return items
        }
        guard !batch.isEmpty else { return }
        guard let body = try? JSONSerialization.data(withJSONObject: ["api_key": prints ? "phc_print" : key, "batch": batch],
                                                     options: prints ? [.prettyPrinted, .sortedKeys] : []) else { return }
        if prints {
            FileHandle.standardError.write(Data("ANALYTICS ".utf8) + body + Data("\n".utf8))
            return
        }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        request.timeoutInterval = 15
        // Lost when offline: these are counts, not worth keeping on disk.
        let count = batch.count
        session.dataTask(with: request) { _, response, error in
            // Counts and status only, for diagnosis: log show --predicate 'category == "analytics"'
            if let error { log.notice("send failed: \(error.localizedDescription, privacy: .public)") }
            else { log.notice("sent \(count) events, HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)") }
        }.resume()
    }

    /// No cookies, no cache, nothing kept between requests.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()
}
