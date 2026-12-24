import SwiftUI

/// The PCs that were found, before the first connection.
struct FoundPCs: View {
    let connection: PCConnection
    let candidates: [Candidate]

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "desktopcomputer").font(.system(size: 64)).foregroundStyle(.tint)
            Text(candidates.count == 1 ? "Found your PC" : "Which one is your PC?").font(.title.bold())
            Text("Connect once and it's remembered.").foregroundStyle(.secondary)
            Spacer()
            ForEach(candidates) { candidate in
                Button { connection.ask(candidate) } label: { Text("Connect to \(candidate.peer.name)").frame(maxWidth: .infinity) }
                    .mainAction()
                    .accessibilityIdentifier("connect")
            }
        }
        .multilineTextAlignment(.center)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Waiting for someone to tap Allow on the other device.
struct AskingView: View {
    let candidate: Candidate
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            ProgressView().controlSize(.large).padding(.bottom, 8)
            Text("Choose Allow on \(candidate.peer.name)").font(.title2.bold())
            Text("It should show this same code.").foregroundStyle(.secondary)
            Text(candidate.code).font(.system(size: 56, weight: .bold, design: .rounded)).monospacedDigit().kerning(6)
                .accessibilityIdentifier("code")
            Spacer()
            Button("Cancel", action: cancel).padding(.bottom, 12)
        }
        .multilineTextAlignment(.center)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
