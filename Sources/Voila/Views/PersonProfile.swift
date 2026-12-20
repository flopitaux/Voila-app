import SwiftUI

/// What opens when a guest's name is clicked on the meeting card: who they are, their local
/// time, and the last meetings you had together. For a colleague, also where they sit in the
/// organization: their managers up to the top, and the people who report to them.
struct PersonProfile: View {
    var directory: DirectoryStore
    /// Who was clicked; the profile then follows the names clicked inside it.
    @State var email: String
    var fallbackName: String
    var isInternal: Bool
    /// The user's own profile: no "meetings together" to list.
    var isSelf = false
    /// An outside guest's LinkedIn people search, when one can be made.
    var linkedIn: URL? = nil

    @State private var trail: [String] = []
    @State private var meetings: [Meeting]?
    @State private var showsAllReports = false

    private var profile: DirectoryStore.Profile? { directory.profile(for: email) }

    /// Fixed text colours: the system's own are blended with what is behind a popover.
    private static let ink = Color(nsColor: NSColor(name: "VoilaProfileInk") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 0.95, alpha: 1) : NSColor(white: 0.10, alpha: 1)
    })
    private static let soft = Color(nsColor: NSColor(name: "VoilaProfileSoft") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 0.68, alpha: 1) : NSColor(white: 0.36, alpha: 1)
    })

    var body: some View {
        let profile = self.profile
        VStack(alignment: .leading, spacing: 14) {
            header(profile)
            if isInternal {
                if let profile {
                    organization(profile)
                } else {
                    note(directory.org.isEmpty ? "Your organization's directory isn't loaded yet."
                                               : "Not found in your organization's directory.")
                }
            }
            // Meetings "together" only mean something for someone else.
            if !isSelf || !trail.isEmpty {
                if AgendaStore.shared.isOn {
                    box("To Raise at Your Next Meeting") { AgendaList(email: email, soft: Self.soft) }
                }
                recent
            }
        }
        .padding(16)
        .frame(width: 340, alignment: .leading)
        .font(.voila(13))
        .foregroundStyle(Self.ink)
        // Opaque, like the card it opens from: a popover's own frosted background washes the
        // text out. The colour reaches past the edges so the arrow is filled too.
        .background(Theme.background.padding(-80))
        .task(id: email) {
            meetings = nil
            showsAllReports = false
            meetings = await directory.recentMeetings(with: email)
        }
    }

    // MARK: Header

    private func header(_ profile: DirectoryStore.Profile?) -> some View {
        HStack(alignment: .top, spacing: 11) {
            if !trail.isEmpty {
                Button { email = trail.removeLast() } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(.plain).foregroundStyle(Self.soft).padding(.top, 12).help("Back")
            }
            Avatar(name: profile?.name ?? fallbackName, photo: directory.photo(for: email), size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(profile?.name ?? fallbackName).font(.voila(15, .bold)).lineLimit(1)
                if let title = profile?.title ?? directory.title(for: email) {
                    Text(title).foregroundStyle(Self.soft).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
                if let place = placeLine(profile) {
                    Text(place).font(.voila(12)).foregroundStyle(Self.soft).lineLimit(1).padding(.top, 2)
                }
                if !isInternal, trail.isEmpty {
                    // An outside guest: their company, as their address gives it, and how to reach them.
                    if let company = email.split(separator: "@").last {
                        Label(String(company), systemImage: "building.2").foregroundStyle(Self.soft).lineLimit(1)
                    }
                    Button {
                        // The address comes from the event: built as a path, so nothing in it
                        // can add headers to the message, and an odd one opens nothing.
                        var mail = URLComponents()
                        mail.scheme = "mailto"
                        mail.path = email
                        if let url = mail.url { NSWorkspace.shared.open(url) }
                    } label: {
                        Label(email, systemImage: "envelope").lineLimit(1).truncationMode(.middle)
                    }
                    .buttonStyle(.plain).pointerStyle(.link).foregroundStyle(Theme.tint2Text).help("Write to \(email)")
                    if let linkedIn {
                        Button { NSWorkspace.shared.open(linkedIn) } label: {
                            HStack(spacing: 5) { LinkedInIcon(size: 16); Text("Find on LinkedIn") }
                        }
                        .buttonStyle(.plain).pointerStyle(.link).foregroundStyle(Theme.tint2Text).padding(.top, 2)
                    }
                }
            }
        }
    }

    /// "🇮🇳 22:41 local time · Bangalore": the flag, the time it is for them, and the place.
    private func placeLine(_ profile: DirectoryStore.Profile?) -> String? {
        var parts: [String] = []
        if let profile, let zone = directory.timeZone(of: profile) {
            var format = Date.FormatStyle(date: .omitted, time: .shortened)
            format.timeZone = zone
            var line = "\(Date.now.formatted(format)) local time"
            if zone.secondsFromGMT() != TimeZone.current.secondsFromGMT() {
                let hours = Double(zone.secondsFromGMT() - TimeZone.current.secondsFromGMT()) / 3600
                line += " (\(hours > 0 ? "+" : "−")\(abs(hours).formatted(.number.precision(.fractionLength(0...1))))h)"
            }
            parts.append(line)
        }
        if let place = profile?.place { parts.append(place) }
        guard !parts.isEmpty || directory.flag(for: email) != nil else { return nil }
        return ([directory.flag(for: email)].compactMap(\.self) + [parts.joined(separator: " · ")])
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    // MARK: Organization

    @ViewBuilder private func organization(_ profile: DirectoryStore.Profile) -> some View {
        let managers = directory.managers(of: profile)
        let reports = directory.reports(of: profile)
        if !managers.isEmpty {
            box("Managers") {
                // From the top down, each level a step to the right, ending with the person.
                ForEach(Array(managers.enumerated()), id: \.offset) { level, manager in
                    person(manager, indent: level)
                }
                HStack(spacing: 8) {
                    Image(systemName: "arrow.turn.down.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Self.soft)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(profile.name).font(.voila(13, .semibold)).lineLimit(1)
                        if let title = profile.title { Text(title).font(.voila(11)).foregroundStyle(Self.soft).lineLimit(1) }
                    }
                }
                .padding(.leading, CGFloat(min(managers.count, 6)) * 12)
            }
        }
        if !reports.isEmpty {
            box("Reports · \(reports.count)") {
                ForEach(showsAllReports ? reports : Array(reports.prefix(6)), id: \.email) { person($0, indent: 0) }
                if reports.count > 6, !showsAllReports {
                    Button("Show all \(reports.count)") { showsAllReports = true }
                        .buttonStyle(.plain).font(.voila(12)).foregroundStyle(Theme.tint)
                }
            }
        }
        if managers.isEmpty, reports.isEmpty {
            note("Their profile names no manager and nobody reports to them.")
        }
    }

    /// One person of the organization: click to see their own profile.
    private func person(_ other: DirectoryStore.Profile, indent: Int) -> some View {
        Button {
            trail.append(email)
            email = other.email
        } label: {
            HStack(spacing: 8) {
                Avatar(name: other.name, photo: other.photo.flatMap(URL.init(string:)), size: 26)
                VStack(alignment: .leading, spacing: 0) {
                    Text([LocationFlag.flag(country: other.country ?? ""), other.name].compactMap(\.self).joined(separator: " "))
                        .lineLimit(1)
                    if let title = other.title { Text(title).font(.voila(11)).foregroundStyle(Self.soft).lineLimit(1) }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .padding(.leading, CGFloat(min(indent, 6)) * 12)
    }

    // MARK: Recent meetings

    @ViewBuilder private var recent: some View {
        box(isInternal ? "Recent Meetings Together" : "Last Meetings Together") {
            if let meetings {
                if meetings.isEmpty {
                    note("None in the last three months.")
                } else {
                    ForEach(meetings, id: \.occurrenceKey) { meeting in
                        Button {
                            if let url = meeting.calendarURL { NSWorkspace.shared.open(url) }
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(meeting.title).lineLimit(1)
                                Spacer(minLength: 4)
                                Text(meeting.start.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                                    .font(.voila(11)).foregroundStyle(Self.soft).fixedSize()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .pointerStyle(meeting.calendarURL == nil ? .default : .link)
                        .help(meeting.calendarURL == nil ? meeting.title : "Open in Google Calendar")
                    }
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
    }

    // MARK: Pieces

    private func box(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.voila(12, .semibold))
            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.cardStroke))
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.voila(12)).foregroundStyle(Self.soft).fixedSize(horizontal: false, vertical: true)
    }
}

/// A guest's name on the meeting card: a click opens their profile.
struct PersonName: View {
    var member: Meeting.Attendee
    var directory: DirectoryStore?
    @State private var showsProfile = false

    var body: some View {
        if let directory, let email = member.email {
            // Your own line carries your name as the directory has it, marked "(you)".
            let own = member.isSelf ? (directory.profile(for: email)?.name ?? member.listedName) : nil
            let name = own ?? member.name
            Button { showsProfile = true } label: {
                if own != nil, name != "You" { Text(name) + Text(" (you)").foregroundStyle(Theme.soft) } else { Text(name) }
            }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .help(member.isSelf ? "Show your profile" : "Show \(name)'s profile")
                .popover(isPresented: $showsProfile, arrowEdge: .trailing) {
                    PersonProfile(directory: directory, email: email.lowercased(), fallbackName: name,
                                  isInternal: !member.isExternal, isSelf: member.isSelf, linkedIn: member.isExternal ? member.linkedInSearchURL : nil)
                }
        } else {
            Text(member.name)
        }
    }
}
