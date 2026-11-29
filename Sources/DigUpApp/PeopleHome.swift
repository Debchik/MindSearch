import AppKit
import DigUpKit
import SwiftUI

/// The normal search home becomes a lightweight review game while the semantic
/// backfill runs. No model inference takes place in the app process.
struct PeopleHome: View {
    let app: AppController
    let search: SearchModel
    @State private var snapshot = PeopleSnapshot()
    @State private var enabled = false
    @State private var ready = false
    @State private var name = ""
    @State private var reviewed = 0
    @State private var affected = 0
    @State private var edit: PeopleGroup?
    @State private var showDirectory = false
    @State private var includeIgnored = false
    @State private var error = ""
    @State private var busy = false

    private var directory: URL { app.model.settings.indexDirectory }
    private var question: PeopleGroup? {
        snapshot.groups.first { $0.status == "unknown" && $0.reviewAfter <= Date().timeIntervalSince1970 }
    }
    private var queue: Int { snapshot.groups.filter { $0.status == "unknown" && $0.reviewAfter <= Date().timeIntervalSince1970 }.count }
    private var named: Int { snapshot.groups.filter { $0.status == "named" }.count }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Your people").font(.system(size: 27, weight: .bold))
                        Text("Find memories by the people in them. Everything stays on this Mac.")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Add folders…") { app.chooseFolders() }
                    Button(showDirectory ? "Review game" : "Manage people") { showDirectory.toggle() }
                        .disabled(!enabled)
                }
                if !enabled {
                    GroupBox {
                        VStack(alignment: .leading, spacing: 12) {
                            Label("People search is optional", systemImage: "person.crop.circle.badge.checkmark")
                                .font(.headline)
                            Text("Enable only for a personal library you have permission to process. Faces are grouped locally; no online identity lookup. Names come from you. Crops and vectors are saved in the local index.")
                                .foregroundStyle(.secondary)
                            Button("Enable local face grouping") { changeEnabled(true) }
                                .buttonStyle(.borderedProminent).disabled(!ready)
                            if !ready { Text("Run scripts/people-mac.sh to install the local worker.").font(.caption) }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(10)
                    }
                } else {
                    progressCard
                    if showDirectory { directoryView }
                    else { game }
                    HStack {
                        Text("Try a name alone, or person:\"Name\" dancing. Video results match nearby scenes, not necessarily the person's own action.")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Pause people feature") { changeEnabled(false) }.controlSize(.small)
                    }
                    Text("Pausing hides people search and stops new face work; existing labels and vectors stay in this index.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !error.isEmpty { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            }
            .padding(24)
            .frame(maxWidth: 840)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .task {
            while !Task.isCancelled {
                await refresh()
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .sheet(item: $edit) { group in
            PeopleEditor(directory: directory, group: group, groups: snapshot.groups) {
                Task { await refresh() }
            }
        }
    }

    private var progressCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(phaseTitle, systemImage: snapshot.phase == "ready" ? "checkmark.circle" : "person.2")
                    .font(.headline)
                Spacer()
                Text("\(named) named · \(queue) questions").font(.caption).foregroundStyle(.secondary)
            }
            if snapshot.phase == "faces", snapshot.total > 0 {
                ProgressView(value: Double(snapshot.done), total: Double(snapshot.total))
                Text("\(snapshot.done) / \(snapshot.total) media files checked").font(.caption)
            } else if snapshot.phase == "clustering" {
                ProgressView()
            }
            if snapshot.phase == "ready" {
                Text("Face pass complete. You can label people while the normal index continues.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if snapshot.errors > 0 {
                Text("\(snapshot.errors) face-pass errors. Some media may not be covered. \(snapshot.message)")
                    .font(.caption).foregroundStyle(.orange).textSelection(.enabled)
            } else if !snapshot.message.isEmpty {
                Text(snapshot.message).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.primary.opacity(0.045)))
    }

    private var phaseTitle: String {
        switch snapshot.phase {
        case "faces": "Step 1 · Finding faces"
        case "clustering": "Step 1 · Grouping similar faces"
        case "ready": "Step 2 · Search and review"
        case "error": "People pass needs attention"
        case "paused": "People pass paused"
        default: "Waiting for the face pass"
        }
    }

    private var game: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Who is this?").font(.title2.bold())
                    Text("Largest unreviewed group first. Check the examples before naming it.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing) {
                    Text("\(reviewed) answers").font(.headline.monospacedDigit())
                    Text("\(affected) face observations reviewed").font(.caption).foregroundStyle(.secondary)
                }
            }
            if let group = question, snapshot.phase == "ready" {
                HStack(spacing: 10) {
                    ForEach(Array(group.thumbnails.enumerated()), id: \.offset) { _, bytes in
                        FaceCrop(data: bytes, size: 98)
                    }
                    Spacer(minLength: 0)
                    VStack(alignment: .trailing) {
                        Text("\(group.count)").font(.title.bold().monospacedDigit())
                        Text("faces · \(group.files) files").font(.caption).foregroundStyle(.secondary)
                    }
                }
                HStack {
                    TextField("Name or nickname", text: $name)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { if !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { answer(group, "named") } }
                    Button("Name group") { answer(group, "named") }
                        .buttonStyle(.borderedProminent)
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || busy)
                }
                HStack {
                    Button("Stranger — don't ask again") { answer(group, "ignored") }.disabled(busy)
                    Button("Ask tomorrow") { answer(group, "skip") }.disabled(busy)
                    Spacer()
                    Button("Check / correct faces…") { edit = group }
                }
            } else {
                ContentUnavailableView(
                    snapshot.phase == "ready" ? "You're caught up" : "Preparing questions",
                    systemImage: snapshot.phase == "ready" ? "checkmark.seal" : "person.crop.circle.badge.questionmark",
                    description: Text(snapshot.phase == "ready"
                        ? "New questions appear after another folder scan, or when skipped groups return."
                        : "The first set appears when the face pass and grouping finish."))
                    .frame(height: 150)
            }
        }
        .padding(18)
        .background(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.primary.opacity(0.13)))
    }

    private var directoryView: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Edit people and groups").font(.title2.bold())
                Spacer()
                Toggle("Show strangers", isOn: $includeIgnored).toggleStyle(.switch).controlSize(.small)
            }
            LazyVStack(spacing: 6) {
                ForEach(snapshot.groups.filter { includeIgnored || $0.status != "ignored" }) { group in
                    HStack {
                        FaceCrop(data: group.thumbnails.first, size: 44)
                        VStack(alignment: .leading) {
                            Text(group.name ?? (group.status == "ignored" ? "Stranger #\(group.id)" : "Unknown #\(group.id)"))
                                .font(.headline)
                            Text("\(group.count) faces · \(group.files) files · \(group.status)").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let name = group.name, group.status == "named" {
                            Button("Find") { search.query = "person:\"\(name.replacingOccurrences(of: "\"", with: ""))\"" }
                        }
                        Button("Edit") { edit = group }
                    }.padding(8)
                }
            }
        }
    }

    private func refresh() async {
        let dir = directory
        ready = PeopleStore.available(dir)
        enabled = PeopleStore.enabled(dir)
        do {
            let fresh = try await Task.detached(priority: .utility) { try PeopleStore.snapshot(dir) }.value
            if fresh.groups.first(where: { $0.status == "unknown" && $0.reviewAfter <= Date().timeIntervalSince1970 })?.id != question?.id { name = "" }
            snapshot = fresh
        } catch { self.error = error.localizedDescription }
    }

    private func changeEnabled(_ on: Bool) {
        do {
            try PeopleStore.setEnabled(on, directory: directory)
            enabled = on
            app.engine.peoplePreferenceChanged()
        } catch { self.error = error.localizedDescription }
    }

    private func answer(_ group: PeopleGroup, _ status: String) {
        guard !busy else { return }
        busy = true
        let dir = directory, label = name
        Task {
            defer { busy = false }
            do {
                try await Task.detached(priority: .utility) {
                    if status == "skip" { try PeopleStore.snooze(dir, group: group.id) }
                    else { try PeopleStore.label(dir, group: group.id, name: label, status: status) }
                }.value
                reviewed += 1
                if status != "skip" { affected += group.count }
                name = ""
                await refresh()
            } catch { self.error = error.localizedDescription }
        }
    }
}

private struct FaceCrop: View {
    let data: Data?
    let size: CGFloat
    var body: some View {
        Group {
            if let data, let image = NSImage(data: data) {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "person.crop.square").resizable().scaledToFit().padding(8).foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .background(Color.primary.opacity(0.05))
        .clipShape(RoundedRectangle(cornerRadius: 9))
    }
}

private struct PeopleEditor: View {
    let directory: URL
    let group: PeopleGroup
    let groups: [PeopleGroup]
    let changed: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var faces: [PeopleFace] = []
    @State private var selection = Set<Int64>()
    @State private var offset = 0
    @State private var target: Int64 = 0
    @State private var error = ""
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Correct a person").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("Review individual crops. Select incorrect faces and move them to another person, or split them into a new unknown group.")
                .foregroundStyle(.secondary)
            HStack {
                TextField("Name", text: $name).textFieldStyle(.roundedBorder)
                Button("Save name") { perform { try PeopleStore.label(directory, group: group.id, name: name, status: "named") } }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || busy)
                Button("Mark stranger") { perform { try PeopleStore.label(directory, group: group.id, name: nil, status: "ignored") } }.disabled(busy)
                Button("Return to questions") { perform { try PeopleStore.label(directory, group: group.id, name: nil, status: "unknown") } }.disabled(busy)
            }
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.adaptive(minimum: 105), spacing: 10), count: 1), spacing: 10) {
                    ForEach(faces) { face in
                        VStack(spacing: 5) {
                            Button {
                                if selection.contains(face.id) { selection.remove(face.id) } else { selection.insert(face.id) }
                            } label: {
                                FaceCrop(data: face.thumb, size: 92)
                                    .overlay(alignment: .topTrailing) {
                                        Image(systemName: selection.contains(face.id) ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(selection.contains(face.id) ? Color.accentColor : Color.white)
                                            .padding(4)
                                    }
                            }.buttonStyle(.plain)
                            Text(URL(fileURLWithPath: face.path).lastPathComponent).lineLimit(1).font(.caption2)
                            Text(face.manual ? "Reviewed" : "Suggested").font(.caption2).foregroundStyle(.secondary)
                            Button("Reveal") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: face.path)]) }
                                .buttonStyle(.link).font(.caption)
                        }
                    }
                }
            }.frame(maxHeight: .infinity)
            HStack {
                Button("Previous") { offset = max(0, offset - 60); load() }.disabled(offset == 0 || busy)
                Text("Page \(offset / 60 + 1) · \(selection.count) selected")
                Button("Next") { offset += 60; load() }.disabled(faces.count < 60 || busy)
                Spacer()
                Button("Select page") { selection.formUnion(faces.map(\.id)) }
                Button("Clear") { selection.removeAll() }
            }.font(.caption)
            Divider()
            HStack {
                Picker("Move to", selection: $target) {
                    Text("New unknown group").tag(Int64(0))
                    ForEach(groups.filter { $0.id != group.id }) { other in
                        Text(other.name ?? "\(other.status) #\(other.id)").tag(other.id)
                    }
                }.frame(maxWidth: 260)
                Button("Move selected") {
                    perform { try PeopleStore.move(directory, from: group.id, faces: Array(selection), to: target == 0 ? nil : target) }
                }.disabled(selection.isEmpty || busy)
                Button("Merge whole group") {
                    perform { try PeopleStore.merge(directory, from: group.id, into: target) }
                }.disabled(target == 0 || busy)
            }
            if !error.isEmpty { Text(error).foregroundStyle(.red).textSelection(.enabled) }
        }
        .padding(24)
        .frame(width: 760, height: 560)
        .onAppear { name = group.name ?? ""; load() }
    }

    private func load() {
        let dir = directory, id = group.id, page = offset
        Task {
            do {
                let rows = try await Task.detached(priority: .utility) { try PeopleStore.faces(dir, group: id, offset: page) }.value
                if page == offset { faces = rows }
            } catch { self.error = error.localizedDescription }
        }
    }

    // Writes are tiny and transactional. The UI does not run any face inference.
    private func perform(_ action: () throws -> Void) {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do { try action(); changed(); dismiss() }
        catch { self.error = error.localizedDescription }
    }
}
