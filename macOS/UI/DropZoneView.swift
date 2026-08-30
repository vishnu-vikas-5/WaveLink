import SwiftUI
import UniformTypeIdentifiers
import AppKit

struct DropZoneView: View {
    @Binding var isTargeted: Bool
    let onFilesChosen: ([URL]) -> Void
    let onSelectFiles: () -> Void

    var body: some View {
        ZStack {
            // Hand-sketched card background
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(isTargeted ? Color.primary.opacity(0.1) : Color.primary.opacity(0.03))

            // Pencil dashed border sketch style
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    isTargeted ? Color.primary : Color.primary.opacity(0.4),
                    style: StrokeStyle(lineWidth: isTargeted ? 2.5 : 1.5, dash: [6, 4])
                )

            VStack(spacing: 12) {
                ZStack {
                    Circle()
                        .stroke(Color.primary.opacity(0.2), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        .frame(width: 54, height: 54)
                    
                    Image(systemName: "square.and.arrow.down.fill")
                        .font(.system(size: 26, weight: .regular))
                        .foregroundStyle(Color.primary)
                }

                VStack(spacing: 4) {
                    Text("Drop files to Transfer")
                        .font(.system(size: 16, weight: .bold, design: .serif))
                        .foregroundStyle(Color.primary)

                    Button {
                        onSelectFiles()
                    } label: {
                        Text("or click to browse files")
                            .font(.system(size: 13, weight: .medium))
                            .underline()
                            .foregroundStyle(Color.primary.opacity(0.8))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(24)
        }
        .frame(height: 170)
        .contentShape(Rectangle())
        .onDrop(of: [UTType.fileURL], isTargeted: $isTargeted, perform: handleDrop)
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        var urls: [URL] = []
        let group = DispatchGroup()

        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            group.enter()
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                defer { group.leave() }
                if let data = item as? Data,
                   let url = URL(dataRepresentation: data, relativeTo: nil) {
                    urls.append(url)
                }
            }
        }

        group.notify(queue: .main) {
            if !urls.isEmpty {
                onFilesChosen(urls)
            }
        }
        return true
    }
}
