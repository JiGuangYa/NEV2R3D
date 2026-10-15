import SwiftUI
import UniformTypeIdentifiers

@MainActor
package enum FilePanels {
    package static func chooseFiles() -> [URL] {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [UTType(filenameExtension: "nev")].compactMap { $0 }
        return panel.runModal() == .OK ? panel.urls : []
    }

    package static func chooseFolders() -> [URL] {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        return panel.runModal() == .OK ? panel.urls : []
    }

    package static func chooseOutputDirectory() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        return panel.runModal() == .OK ? panel.url : nil
    }
}

extension View {
    /// Lets files and folders be dropped anywhere on the view, outlining the window while dragging.
    package func acceptsFileDrops(into controller: ConversionController) -> some View {
        modifier(FileDropTarget(controller: controller))
    }
}

@MainActor
private struct FileDropTarget: ViewModifier {
    @ObservedObject var controller: ConversionController
    @State private var isTargeted = false

    func body(content: Content) -> some View {
        content
            .onDrop(of: [.fileURL], isTargeted: $isTargeted) { providers in
                Task {
                    var urls: [URL] = []
                    for provider in providers {
                        if let url = await fileURL(from: provider) {
                            urls.append(url)
                        }
                    }
                    await controller.addFiles(urls: urls)
                }
                return true
            }
            .overlay {
                if isTargeted {
                    ConcentricRectangle()
                        .stroke(Color.accentColor, lineWidth: 3)
                        .background(ConcentricRectangle().fill(Color.accentColor.opacity(0.08)))
                        .padding(6)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.15), value: isTargeted)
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
