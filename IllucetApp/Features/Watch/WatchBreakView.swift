import SwiftUI

struct WatchBreakSettingsView: View {
    @EnvironmentObject private var breaks: WatchBreakSession

    static func label(_ minutes: Int) -> String {
        if minutes < 60 { return "\(minutes) minutes" }
        if minutes == 60 { return "1 hour" }
        if minutes % 60 == 0 { return "\(minutes / 60) hours" }
        return "\(minutes / 60) hr \(minutes % 60) min"
    }

    var body: some View {
        Form {
            Section {
                Toggle("Take a break", isOn: $breaks.enabled).accessibilityIdentifier("watch.breakEnabled")
                if breaks.enabled {
                    Picker("After watching for", selection: $breaks.minutes) {
                        ForEach(WatchBreakSession.intervals, id: \.self) { value in
                            Text(Self.label(value)).tag(value)
                        }
                    }.accessibilityIdentifier("watch.breakInterval")
                }
            } footer: {
                Text("Counts time watching videos and Shorts in this session. Pauses, feed previews and screen-off listening don’t count. Fully closing Illucet resets the timer.")
            }
            if breaks.enabled {
                Section {
                    option("Full-screen reminder", "Pause and ask if you want to keep watching.", mode: .reminder)
                    option("Hide recommendations", "Finish the current video without a prompt. You can bring suggestions back below the comments.", mode: .hideRecommendations)
                } header: {
                    Text("At the limit")
                } footer: {
                    Text("While recommendations are hidden, the queue, playlists and Shorts won’t advance automatically.")
                }
                if breaks.status == .hidden {
                    Button("Show recommendations and restart timer") { breaks.restart() }
                } else if case .quietUntil = breaks.status {
                    Section {
                        Button("Resume reminders now") { breaks.restart() }
                    } footer: { Text("Reminders are off until tomorrow.") }
                }
            }
        }
        .navigationTitle("Take a break").navigationBarTitleDisplayMode(.inline)
    }

    private func option(_ title: String, _ detail: String, mode: WatchBreakSession.Mode) -> some View {
        Button { breaks.mode = mode } label: {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(title).fontWeight(.medium)
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: breaks.mode == mode ? "checkmark.circle.fill" : "circle")
                    .font(.title3).foregroundStyle(breaks.mode == mode ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(breaks.mode == mode ? .isSelected : [])
        .accessibilityIdentifier("watch.break.\(mode.rawValue)")
    }
}

struct WatchBreakView: View {
    @EnvironmentObject private var model: IllucetAppModel
    @EnvironmentObject private var breaks: WatchBreakSession

    var body: some View {
        ScrollView {
            VStack(spacing: 15) {
                Image(systemName: "cup.and.saucer.fill")
                    .font(.system(size: 46)).foregroundStyle(.tint).accessibilityHidden(true)
                    .frame(width: 98, height: 98).background(.tint.opacity(0.12), in: Circle())
                    .padding(.bottom, 10)
                Text("Time for a break?").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                Text("You’ve watched for \(WatchBreakSettingsView.label(breaks.minutes)) this session.")
                    .font(.body).foregroundStyle(.secondary).padding(.bottom, 14)
                Button {
                    model.selectTab(.download)
                    breaks.restart()
                } label: {
                    Text("Take a break").fontWeight(.semibold).frame(maxWidth: .infinity)
                        .foregroundStyle(Color(uiColor: .systemBackground))
                }
                .buttonStyle(.borderedProminent).controlSize(.large).buttonBorderShape(.capsule)
                .accessibilityIdentifier("watch.breakStop")
                Button {
                    breaks.restart()
                } label: {
                    Text("Keep watching").fontWeight(.semibold).frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered).controlSize(.large).buttonBorderShape(.capsule)
                .accessibilityIdentifier("watch.breakContinue")
                Button("Finish without recommendations") { breaks.hideRecommendations() }
                    .frame(minHeight: 44).accessibilityIdentifier("watch.breakFinish")
                Button("Don’t remind me again today") { breaks.quietToday() }
                    .foregroundStyle(.secondary).frame(minHeight: 44)
                    .accessibilityIdentifier("watch.breakToday")
            }
            .multilineTextAlignment(.center).frame(maxWidth: 420)
            .padding(26).frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .scrollBounceBehavior(.basedOnSize)
        .background(Color(uiColor: .systemBackground).ignoresSafeArea())
        .accessibilityAddTraits(.isModal)
    }
}
