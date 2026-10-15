import SwiftUI
import UniformTypeIdentifiers

@MainActor
package struct LUTToggle: View {
    @ObservedObject var library: LUTLibraryController

    package var body: some View {
        Toggle(isOn: Binding(get: { library.state.enabled }, set: { library.setEnabled($0) })) {
            Label(L10n.string(.lutEnabled), systemImage: "camera.filters")
        }
        .toggleStyle(.button)
        .disabled(library.state.selectedID == nil || library.isBusy)
        .help(L10n.string(.lutEnabled))
    }
}

@MainActor
package struct LUTPickerButton: View {
    @ObservedObject var library: LUTLibraryController
    @Binding var isChoosing: Bool
    @Binding var isManaging: Bool

    package var body: some View {
        Button {
            isChoosing = true
        } label: {
            HStack(spacing: 6) {
                if library.isBusy {
                    ProgressView()
                        .controlSize(.mini)
                }
                Text(verbatim: library.state.entries.first { $0.id == library.state.selectedID }?.label ?? L10n.string(.lutSelect))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: 220)
        }
        .help(L10n.string(.lutSelect))
        .popover(isPresented: $isChoosing) {
            LUTSelectionView(library: library) {
                isChoosing = false
            } manage: {
                isChoosing = false
                isManaging = true
            }
        }
        .sheet(isPresented: $isManaging) {
            LUTLibraryView(library: library)
        }
    }
}

@MainActor
private struct LUTSelectionView: View {
    @ObservedObject var library: LUTLibraryController
    var close: () -> Void
    var manage: () -> Void
    @State private var search = ""

    var body: some View {
        VStack(alignment: .leading) {
            TextField(L10n.string(.lutSearch), text: $search)

            List {
                ForEach(library.matchingEntries(search)) { entry in
                    Button {
                        library.select(entry.id)
                        close()
                    } label: {
                        HStack {
                            Text(verbatim: entry.label)
                            Spacer()
                            if library.state.selectedID == entry.id {
                                Image(systemName: "checkmark")
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(library.isBusy)
                }
            }

            if library.state.entries.isEmpty {
                Text(verbatim: L10n.string(.lutEmpty))
            }

            HStack {
                Spacer()
                Button(L10n.string(.lutManage), action: manage)
            }
        }
        .padding()
        .frame(width: 360, height: 320)
    }
}

@MainActor
private struct LUTLibraryView: View {
    @ObservedObject var library: LUTLibraryController
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: L10n.string(.lutManage))
                .font(.title2)
            Text(verbatim: L10n.string(.lutHint))
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                Button(L10n.string(.lutImportFiles)) {
                    selectImport(folder: false)
                }
                Button(L10n.string(.lutImportFolder)) {
                    selectImport(folder: true)
                }
                if library.isBusy {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .disabled(library.isBusy)

            TextField(L10n.string(.lutSearch), text: $search)

            List {
                ForEach(library.matchingEntries(search)) { entry in
                    HStack {
                        Text(verbatim: entry.label)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button(L10n.string(.lutDelete), role: .destructive) {
                            library.remove(entry)
                        }
                        .disabled(library.isBusy)
                    }
                }
            }

            if library.state.entries.isEmpty {
                Text(verbatim: L10n.string(.lutEmpty))
                    .foregroundStyle(.secondary)
            }

            if let message = library.message {
                ScrollView {
                    Text(verbatim: message)
                        .font(.caption)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 100)
            }

            HStack {
                Spacer()
                Button(L10n.string(.lutDone)) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 560, height: 480)
    }

    private func selectImport(folder: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = folder
        panel.canChooseFiles = !folder
        panel.allowsMultipleSelection = true
        if !folder {
            panel.allowedContentTypes = [UTType(filenameExtension: "cube") ?? .data]
        }
        if panel.runModal() == .OK {
            library.importFiles(panel.urls)
        }
    }
}
