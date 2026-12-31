import SwiftUI

/// Folder names plus the two ways to file a meeting. Nothing here deletes.
struct MeetingFolderActions {
    let names: [String]
    let assign: (UUID, String?) -> Void
    let create: (UUID) -> Void
}

/// Menu items that file one meeting, for the document's chip and a row's right-click.
struct MeetingFolderMenu: View {
    let record: MeetingRecord
    let folders: MeetingFolderActions
    var body: some View {
        ForEach(folders.names, id: \.self) { name in
            Toggle(name, isOn: Binding(get: { record.folder == name }, set: { _ in folders.assign(record.id, name) }))
        }
        if !folders.names.isEmpty { Divider() }
        Button("New folder…") { folders.create(record.id) }
        if record.folder != nil {
            Button("Remove from folder") { folders.assign(record.id, nil) }
        }
    }
}

/// A row's leading tile: up to four speakers' initials, or the meeting's kind
/// when no voices are labelled yet.
struct MeetingSpeakerTile: View {
    let record: MeetingRecord
    var body: some View {
        let speakers = Array(record.speakers.prefix(4))
        Group {
            if speakers.isEmpty {
                Image(systemName: record.mode == .file ? "waveform" : "doc.text")
                    .font(.system(size: 14)).foregroundStyle(W.slate)
            } else {
                VStack(spacing: 2) {
                    ForEach(Array(stride(from: 0, to: speakers.count, by: 2)), id: \.self) { start in
                        HStack(spacing: 2) {
                            ForEach(speakers[start..<min(start + 2, speakers.count)], id: \.self) { speaker in
                                MeetingSpeakerInitial(record: record, speaker: speaker, size: speakers.count == 1 ? 26 : 15)
                            }
                        }
                    }
                }
            }
        }
        .frame(width: 36, height: 36)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(speakers.isEmpty ? W.line : .clear))
        .accessibilityHidden(true)
    }
}

/// One speaker's initial in that speaker's color; the number when unnamed.
struct MeetingSpeakerInitial: View {
    let record: MeetingRecord
    let speaker: String
    let size: CGFloat
    var body: some View {
        let named = !(record.speakerNames[speaker] ?? "").trimmingCharacters(in: .whitespaces).isEmpty
        let name = record.speakerName(speaker).trimmingCharacters(in: .whitespaces)
        let color = MeetingSpeakerColor.color(speaker, in: record)
        Text(named ? name.prefix(1).uppercased() : String(name.split(separator: " ").last ?? ""))
            .font(WFont.ui(size * 0.58, .semibold)).foregroundStyle(color)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous).fill(color.opacity(0.14)))
            .accessibilityHidden(true)
    }
}

/// The compact preview beside the list. It only shows what is saved.
struct MeetingInspector: View {
    let record: MeetingRecord
    let open: () -> Void
    var body: some View {
        let overview = record.claims.filter { $0.section == .overview }.map(\.text).joined(separator: " ")
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 7) {
                Text(record.title).font(WFont.documentTitle(21)).foregroundStyle(W.ink).lineLimit(3)
                Text("\(record.createdAt.formatted(date: .abbreviated, time: .shortened)) · \(meetingDuration(record.duration))")
                    .wUI(12.5).foregroundStyle(W.slate)
                if let folder = record.folder {
                    Label(folder, systemImage: "folder").font(WFont.ui(12.5)).foregroundStyle(W.slate).lineLimit(1)
                }
            }
            if !record.speakers.isEmpty {
                section("Attendees") {
                    ForEach(record.speakers.prefix(4), id: \.self) { speaker in
                        HStack(spacing: 9) {
                            MeetingSpeakerInitial(record: record, speaker: speaker, size: 22)
                            Text(record.speakerName(speaker)).wUI(13).foregroundStyle(W.ink).lineLimit(1)
                        }
                    }
                    if record.speakers.count > 4 {
                        Text("+\(record.speakers.count - 4) more").wUI(12).foregroundStyle(W.slate)
                    }
                }
            }
            section("Overview") {
                Text(overview.isEmpty ? "No summary yet" : overview)
                    .wUI(13).foregroundStyle(overview.isEmpty ? W.slate : W.ink).lineSpacing(4).lineLimit(7)
            }
            Button("Open", action: open).buttonStyle(SecondaryButtonStyle()).accessibilityLabel("Open \(record.title)")
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(W.mist))
        .accessibilityElement(children: .contain).accessibilityLabel("Meeting preview")
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).wUI(12, .semibold).foregroundStyle(W.slate)
            content()
        }
    }
}
