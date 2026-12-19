import PhotosUI
import SwiftUI
import UIKit

/// Screenshots picked from Photos, waiting to go with the next message. The router takes PNG or JPEG only, so
/// every picked image is made a JPEG here (HEIC photos included), and large ones are scaled down to stay well
/// under its 10 MiB a file.
struct ScreenshotTray: View {
    @EnvironmentObject private var phone: PhoneStore
    @State private var picked: [PhotosPickerItem] = []
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(phone.tray) { shot in thumbnail(shot) }
                    if phone.tray.count < Screenshots.limit {
                        PhotosPicker(selection: $picked, maxSelectionCount: Screenshots.limit - phone.tray.count,
                                     matching: .images) {
                            VStack(spacing: 2) {
                                Image(systemName: "photo.badge.plus").font(.title3)
                                Text(phone.tray.isEmpty ? "Screenshots" : "More").font(.caption2)
                            }
                            .frame(width: 64, height: 64)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
            }
            if let message { Text(message).font(.caption).foregroundStyle(.red) }
            else if !phone.tray.isEmpty {
                Text("Going with the next message").font(.caption).foregroundStyle(.secondary)
            }
        }
        .onChange(of: picked) { _, items in
            guard !items.isEmpty else { return }
            picked = []
            Task { await load(items) }
        }
    }

    private func thumbnail(_ shot: TrayShot) -> some View {
        ZStack(alignment: .topTrailing) {
            Group {
                if let image = UIImage(data: shot.data) {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Color.secondary
                }
            }
            .frame(width: 64, height: 64)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            Button {
                phone.removeFromTray(shot.id)
            } label: {
                Image(systemName: "xmark.circle.fill").symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .black.opacity(0.6))
            }
            .padding(2)
            .accessibilityLabel("Remove screenshot")
        }
    }

    private func load(_ items: [PhotosPickerItem]) async {
        message = nil
        var shots: [Data] = []
        for item in items {
            guard let data = try? await item.loadTransferable(type: Data.self),
                  let jpeg = await Task.detached(priority: .userInitiated, operation: { Self.jpeg(data) }).value else {
                message = "A picture couldn't be read."
                continue
            }
            shots.append(jpeg)
        }
        let left = phone.addToTray(shots)
        if left > 0 { message = "At most \(Screenshots.limit) screenshots go with a message." }
    }

    /// The longest side is kept to 2,560 points; a phone screenshot is smaller and stays as it is.
    nonisolated static func jpeg(_ data: Data) -> Data? {
        guard let image = UIImage(data: data) else { return nil }
        let longest = max(image.size.width, image.size.height)
        let limit: CGFloat = 2560
        guard longest > limit else { return image.jpegData(compressionQuality: 0.85) }
        let scale = limit / longest
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let small = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return small.jpegData(compressionQuality: 0.85)
    }
}
