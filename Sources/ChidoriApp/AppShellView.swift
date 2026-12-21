import SwiftUI

/// Minimal startup shell shown while the local catalog opens.
///
/// The full Library workspace flows replace this content in the next M1 slice;
/// this view only reports startup state with accessible, plain copy.
struct AppShellView: View {
    let model: AppModel

    var body: some View {
        Group {
            switch model.phase {
            case .opening:
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Opening local catalog")
            case .ready:
                VStack(spacing: 8) {
                    Text("chidori")
                        .font(.title2.weight(.semibold))
                    Text("Local catalog ready.")
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("chidori. Local catalog ready.")
            case .failed(let error):
                VStack(spacing: 8) {
                    Text("Can't open chidori")
                        .font(.title2.weight(.semibold))
                    Text(error.userMessage)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: 420)
                .padding(32)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Can't open chidori. \(error.userMessage)")
            }
        }
        .frame(minWidth: 720, minHeight: 480)
        .task { await model.start() }
    }
}
