import SwiftUI

struct FolderSelection: Identifiable {
    let target: Target
    let initial: [String]
    var id: String { target.key }
}

struct FolderBrowser: View {
    let selection: FolderSelection
    let load: (String) async throws -> [String]
    let apply: ([String]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var components = [String]()
    @State private var chosen = [String]()
    @State private var rows = [String]()
    @State private var loading = true
    @State private var failure = ""
    @State private var retry = 0

    private var path: String { components.joined(separator: "/") }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button {
                    components.removeLast()
                } label: {
                    Image(systemName: "chevron.backward")
                }.help(String(localized: "Übergeordneter Ordner")).disabled(components.isEmpty || loading)
                Label(([selection.target.share] + components).joined(separator: " › "), systemImage: "folder")
                    .lineLimit(1).truncationMode(.head)
                Spacer()
            }.padding()
            Divider()
            List(rows, id: \.self) { name in
                let child = (components + [name]).joined(separator: "/")
                HStack {
                    Toggle(
                        name,
                        isOn: Binding(
                            get: { chosen.contains(child) },
                            set: { enabled in
                                chosen.removeAll { $0 == child }
                                if enabled { chosen.append(child) }
                            })
                    ).labelsHidden().toggleStyle(.checkbox)
                    Button {
                        loading = true
                        components.append(name)
                    } label: {
                        HStack {
                            Label(name, systemImage: "folder.fill").lineLimit(1)
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(.secondary)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }.padding(.vertical, 4)
            }.disabled(loading).listStyle(.inset).overlay {
                if loading {
                    ProgressView().controlSize(.small)
                } else if !failure.isEmpty {
                    VStack {
                        Text(failure)
                        Button(String(localized: "Erneut versuchen")) { retry += 1 }
                    }.padding()
                } else if rows.isEmpty {
                    Text(String(localized: "Keine Unterordner")).foregroundStyle(.secondary)
                }
            }
            Divider()
            HStack {
                Text(String(localized: "\(chosen.count) ausgewählt")).foregroundStyle(.secondary)
                Spacer()
                Button(String(localized: "Abbrechen")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(String(localized: "Übernehmen")) {
                    apply(chosen)
                    dismiss()
                }.keyboardShortcut(.defaultAction)
            }.padding()
        }.frame(width: 490, height: 390)
            .onAppear { chosen = selection.initial }
            .task(id: "\(retry):\(path)") {
                let current = path
                rows = []
                loading = true
                failure = ""
                do {
                    let names = try await load(current)
                    try Task.checkCancellation()
                    guard path == current else { return }
                    rows = names
                } catch {
                    guard !Task.isCancelled, path == current else { return }
                    failure = error.localizedDescription
                }
                loading = false
            }
    }
}
