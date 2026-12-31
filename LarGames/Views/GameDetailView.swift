import AppKit
import LarGamesCore
import SwiftUI

struct GameDetailView: View {
    @Bindable var appState: AppState
    let libraryGame: LibraryGame
    let onBack: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var heroImage: NSImage?
    @State private var logoImage: NSImage?
    @State private var showingOverrides = false
    @State private var launchNote: String?

    private var accentColor: Color {
        LarTheme.accent(for: colorScheme)
    }

    private var effectiveDisplayPolicy: DisplayPolicy {
        libraryGame.override?.displayPolicy ?? appState.globalDisplayPolicy
    }

    private var heroArtworkPath: String? {
        LocalImageCache.resolveLocalPath(for: libraryGame.artwork[.hero])
    }

    private var logoArtworkPath: String? {
        LocalImageCache.resolveLocalPath(for: libraryGame.artwork[.logo])
    }

    private var artworkTaskID: String {
        let heroTs = libraryGame.artwork[.hero]?.updatedAt.timeIntervalSince1970 ?? 0
        let logoTs = libraryGame.artwork[.logo]?.updatedAt.timeIntervalSince1970 ?? 0
        return "\(libraryGame.id)|\(heroArtworkPath ?? "")|\(heroTs)|\(logoArtworkPath ?? "")|\(logoTs)"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                heroHeader
                actionBar
                infoGrid
                installationsSection
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .sheet(isPresented: $showingOverrides) {
            GameOverridesSheet(
                libraryGame: libraryGame,
                globalDisplayPolicy: appState.globalDisplayPolicy,
                onSave: { updated, instID, customExe, customPrefix in
                    await appState.saveOverride(
                        updated,
                        installationID: instID,
                        customExecutablePath: customExe,
                        winePrefixPath: customPrefix
                    )
                },
                onReset: { instID in
                    await appState.clearOverride(
                        gameID: libraryGame.id,
                        installationID: instID
                    )
                }
            )
        }
        .onChange(of: libraryGame.id) { _, _ in
            launchNote = nil
        }
        .task(id: artworkTaskID) {
            heroImage = nil
            logoImage = nil
            if let heroPath = heroArtworkPath {
                let loaded = await LocalImageCache.shared.loadThumbnail(atPath: heroPath, maxPixelSize: 1200)
                guard !Task.isCancelled else { return }
                heroImage = loaded
            }
            if let logoPath = logoArtworkPath {
                let loaded = await LocalImageCache.shared.loadThumbnail(atPath: logoPath, maxPixelSize: 600)
                guard !Task.isCancelled else { return }
                logoImage = loaded
            }
        }
    }

    private var heroHeader: some View {
        let hue = DeterministicColorSeed.hue(for: libraryGame.game.syncID)
        // Color.clear fixes the width to the container and height to 260pt BEFORE overlaying `.fill`,
        // preventing ultra-wide Steam heroes (1920x620) from widening the ScrollView on narrower windows.
        return Color.clear
            .frame(height: 260)
            .overlay {
                if let heroImage {
                    Image(nsImage: heroImage)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                } else {
                    ZStack {
                        LinearGradient(
                            colors: [
                                Color(hue: hue, saturation: 0.42, brightness: 0.30),
                                Color(hue: (hue + 0.08).truncatingRemainder(dividingBy: 1.0), saturation: 0.34, brightness: 0.14),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        RadialGradient(
                            colors: [accentColor.opacity(0.22), Color.clear],
                            center: .topTrailing,
                            startRadius: 20,
                            endRadius: 340
                        )
                    }
                }
            }
            .overlay {
                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(0.28), location: 0.0),
                        .init(color: .black.opacity(0.18), location: 0.35),
                        .init(color: .black.opacity(0.80), location: 1.0),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .overlay(alignment: .topLeading) {
                Button {
                    onBack()
                } label: {
                    Label("Library", systemImage: "chevron.left")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            Capsule()
                                .fill(.black.opacity(0.45))
                                .overlay(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 0.75))
                        )
                }
                .buttonStyle(.plain)
                .padding(18)
            }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 8) {
                    if let logoImage {
                        Image(nsImage: logoImage)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(maxWidth: 320, maxHeight: 74, alignment: .leading)
                            .shadow(color: .black.opacity(0.45), radius: 8, y: 3)
                    } else {
                        Text(libraryGame.game.title)
                            .font(.system(size: 32, weight: .bold))
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
                            .lineLimit(2)
                    }

                    HStack(spacing: 10) {
                        Label(libraryGame.game.platformSystem.displayName, systemImage: libraryGame.game.platformSystem.sfSymbolName)
                        if let primary = libraryGame.primaryInstallation {
                            Text("·")
                            Text(buildLabel(primary))
                        } else {
                            Text("·")
                            Text("Not Installed")
                        }
                        if libraryGame.hasUpdateAvailable {
                            Text("·")
                            Label("Update Available", systemImage: "arrow.down.circle.fill")
                                .foregroundStyle(.orange)
                        }
                    }
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.white.opacity(0.88))
                }
                .padding(22)
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
            }
    }

    private var actionBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Button {
                    if let primary = libraryGame.primaryInstallation {
                        let target = primary.customExecutablePath ?? primary.executablePath ?? primary.installPath
                        launchNote = "Game launching is coming soon. Resolved target: \(target)"
                    } else {
                        launchNote = "Remote installation is coming soon."
                    }
                } label: {
                    Label(libraryGame.isInstalled ? "Play" : "Install", systemImage: libraryGame.isInstalled ? "play.fill" : "arrow.down.circle")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 22)
                        .padding(.vertical, 9)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(LarTheme.brandFill)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(.white.opacity(0.18), lineWidth: 0.75)
                        )
                }
                .buttonStyle(.plain)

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
                HStack(spacing: 8) {
                    Image(systemName: "info.circle")
                        .foregroundStyle(.secondary)
                    Text(launchNote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(0.05))
                )
            }
        }
    }

    private var infoGrid: some View {
        HStack(spacing: 14) {
            statCard(
                title: "Playtime",
                value: AppState.formatPlaytime(seconds: libraryGame.combinedPlaytimeSeconds),
                icon: "clock",
                subtitle: libraryGame.lastPlayedAt.map { "Last played \($0.formatted(date: .abbreviated, time: .omitted))" } ?? "No recorded sessions"
            )
            statCard(
                title: "Display Mode",
                value: effectiveDisplayPolicy.title,
                icon: "macwindow",
                subtitle: libraryGame.override?.displayPolicy != nil ? "Per-game override" : "Global default"
            )
            statCard(
                title: "Save Vault",
                value: "Not Configured",
                icon: "externaldrive.badge.checkmark",
                subtitle: "Automatic snapshots coming soon"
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
                .lineLimit(1)
            if let subtitle {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.7))
        )
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        }
    }

    private var installationsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Installations")
                .font(.headline)

            if libraryGame.installations.isEmpty {
                Text("Not currently installed on this Mac.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color(nsColor: .controlBackgroundColor).opacity(0.55))
                    )
            } else {
                ForEach(libraryGame.installations) { inst in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 8) {
                                Text(buildLabel(inst))
                                    .font(.subheadline.weight(.semibold))
                                if inst.id == libraryGame.primaryInstallation?.id && libraryGame.installations.count > 1 {
                                    Text("Primary")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(accentColor)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(accentColor.opacity(colorScheme == .dark ? 0.22 : 0.12)))
                                }
                            }
                            Text(inst.installPath)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                        Button("Reveal in Finder") {
                            NSWorkspace.shared.selectFile(
                                inst.customExecutablePath ?? inst.executablePath ?? inst.installPath,
                                inFileViewerRootedAtPath: ""
                            )
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(12)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color(nsColor: .controlBackgroundColor).opacity(0.7))
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                    }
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
