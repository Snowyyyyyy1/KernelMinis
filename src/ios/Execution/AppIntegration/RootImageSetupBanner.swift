/**
 * [INPUT]: depends on SwiftUI, RootImageManager setup state notifications, and Stage1ExecutionRuntimeLocator for retry
 * [OUTPUT]: exports RootImageSetupModel and RootImageSetupBanner
 * [POS]: the user-visible progress, space-shortage and failure surface for first-launch Linux root image generation; mounted once as a top overlay at the app root and silent while the image is idle or ready
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
import Combine
import SwiftUI

@MainActor
final class RootImageSetupModel: ObservableObject {
    static let shared = RootImageSetupModel()

    @Published private(set) var state: RootImageSetupState
    private var observation: AnyCancellable?

    private init() {
        state = RootImageManager.shared.setupState
        observation = NotificationCenter.default
            .publisher(for: .rootImageSetupStateDidChange, object: RootImageManager.shared)
            .compactMap { $0.userInfo?["state"] as? RootImageSetupState }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.state = $0 }
    }

    /// Generates the image at launch on a fresh install so the first command does
    /// not pay for it. A legacy fakefs tree is left alone: migrating it stays
    /// tied to the first real use, as before.
    func prepareOnLaunchIfNeeded() {
        let manager = RootImageManager.shared
        guard !manager.isInstalled,
              !FileManager.default.fileExists(atPath: manager.legacyFakefsRootPath.path) else { return }
        retry()
    }

    func retry() {
        Task { try? await Stage1ExecutionRuntimeLocator.ensureRuntime() }
    }
}

struct RootImageSetupBanner: View {
    @ObservedObject private var model = RootImageSetupModel.shared

    var body: some View {
        ZStack {
            switch model.state {
            case .idle, .ready:
                EmptyView()
            case .preparing(let stage, let fraction):
                card {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(String(localized: "Preparing the Linux environment"))
                            .font(.subheadline.weight(.semibold))
                        ProgressView(value: fraction)
                        Text(Self.stageText(stage))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            case .insufficientSpace(let required, let available):
                card {
                    failure(
                        title: String(localized: "Not enough storage for the Linux environment"),
                        detail: String(
                            localized: "\(Self.bytes(required)) free space is needed, \(Self.bytes(available)) is available."
                        )
                    )
                }
            case .failed(let message):
                card {
                    failure(title: String(localized: "Could not prepare the Linux environment"), detail: message)
                }
            }
        }
        .task { model.prepareOnLaunchIfNeeded() }
    }

    private func failure(title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
            }
            Spacer(minLength: 0)
            Button(String(localized: "Retry")) { model.retry() }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .frame(maxWidth: .infinity, alignment: .top)
    }

    private static func stageText(_ stage: RootImageSetupStage) -> String {
        switch stage {
        case .verifyingSeed: return String(localized: "Checking bundled files")
        case .extracting(let layer): return String(localized: "Unpacking \(layer)")
        case .validating: return String(localized: "Validating")
        case .writingDisk: return String(localized: "Writing disk image")
        }
    }

    private static func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }
}
