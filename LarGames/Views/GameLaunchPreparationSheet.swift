import LarGamesCore
import SwiftUI

/// Gets a game whose runtime or core is missing ready to play: each step with its progress, then the game itself. A
/// sheet in the window and a panel over Couch Mode, where a controller answers it.
struct GameLaunchPreparationView: View {
    let appState: AppState
    let preparation: GameLaunchPreparation
    var isInCouchMode = false

    private var game: LibraryGame { preparation.game }

    private var didFailToLaunch: Bool {
        if case .failed(.launch, _) = preparation.phase { true } else { false }
    }

    private var title: String {
        switch preparation.phase {
        case .awaitingConfirmation, .preparing: "Preparing to Play"
        case .launching: "Launching…"
        case .completed: "Ready"
        case .failed: didFailToLaunch ? "Couldn’t Launch" : "Couldn’t Prepare"
        case .cancelled: "Cancelled"
        }
    }

    private var subtitle: String {
        let name = game.game.title
        return switch preparation.phase {
        case .awaitingConfirmation: "\(name) needs these first. Lar Games downloads and verifies them for you."
        case .preparing: "\(name) opens by itself when everything is ready."
        case .launching, .completed: "\(name) is starting."
        case .failed where didFailToLaunch: "Everything is installed, but \(name) couldn’t start."
        case .failed: "Something \(name) needs couldn’t be installed."
        case .cancelled: "\(name) wasn’t started."
        }
    }

    var body: some View {
        LarSheet(title, subtitle: subtitle) {
            let height: CGFloat = 72
            GameCoverView(
                game: game, width: floor(height * game.coverAspect(mode: .nativeBoxShape)), height: height,
                cacheRoot: appState.paths.artworkCacheDirectory
            )
        } content: {
            LarRowGroup(dividerInset: 52) {
                ForEach(preparation.steps) { row($0) }
            }
            .padding(.horizontal, LarSpacing.spacious)
            .padding(.bottom, LarSpacing.spacious)
        } footer: {
            Spacer()
            if let cancelTitle = preparation.cancelTitle {
                Button(cancelTitle, action: appState.cancelLaunchPreparation).keyboardShortcut(.cancelAction)
            }
            if let confirmTitle = preparation.confirmTitle {
                Button(confirmTitle, action: appState.confirmLaunchPreparation)
                    .buttonStyle(.borderedProminent)
                    .tint(LarTheme.brandFill)
                    .keyboardShortcut(.defaultAction)
            } else if preparation.phase == .launching {
                ProgressView().controlSize(.small)
            }
        }
        .controlSize(isInCouchMode ? .extraLarge : .regular)
        .frame(width: isInCouchMode ? 640 : 520)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ step: LaunchPreparationStep) -> some View {
        HStack(alignment: .top, spacing: LarSpacing.standard) {
            badge(step.status).frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: LarSpacing.hairline) {
                Text(step.title)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(step.status == .pending ? .secondary : .primary)
                switch step.status {
                case let .active(progress?):
                    RuntimeProgressView(progress: progress)
                case let .failed(reason):
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(LarColor.critical)
                        .fixedSize(horizontal: false, vertical: true)
                default:
                    Text(step.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder
    private func badge(_ status: LaunchPreparationStepStatus) -> some View {
        switch status {
        case .pending: Image(systemName: "circle").font(.title3).foregroundStyle(.tertiary)
        case .active: ProgressView().controlSize(.small)
        case .completed: Image(systemName: "checkmark.circle.fill").font(.title3).foregroundStyle(LarColor.success)
        case .failed:
            Image(systemName: "exclamationmark.circle.fill").font(.title3).foregroundStyle(LarColor.critical)
        }
    }
}
