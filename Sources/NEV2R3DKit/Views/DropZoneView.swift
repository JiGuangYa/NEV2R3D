import SwiftUI
import UniformTypeIdentifiers

@MainActor
public struct DropZoneView: View {
    @ObservedObject private var controller: ConversionController
    @State private var isTargeted = false

    public init(controller: ConversionController) {
        _controller = ObservedObject(wrappedValue: controller)
    }

    public var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "folder.badge.plus")
                .font(.system(size: 36))
                .foregroundStyle(isTargeted ? Color.accentColor : .secondary)

            Text(verbatim: L10n.string(.dropZoneHint))
                .font(.body)
                .foregroundStyle(.secondary)

            HStack(spacing: 12) {
                Button(L10n.string(.dropZoneSelectFiles)) {
                    selectFiles()
                }
                .buttonStyle(.bordered)

                Button(L10n.string(.dropZoneSelectFolder)) {
                    selectFolder()
                }
                .buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    isTargeted ? Color.accentColor : Color.secondary.opacity(0.3),
                    style: StrokeStyle(lineWidth: isTargeted ? 2 : 1, dash: [8, 4])
                )
        )
        .onDrop(of: [.fileURL], isTargeted: $isTargeted) { providers in
            handleDrop(providers)
        }
        .animation(.easeInOut(duration: 0.15), value: isTargeted)
    }

    private func selectFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = acceptedContentTypes

        if panel.runModal() == .OK {
            addFiles(panel.urls)
        }
    }

    private func selectFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true

        if panel.runModal() == .OK {
            addFiles(panel.urls)
        }
    }

    private func addFiles(_ urls: [URL]) {
        Task {
            await controller.addFiles(urls: urls)
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        Task { @MainActor in
            var urls: [URL] = []
            for provider in providers {
                if let fileURL = await fileURL(from: provider) {
                    urls.append(fileURL)
                }
            }
            await controller.addFiles(urls: urls)
        }
        return true
    }

    private var acceptedContentTypes: [UTType] {
        [UTType(filenameExtension: "nev")].compactMap { $0 }
    }

    private func fileURL(from provider: NSItemProvider) async -> URL? {
        guard provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) else { return nil }

        do {
            let item = try await provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier)
            if let url = item as? URL {
                return url
            }
            if let data = item as? Data {
                return URL(dataRepresentation: data, relativeTo: nil)
            }
            if let string = item as? String {
                return URL(string: string) ?? URL(fileURLWithPath: string)
            }
        } catch {
            return nil
        }

        return nil
    }
}
