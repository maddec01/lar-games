import LarGamesCore
import SwiftUI

/// The window's first page: the game to go back to, then shelves of what was played, kept and added lately.
struct HomeOverviewView: View {
    @Bindable var appState: AppState

    var body: some View {
        Group {
            if appState.library.all.isEmpty { welcome } else { shelves }
        }
        .toolbar { CouchModeToolbarItem(appState: appState) }
    }

    @ViewBuilder
    private var shelves: some View {
        let library = appState.library
        LarPage(maxWidth: nil) {
            if let featured = library.recentlyPlayed.first ?? library.favorites.first ?? library.recentlyAdded.first {
                FeaturedGame(appState: appState, game: featured).padding(.horizontal, LarSpacing.page)
            }
            if !appState.runtimeInstalls.isEmpty {
                backgroundInstalls.padding(.horizontal, LarSpacing.page)
            }
            if !appState.isSteamConnected {
                LarNotice(
                    .info, "Add your Steam library",
                    message: "Sign in to browse and install your games, and to sync playtime and achievements."
                ) {
                    Button("Sign In with Steam…") { appState.showingSteamSignInSheet = true }
                }
                .padding(.horizontal, LarSpacing.page)
            }
            shelf("Recently Played", Array(library.recentlyPlayed.dropFirst())) { appState.open(.recentlyPlayed) }
            shelf("Favorites", library.favorites) { appState.open(.favorites) }
            shelf("Ready to Play", library.recentlyAdded) { appState.open(.allGames, filter: .installed) }
            VStack(alignment: .leading, spacing: LarSpacing.standard) {
                LarSectionLink("Systems") { appState.open(.systems) }
                PlatformGrid(appState: appState)
            }
            .padding(.horizontal, LarSpacing.page)
        }
    }

    private var backgroundInstalls: some View {
        let installs = appState.runtimeInstalls
        return VStack(alignment: .leading, spacing: LarSpacing.standard) {
            LarSectionHeader(installs.count == 1 ? "Setting Up Runtime" : "Setting Up Runtimes (\(installs.count))") {
                Button("View Runtimes") { appState.open(.runtimes) }
                    .controlSize(.small)
            }
            LarRowGroup {
                ForEach(installs) { install in
                    RuntimeProgressView(progress: install.progress, showsName: true) {
                        appState.cancelRuntimeInstall(id: install.id)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func shelf(_ title: String, _ games: [LibraryGame], open: @escaping () -> Void) -> some View {
        if !games.isEmpty {
            GameShelf(appState: appState, title: title, games: Array(games.prefix(16)), action: open)
        }
    }

    private var welcome: some View {
        VStack(spacing: LarSpacing.spacious) {
            LarMarkView(size: 56)
            VStack(spacing: LarSpacing.related) {
                Text("Welcome to Lar Games").font(.largeTitle.weight(.bold))
                Text("All your Mac, Windows and console games in one place.")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: LarSpacing.standard) {
                Button("Set Up Lar Games") { appState.showingSetupAssistant = true }
                    .buttonStyle(LarPrimaryActionStyle())
                Button("Sign In with Steam…") { appState.showingSteamSignInSheet = true }
                    .buttonStyle(.glass)
                    .controlSize(.extraLarge)
            }
        }
        .multilineTextAlignment(.center)
        .padding(LarSpacing.page)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The game played last, over its key art, ready to go on with.
private struct FeaturedGame: View {
    @Bindable var appState: AppState
    let game: LibraryGame

    var body: some View {
        let state = appState.playState(for: game)
        let shape = RoundedRectangle(cornerRadius: LarMetrics.cardCornerRadius, style: .continuous)
        HStack(alignment: .bottom, spacing: LarSpacing.spacious) {
            if game.artwork[.hero] == nil {
                let height: CGFloat = 180
                GameCoverView(
                    game: game, width: floor(height * game.coverAspect(mode: .nativeBoxShape)), height: height,
                    cacheRoot: appState.paths.artworkCacheDirectory
                )
            }
            VStack(alignment: .leading, spacing: LarSpacing.standard) {
                GameTitleArt(game: game, cacheRoot: appState.paths.artworkCacheDirectory)
                GameFactsLine(appState: appState, game: game, showsPlay: true)
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.85))
                HStack(spacing: LarSpacing.standard) {
                    Button(state.title, systemImage: state.systemImage) { Task { await appState.play(game) } }
                        .buttonStyle(LarPrimaryActionStyle(tint: state.tint))
                        .disabled(!state.isActionable)
                    Button("Show Details", systemImage: "info") { appState.open(game) }
                        .buttonStyle(LarGlassCircleStyle())
                        .help("Show Details")
                }
                .padding(.top, LarSpacing.compact)
            }
            Spacer(minLength: 0)
        }
        .padding(LarSpacing.spacious)
        .frame(maxWidth: .infinity, minHeight: 300, alignment: .bottomLeading)
        .background {
            GameBackdrop(game: game, cacheRoot: appState.paths.artworkCacheDirectory)
                .overlay {
                    LinearGradient(
                        colors: [.black.opacity(0.72), .black.opacity(0.05)], startPoint: .bottomLeading,
                        endPoint: .topTrailing
                    )
                }
        }
        .clipShape(shape)
        .overlay { shape.strokeBorder(LarColor.separator, lineWidth: 0.5) }
        .environment(\.colorScheme, .dark)
        .contentShape(shape)
        .onTapGesture { appState.open(game) }
        .contextMenu { GameMenuItems(appState: appState, game: game) }
    }
}
