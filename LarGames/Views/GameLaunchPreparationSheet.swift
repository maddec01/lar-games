import AppKit
import LarGamesCore
import SwiftUI

/// Gets a game whose runtime or core is missing ready to play: lets the user pick among suggested Apple Silicon
/// native emulators (highlighting our recommendation), installs & verifies their choice in-app, and launches.
struct GameLaunchPreparationView: View {
    let appState: AppState
    let preparation: GameLaunchPreparation
    var isInCouchMode = false

    private var game: LibraryGame { preparation.game }

    private var didFailToLaunch: Bool {
        if case .failed(.launch, _) = preparation.phase { true } else { false }
    }

    private var showsEmulatorPicker: Bool {
        !preparation.availableEmulators.isEmpty
            && (preparation.phase == .awaitingConfirmation || preparation.phase.isFailed || preparation.phase == .cancelled)
    }

    private var title: String {
        switch preparation.phase {
        case .awaitingConfirmation:
            showsEmulatorPicker ? "Choose an Emulator" : "Preparing to Play"
        case .preparing: "Preparing to Play"
        case .launching: "Launching…"
        case .completed: "Ready"
        case .failed: didFailToLaunch ? "Couldn’t Launch" : "Couldn’t Prepare"
        case .cancelled: "Cancelled"
        }
    }

    private var subtitle: String {
        let name = game.game.title
        return switch preparation.phase {
        case .awaitingConfirmation:
            showsEmulatorPicker
                ? "Pick an Apple Silicon native emulator for \(game.game.platformSystem.displayName). Lar Games downloads and verifies your choice in-app."
                : "\(name) needs these first. Lar Games downloads and verifies them for you."
        case .preparing: "\(name) opens by itself when everything is ready."
        case .launching, .completed: "\(name) is starting."
        case .failed where didFailToLaunch: "Everything is installed, but \(name) couldn’t start."
        case .failed: "Something \(name) needs couldn’t be installed. You can pick another emulator or open its official downloads page."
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
            VStack(alignment: .leading, spacing: LarSpacing.standard) {
                if showsEmulatorPicker {
                    emulatorPickerSection
                }
                LarRowGroup(dividerInset: 52) {
                    ForEach(preparation.steps) { row($0) }
                }
            }
            .padding(.horizontal, LarSpacing.spacious)
            .padding(.bottom, LarSpacing.spacious)
        } footer: {
            if let manualURL = preparation.manualDownloadURL, preparation.phase.isFailed {
                Button("Open Official Downloads…") {
                    NSWorkspace.shared.open(manualURL)
                }
            }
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
        .frame(width: isInCouchMode ? 680 : 560)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var emulatorPickerSection: some View {
        VStack(alignment: .leading, spacing: LarSpacing.related) {
            LarRowGroup(dividerInset: 48) {
                ForEach(preparation.availableEmulators) { option in
                    let isSelected = preparation.selectedRunnerID == option.suggestion.runnerID
                    let isInstalled = appState.isEmulatorInstalled(option.suggestion.runnerID)
                    Button {
                        appState.selectLaunchPreparationEmulator(option.suggestion.runnerID)
                    } label: {
                        HStack(alignment: .top, spacing: LarSpacing.standard) {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(isSelected ? LarColor.accent : .secondary)
                                .frame(width: 24, height: 24)
                            VStack(alignment: .leading, spacing: LarSpacing.hairline) {
                                HStack(spacing: LarSpacing.related) {
                                    Text(option.suggestion.displayName)
                                        .font(.callout.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    if option.isRecommended {
                                        LarTag("Recommended", tint: LarColor.accent)
                                    }
                                    if isInstalled {
                                        LarTag("Installed", tint: LarColor.success)
                                    }
                                    LarTag(option.suggestion.scopeSummary)
                                }
                                Text(option.note)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            Text("All suggested emulators are optional third-party Apple Silicon native apps.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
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
