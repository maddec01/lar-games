import LarGamesCore
import SwiftUI

/// Finds any game in the library, and before anything is typed offers the platforms to browse.
struct SearchView: View {
    @Bindable var appState: AppState
    let navigator: GridNavigator
    @FocusState.Binding var focus: WindowFocus?
    @State private var isFieldFocused = false

    var body: some View {
        Group {
            if appState.library.all.isEmpty {
                ContentUnavailableView(
                    "No Games Yet", systemImage: "gamecontroller",
                    description: Text("Add your Steam library or a folder of games to search it.")
                )
                .toolbar { CouchModeToolbarItem(appState: appState) }
            } else if appState.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                suggestions.toolbar { CouchModeToolbarItem(appState: appState) }
            } else {
                LibraryGridView(appState: appState, navigator: navigator)
                    .focusable()
                    .focusEffectDisabled()
                    .focused($focus, equals: .page)
            }
        }
        .searchable(
            text: $appState.searchText, isPresented: $isFieldFocused, placement: .toolbar, prompt: "Games and Systems"
        )
        // From the field to its results, for the arrow keys to move through.
        .onSubmit(of: .search) { focus = .page }
        // Asked for by opening the page, not by coming back to its results from a game.
        .onChange(of: appState.isSearchFocusRequested, initial: true) { _, isRequested in
            guard isRequested else { return }
            appState.isSearchFocusRequested = false
            isFieldFocused = true
        }
    }

    private var suggestions: some View {
        LarPage(maxWidth: nil) {
            if !appState.library.platforms.isEmpty {
                VStack(alignment: .leading, spacing: LarSpacing.standard) {
                    LarSectionHeader("Browse Systems")
                    PlatformGrid(appState: appState)
                }
                .padding(.horizontal, LarSpacing.page)
            }
            if !appState.library.recentlyPlayed.isEmpty {
                GameShelf(
                    appState: appState, title: "Recently Played", games: Array(appState.library.recentlyPlayed.prefix(12))
                ) { appState.open(.recentlyPlayed) }
            }
        }
    }
}

/// The library's platforms as tiles that open their games.
struct PlatformGrid: View {
    @Bindable var appState: AppState

    var body: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 200, maximum: 320), spacing: LarSpacing.standard)],
            spacing: LarSpacing.standard
        ) {
            ForEach(appState.library.platforms) { platform in
                Button {
                    appState.open(.platform(platform.system))
                } label: {
                    HStack(spacing: LarSpacing.standard) {
                        LarPlatformTile(system: platform.system)
                        VStack(alignment: .leading, spacing: LarSpacing.hairline) {
                            Text(platform.system.displayName).font(.callout.weight(.semibold)).larSingleLine()
                            Text(platform.count == 1 ? "1 game" : "\(platform.count) games")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                }
                .buttonStyle(LarCardButtonStyle())
            }
        }
    }
}
