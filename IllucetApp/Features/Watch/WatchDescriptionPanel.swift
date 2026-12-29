import SwiftUI

/// The movie and Shorts panels read the same live page as the player.
/// Opening one never presents a sheet over the picture or refetches metadata.
struct WatchDescriptionPanel: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.illucetPalette) private var palette
    @EnvironmentObject private var navigation: WatchPresentation
    @ObservedObject var page: WatchVideoPage
    let video: WatchVideo
    let close: () -> Void
    var atTopChanged: ((Bool) -> Void)?

    static func besideVideo(in size: CGSize) -> Bool { size.width > size.height && size.width >= 600 }

    @State private var expanded = false
    @State private var fullTextHeight: CGFloat = 0
    @State private var shownTextHeight: CGFloat = 0

    private var details: WatchDetails? { page.value?.video.id == video.id ? page.value : nil }
    private var item: WatchVideo { details?.enriched(video) ?? video }
    private var date: String? { WatchFormat.uploadDate(item.publishedAt, format: .dateTime.month(.abbreviated).day()) }

    private var short: Bool { video.identifiedShort }
    private var background: Color {
        if scheme == .light { return .white }
        return palette.oled ? .black : Color(white: 0.062)
    }

    @State private var atTop = true

    private var title: some View {
        Text(item.title).font(.title3.bold()).lineLimit(short ? 4 : nil)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier(short ? "watch.shortDescriptionTitle" : "watch.movieDescriptionTitle")
    }

    private var closeButton: some View {
        Button(action: close) {
            Image(systemName: "xmark").font(.system(size: 21, weight: .regular))
                .frame(width: 44, height: 44).contentShape(Rectangle())
                .background {
                    if !short && !atTop {
                        Circle().fill(background).overlay(Circle().fill(.primary.opacity(0.09)))
                    }
                }
        }
        .accessibilityLabel("Close description").accessibilityIdentifier("watch.closeDescription")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if short {
                HStack(alignment: .top, spacing: 8) {
                    title
                    closeButton.padding(.trailing, -10).padding(.top, -9)
                }
                .padding(.horizontal, 16).padding(.top, 28)
                .contentShape(Rectangle())
            } else {
                Color.clear.frame(height: 20)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if !short { title.padding(.trailing, 42) }
                    HStack(spacing: 10) {
                        Button {
                            close()
                            navigation.showChannel(item)
                        } label: {
                            HStack(spacing: 9) {
                                WatchAvatar(avatarID: item.avatarID, source: item.channelPicture,
                                            channelID: item.channelID, size: 26)
                                Text(item.creator ?? item.byline).font(.subheadline.weight(.medium)).lineLimit(2)
                            }.frame(minHeight: 44).contentShape(Rectangle())
                        }
                        .disabled(item.channelID == nil && item.handle == nil)
                        .accessibilityIdentifier("watch.descriptionChannel")
                        if !short {
                            Spacer(minLength: 0)
                            WatchSubscribeButton(video: item)
                        }
                    }
                    if details?.likes != nil || item.views != nil || date != nil {
                        HStack(spacing: 6) {
                            if let count = details?.likes {
                                statistic(short || count > 999_999 ? WatchFormat.compact(count) : count.formatted(), caption: "Likes")
                            }
                            if let count = item.views { statistic(WatchFormat.compact(count), caption: "Views") }
                            if !short, let age = WatchFormat.age(item.publishedAt), age.hasSuffix(" ago") {
                                statistic(String(age.dropLast(4)), caption: "Ago")
                            } else if let date, let year = WatchFormat.uploadDate(item.publishedAt, format: .dateTime.year()) {
                                statistic(date, caption: year)
                            }
                        }
                    }
                    if let text = details?.description?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                        VStack(alignment: .leading, spacing: 5) {
                            let description = Text(verbatim: text)
                            description.lineLimit(expanded ? nil : 6)
                                .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shownTextHeight = $0 }
                                .background {
                                    description.fixedSize(horizontal: false, vertical: true)
                                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullTextHeight = $0 }
                                        .hidden().accessibilityHidden(true)
                                }
                            if expanded || fullTextHeight > shownTextHeight + 0.5 {
                                Button(expanded ? "Show less" : "More") { expanded.toggle() }
                                    .fontWeight(.bold).accessibilityIdentifier("watch.expandDescription")
                            }
                        }
                        .font(.body)
                        .padding(14)
                        .background((short ? Color.teal : palette.accent).opacity(0.14), in: RoundedRectangle(cornerRadius: 15))
                    } else if page.loading {
                        ProgressView().frame(maxWidth: .infinity)
                    } else {
                        Text("No description available.").foregroundStyle(.secondary)
                            .accessibilityIdentifier("watch.noDescription")
                    }
                    if !short { movieDetails }
                    if let url = item.url {
                        Link(destination: url) { Label("Open in YouTube", systemImage: "arrow.up.right.square") }
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
            }
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y <= -$0.contentInsets.top + 1 }
                action: { _, top in
                    atTop = top
                    atTopChanged?(top)
                }
        }
        .overlay(alignment: .topTrailing) {
            if !short { closeButton.padding(.trailing, 6).padding(.top, 18) }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .environment(\.colorScheme, short ? .dark : scheme)
        .background(short ? Color.clear : background)
        .accessibilityAction(.escape, close)
    }

    @ViewBuilder private var movieDetails: some View {
        let posted = WatchFormat.uploadDate(item.publishedAt, format: .dateTime.month(.abbreviated).day().year())
        if posted != nil || item.views != nil || details?.likes != nil {
            VStack(alignment: .leading, spacing: 17) {
                Text("Video details").font(.headline)
                if let posted { detail("Date", "calendar", posted) }
                if let count = item.views { detail("Views", "play.rectangle", count.formatted()) }
                if let count = details?.likes { detail("Likes", "hand.thumbsup", count.formatted()) }
            }.padding(.vertical, 5)
        }
    }

    private func detail(_ title: String, _ symbol: String, _ value: String) -> some View {
        HStack(spacing: 12) {
            Label(title, systemImage: symbol).foregroundStyle(.secondary)
            Spacer()
            Text(value).fontWeight(.medium)
        }.font(.subheadline).accessibilityElement(children: .combine)
    }

    private func statistic(_ value: String, caption: String) -> some View {
        VStack(spacing: 3) {
            Text(value).font(.title3.bold()).lineLimit(1).minimumScaleFactor(0.72)
            Text(caption).font(.subheadline).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity)
    }
}
