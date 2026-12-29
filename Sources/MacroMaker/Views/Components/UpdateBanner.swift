import SwiftUI

/// Tells the user a newer Macro Maker exists — the notice older copies need to see.
///
/// Deliberately small and non-blocking: it sits above the status hero, names the
/// version, and offers the two useful actions (open the release, or copy the
/// install command). It never interrupts a run.
struct UpdateBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let info = model.updateInfo {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Macro Maker \(info.version) is available")
                        .font(.headline)
                    Text("You're on \(UpdateChecker.currentVersion). Updating takes a minute and keeps your macros and profiles.")
                        .wrapsText()
                    if let problem = model.updateError {
                        Text(problem).font(.caption).foregroundStyle(.red).wrapsText()
                    }
                }
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 6) {
                    if info.assetURL != nil && UpdateInstaller.isInApplications() {
                        Button(model.updateInstalling ? "Updating…" : "Update Now") {
                            Task { await model.installUpdate() }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.updateInstalling)
                    } else if let url = URL(string: info.assetURL ?? info.releaseURL) {
                        Link("Download…", destination: url)
                            .buttonStyle(.borderedProminent)
                    }
                    Button("What's new") {
                        if let url = URL(string: info.releaseURL) { NSWorkspace.shared.open(url) }
                    }
                    .buttonStyle(.link)
                }
            }
            .padding(12)
            .background(.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            .padding([.horizontal, .top], 12)
        }
    }
}
