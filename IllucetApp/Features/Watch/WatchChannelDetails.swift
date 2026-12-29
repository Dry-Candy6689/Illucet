import SwiftUI

struct WatchChannelAbout: View {
    let title: String
    let profile: WatchCreatorPage.Profile?
    let about: WatchCreatorPage.About?
    let url: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let description = about?.description ?? profile?.description {
                Text("Description").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                Text(verbatim: description).font(.body).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let sites = about?.links, !sites.isEmpty {
                Text("Links").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                ForEach(Array(sites.enumerated()), id: \.offset) { _, item in
                    Link(destination: item.address) {
                        HStack(spacing: 15) {
                            Image(systemName: "globe").frame(width: 26)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.name).fontWeight(.semibold)
                                Text(verbatim: item.address.absoluteString.replacingOccurrences(of: "https://", with: ""))
                                    .foregroundStyle(.blue).lineLimit(2)
                            }
                            Spacer(minLength: 0)
                        }
                        .multilineTextAlignment(.leading).frame(minHeight: 44).contentShape(Rectangle())
                    }.foregroundStyle(.primary).accessibilityIdentifier("watch.publicLink")
                }
            }
            Text("More info").font(.title3.bold()).accessibilityAddTraits(.isHeader)
            if let url {
                Link(destination: url) {
                    Label(profile?.handle.map { "www.youtube.com/\($0)" } ?? title, systemImage: "globe")
                }.tint(.blue)
            }
            if let country = about?.country { Label(country, systemImage: "globe.americas") }
            if let joined = about?.joined { Label(joined, systemImage: "calendar") }
            if let views = about?.views { Label("\(views.formatted()) views", systemImage: "chart.line.uptrend.xyaxis") }
            if let followers = profile?.followers {
                Label("\(WatchFormat.compact(followers)) subscribers", systemImage: "person.2")
            }
            if let count = profile?.videoCount { Label("\(count.formatted()) videos", systemImage: "play.rectangle") }
        }.padding(.horizontal, 17).padding(.top, 12)
            .accessibilityElement(children: .contain).accessibilityIdentifier("watch.channelAbout")
    }
}

/// Account actions for community posts are not provided by the public Data API.
/// Open the canonical post only when the user chooses an external action.
struct WatchChannelPost: View {
    let post: WatchCreatorPage.Post
    let author: WatchVideo
    let open: (WatchVideo) -> Void
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                WatchAvatar(avatarID: author.avatarID, source: author.channelPicture, channelID: author.channelID, size: 38)
                VStack(alignment: .leading, spacing: 4) {
                    Text(author.creator ?? author.byline).font(.subheadline.bold()).lineLimit(1)
                    if let age = post.age { Text(age).font(.footnote).foregroundStyle(.secondary) }
                }
                Spacer()
                if let url = post.url {
                    Menu {
                        Link("Open post on YouTube", destination: url)
                        ShareLink(item: url)
                    } label: { WatchGlyph.more.sized(20).frame(width: 44, height: 44) }
                    .accessibilityLabel("Post options")
                }
            }
            if !post.text.isEmpty {
                Text(verbatim: post.text).lineLimit(expanded ? nil : 8).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if post.text.count > 250 || post.text.filter(\.isNewline).count >= 6 {
                    Button(expanded ? "Show less" : "Read more") { expanded.toggle() }.font(.subheadline.bold())
                }
            }
            if !post.choices.isEmpty, let url = post.url {
                VStack(spacing: 8) {
                    ForEach(Array(post.choices.enumerated()), id: \.offset) { _, choice in
                        Link(destination: url) {
                            Text(choice).font(.subheadline.weight(.medium)).multilineTextAlignment(.leading)
                                .padding(.horizontal, 13).padding(.vertical, 8)
                                .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
                                .overlay { RoundedRectangle(cornerRadius: 4).stroke(.secondary, lineWidth: 0.8) }
                        }.foregroundStyle(.primary).accessibilityHint("Opens the post to vote on YouTube")
                    }
                    HStack {
                        if let votes = post.votes { Text(votes) }
                        Spacer()
                        Link("Vote on YouTube ↗", destination: url)
                    }.font(.footnote).foregroundStyle(.secondary).padding(.top, 4)
                }
            }
            if !post.images.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(Array(post.images.enumerated()), id: \.offset) { _, id in
                            AsyncImage(url: WatchCreatorPage.art(id, width: 1000)) { phase in
                                if let image = phase.image {
                                    image.resizable().scaledToFit()
                                } else if phase.error == nil {
                                    ProgressView().frame(minHeight: 136)
                                }
                            }.containerRelativeFrame(.horizontal).clipShape(.rect(cornerRadius: 10))
                        }
                    }.scrollTargetLayout()
                }.scrollTargetBehavior(.viewAligned).scrollIndicators(.hidden)
            }
            if let id = post.video {
                let item = WatchVideo(id: id, title: "YouTube video")
                Button { open(item) } label: {
                    if post.choices.isEmpty && post.images.isEmpty {
                        WatchHistoryPoster(video: item, fixture: false)
                    } else { Label("Watch linked video", systemImage: "play.rectangle").font(.subheadline.bold()) }
                }.buttonStyle(.plain).accessibilityLabel("Watch linked video")
            }
            if let url = post.url {
                HStack(spacing: 14) {
                    Link(destination: url) {
                        HStack(spacing: 4) {
                            WatchGlyph.like.sized(21)
                            if let count = post.likes { Text(WatchFormat.compact(count)) }
                        }.frame(minHeight: 44)
                    }.accessibilityLabel("Like on YouTube")
                    Link(destination: url) { WatchGlyph.dislike.sized(21).frame(minWidth: 32, minHeight: 44) }
                        .accessibilityLabel("Dislike on YouTube")
                    Spacer()
                    ShareLink(item: url) { WatchGlyph.share.sized(23).frame(width: 44, height: 44) }
                        .accessibilityLabel("Share post")
                    Link(destination: url) {
                        HStack(spacing: 5) {
                            WatchGlyph.comment.sized(20)
                            if let count = post.comments { Text(WatchFormat.compact(count)) }
                        }.frame(minHeight: 44)
                    }.accessibilityLabel("Read comments on YouTube")
                }.font(.footnote).foregroundStyle(.primary)
            }
        }.padding(.leading, 14).padding(.trailing, 11).padding(.vertical, 12)
            .accessibilityElement(children: .contain).accessibilityIdentifier("watch.post.\(post.id)")
    }
}
