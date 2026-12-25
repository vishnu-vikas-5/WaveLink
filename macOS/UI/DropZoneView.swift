import SwiftUI
import UniformTypeIdentifiers
import AppKit

struct DropZoneView: View {
    @Binding var isTargeted: Bool
    let onFilesChosen: ([URL]) -> Void
    let onSelectFiles: () -> Void

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = WLPalette.of(scheme)
        return ZStack {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(isTargeted ? p.ink.opacity(0.08) : p.card)

            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(p.ink, style: StrokeStyle(lineWidth: isTargeted ? 2.5 : 2, dash: [6, 4]))

            VStack(spacing: 10) {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 24, weight: .regular))
                    .frame(width: 56, height: 56)
                    .overlay(Circle().strokeBorder(p.dashed, style: StrokeStyle(lineWidth: 1.5, dash: [3, 3])))
                    .scaleEffect(isTargeted ? 1.08 : 1)

                Text("Drop files to send")
                    .font(.wlSerif(21))

                Button {
                    onSelectFiles()
                } label: {
                    (Text("or ") + Text("click to choose files").underline() + Text(" · any size, checked before it is saved"))
                        .font(.system(size: 13))
                        .foregroundStyle(p.muted)
                }
                .buttonStyle(.plain)
            }
            .padding(24)
        }
        .scaleEffect(isTargeted ? 1.01 : 1)
        .animation(.easeOut(duration: 0.25), value: isTargeted)
        .frame(height: 210)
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
