import SwiftUI
import QuickLookThumbnailing

struct ShelfTab: View {
    @ObservedObject var vm: NotchViewModel
    @EnvironmentObject var shelf: ShelfStore

    var body: some View {
        if shelf.items.isEmpty {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(vm.dropTargeted ? 0.7 : 0.22),
                              style: StrokeStyle(lineWidth: 1.5, dash: [7, 5]))
                .background(RoundedRectangle(cornerRadius: 18).fill(Color.white.opacity(vm.dropTargeted ? 0.08 : 0.03)))
                .overlay(
                    VStack(spacing: 6) {
                        Image(systemName: vm.dropTargeted ? "tray.and.arrow.down.fill" : "tray")
                            .font(.system(size: 26, weight: .medium))
                            .symbolEffect(.bounce, value: vm.dropTargeted)
                        Text(vm.dropTargeted ? "Release to add" : "Drop files here")
                            .font(.system(size: 13, weight: .semibold))
                        Text("Keep files handy, then drag them out or AirDrop them.")
                            .font(.system(size: 11)).foregroundStyle(.white.opacity(0.45))
                    }
                )
        } else {
            HStack(spacing: 12) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(shelf.items, id: \.self) { url in
                            ShelfTile(url: url)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .background(RoundedRectangle(cornerRadius: 16).fill(Color.white.opacity(vm.dropTargeted ? 0.08 : 0.03)))

                VStack(spacing: 8) {
                    ShelfAction(symbol: "airplayaudio", title: "AirDrop") { shelf.airDrop(shelf.items) }
                    ShelfAction(symbol: "folder", title: "Reveal") { shelf.reveal(shelf.items) }
                    ShelfAction(symbol: "trash", title: "Clear") { withAnimation { shelf.clear() } }
                }
            }
        }
    }
}

struct ShelfAction: View {
    let symbol: String
    let title: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).frame(width: 14)
                Text(title).font(.system(size: 11, weight: .semibold))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).frame(width: 96, height: 30)
            .background(RoundedRectangle(cornerRadius: 9).fill(Color.white.opacity(0.09)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct ShelfTile: View {
    let url: URL
    @EnvironmentObject var shelf: ShelfStore
    @State private var thumb: NSImage?
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 5) {
            ZStack(alignment: .topTrailing) {
                Image(nsImage: thumb ?? NSWorkspace.shared.icon(forFile: url.path))
                    .resizable().aspectRatio(contentMode: .fit)
                    .frame(width: 58, height: 58)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                if hovering {
                    Button { withAnimation { shelf.remove(url) } } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 14))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, .black.opacity(0.75))
                    }
                    .buttonStyle(.plain)
                    .offset(x: 6, y: -6)
                }
            }
            Text(url.lastPathComponent)
                .font(.system(size: 10, weight: .medium))
                .lineLimit(2).multilineTextAlignment(.center)
                .truncationMode(.middle)
                .frame(width: 76, height: 26, alignment: .top)
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(hovering ? 0.1 : 0)))
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) { shelf.open(url) }
        .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
        .contextMenu {
            Button("Open") { shelf.open(url) }
            Button("Show in Finder") { shelf.reveal([url]) }
            Button("AirDrop") { shelf.airDrop([url]) }
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.path, forType: .string)
            }
            Divider()
            Button("Remove from Shelf") { shelf.remove(url) }
        }
        .task(id: url) {
            let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 116, height: 116),
                                                       scale: 2, representationTypes: .thumbnail)
            if let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) {
                thumb = rep.nsImage
            }
        }
        .help(url.path)
    }
}
