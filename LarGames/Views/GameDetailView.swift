import AppKit
import LarGamesCore
import SwiftUI

struct GameDetailView: View {
    @Bindable var appState: AppState
    let libraryGame: LibraryGame
    let onBack: () -> Void

    @State private var heroImage: NSImage?
    @State private var logoImage: NSImage?
    @State private var showingOverrides = false
    @State private var launchNote: String?

    private var effectiveDisplayPolicy: DisplayPolicy {
        libraryGame.override?.displayPolicy ?? appState.globalDisplayPolicy
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                heroHeader
                actionBar
                infoGrid
                installationsSection
            }
            .padding(24)
        }
        .sheet(isPresented: $showingOverrides) {
            GameOverridesSheet(
                libraryGame: libraryGame,
                globalDisplayPolicy: appState.globalDisplayPolicy,
                onSave: { updated, instID, customExe, customPrefix in
                    Task {
                        await appState.saveOverride(
                            updated,
                            installationID: instID,
                            customExecutablePath: customExe,
                            winePrefixPath: customPrefix
                        )
                    }
                },
                onReset: {
                    Task {
                        await appState.clearOverride(
                            gameID: libraryGame.id,
                            installationID: libraryGame.primaryInstallation?.id
                        )
                    }
                }
            )
        }
        .task(id: libraryGame.id) {
            heroImage = nil
            logoImage = nil
            if let heroPath = libraryGame.artwork[.hero]?.localCachePath {
                heroImage = await LocalImageCache.shared.loadThumbnail(atPath: heroPath, maxPixelSize: 1200)
            }
            if let logoPath = libraryGame.artwork[.logo]?.localCachePath {
                logoImage = await LocalImageCache.shared.loadThumbnail(atPath: logoPath, maxPixelSize: 600)
            }
        }
    }

    private var heroHeader: some View {
        ZStack(alignment: .bottomLeading) {
            Group {
                if let heroImage {
                    Image(nsImage: heroImage)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    LinearGradient(
                        colors: [
                            Color(red: 0.24, green: 0.13, blue: 0.20),
                            Color(red: 0.12, green: 0.16, blue: 0.28),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                }
            }
            .frame(height: 240)
            .clipped()
            .overlay(
                LinearGradient(
                    colors: [.clear, .black.opacity(0.75)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Button {
                        onBack()
                    } label: {
                        Label("Library", systemImage: "chevron.left")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .tint(.white)
                    Spacer()
                }
                .padding(.bottom, 8)

                Spacer()

                if let logoImage {
                    Image(nsImage: logoImage)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: 320, maxHeight: 72, alignment: .leading)
                } else {
                    Text(libraryGame.game.title)
                        .font(.system(size: 30, weight: .bold))
                        .foregroundStyle(.white)
                }

                HStack(spacing: 10) {
                    Label(libraryGame.game.platformSystem.displayName, systemImage: libraryGame.game.platformSystem.sfSymbolName)
                    if let primary = libraryGame.primaryInstallation {
                        Text("·")
                        Text(buildLabel(primary))
                    }
                    if libraryGame.hasUpdateAvailable {
                        Text("·")
                        Label("Update Available", systemImage: "arrow.down.circle.fill")
                            .foregroundStyle(.orange)
                    }
                }
                .font(.callout)
                .foregroundStyle(.white.opacity(0.85))
            }
            .padding(20)
        }
        .frame(height: 240)
    }

    private var actionBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Button {
                    launchNote = "Execution engine connects in PR 4 — target resolved: \(libraryGame.primaryInstallation?.executablePath ?? libraryGame.primaryInstallation?.installPath ?? "Not installed")"
                } label: {
                    Label(libraryGame.isInstalled ? "Play" : "Install", systemImage: libraryGame.isInstalled ? "play.fill" : "arrow.down.circle")
                        .font(.headline)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                Button {
                    Task { await appState.toggleFavorite(gameID: libraryGame.id) }
                } label: {
                    Label(
                        libraryGame.game.isFavorite ? "Favorited" : "Favorite",
                        systemImage: libraryGame.game.isFavorite ? "star.fill" : "star"
                    )
                }
                .buttonStyle(.bordered)
                .controlSize(.large)

                Spacer()

                Button {
                    showingOverrides = true
                } label: {
                    Label("Game Options…", systemImage: "slider.horizontal.3")
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
            }

            if let launchNote {
                Text(launchNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
            }
        }
    }

    private var infoGrid: some View {
        HStack(spacing: 16) {
            statCard(title: "Playtime", value: AppState.formatPlaytime(seconds: libraryGame.combinedPlaytimeSeconds), icon: "clock")
            statCard(
                title: "Display Mode",
                value: effectiveDisplayPolicy.title,
                icon: "macwindow",
                subtitle: libraryGame.override?.displayPolicy != nil ? "Per-game override" : "Global default"
            )
            statCard(
                title: "Save Vault",
                value: "Ready",
                icon: "externaldrive.badge.checkmark",
                subtitle: "Snapshots wired in PR 5"
            )
        }
    }

    private func statCard(title: String, value: String, icon: String, subtitle: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: icon)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.headline)
            if let subtitle {
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.04)))
    }

    private var installationsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Installations")
                .font(.headline)

            if libraryGame.installations.isEmpty {
                Text("Not currently installed on this Mac.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(libraryGame.installations) { inst in
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(buildLabel(inst))
                                .font(.subheadline.weight(.semibold))
                            Text(inst.installPath)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                        Button("Reveal in Finder") {
                            NSWorkspace.shared.selectFile(inst.executablePath ?? inst.installPath, inFileViewerRootedAtPath: "")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.035)))
                }
            }
        }
    }

    private func buildLabel(_ inst: GameInstallation) -> String {
        switch inst.buildVariant {
        case .macOS: return "macOS Native (\(inst.installOwner.rawValue.capitalized))"
        case .windows: return "Windows ARM64 Runtime (\(inst.installOwner.rawValue.capitalized))"
        case .rom: return "ROM (\(libraryGame.game.platformSystem.displayName))"
        }
    }
}
