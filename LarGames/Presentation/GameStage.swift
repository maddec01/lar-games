import AppKit
import LarGamesCore
import Observation
import SwiftUI

/// What the launch screen shows while a game starts.
@MainActor
@Observable
final class GameStageModel {
    fileprivate(set) var game: LibraryGame?
    fileprivate(set) var cacheRoot = URL(fileURLWithPath: "/")
    /// Whether Lar Games' own window shows the launch screen over its pages.
    fileprivate(set) var isInMainWindow = false
    /// Plain black, used behind a running game and while returning to a fullscreen library.
    var isBlank = false
    var status = ""
    var hint: String?
    var showsSteamButton = false
    var onDismiss: () -> Void = {}
    var onShowSteam: () -> Void = {}

    func prepare(game: LibraryGame, cacheRoot: URL) {
        self.game = game
        self.cacheRoot = cacheRoot
        isBlank = false
        hint = nil
    }
}

/// Borderless window that macOS would otherwise push below the menu bar.
final class GameStageWindow: NSWindow {
    var onCancel: () -> Void = {}

    override var canBecomeKey: Bool { !ignoresMouseEvents }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override func cancelOperation(_ sender: Any?) { onCancel() }
}

/// Shows the launch screen while a game starts, and a black surround behind games that don't fill the display.
///
/// The launch screen is part of Lar Games' window, which hides a smaller game window until that is ready. When Lar
/// Games is itself fullscreen, the game opens on another Space and macOS would slide past the desktop on the
/// way, so the same screen covers the display instead, looking no different from the window it covers.
@MainActor
final class GameStage {
    enum Mode: Equatable {
        case hidden
        /// In front of the game while it starts.
        case covering
        /// Directly behind another app's window, on that window's Space.
        case behind(windowNumber: Int)
    }

    let model = GameStageModel()
    weak var mainWindow: NSWindow?
    private(set) var mode: Mode = .hidden
    private var backdrop: GameStageWindow?
    /// Above the menu bar, the Dock, and Wine's fullscreen level, but below system menus and tooltips.
    private static let coveringLevel = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 4)

    /// Whether a launch started now would be shown in Lar Games' window.
    var fitsInMainWindow: Bool {
        guard let mainWindow else { return false }
        return mainWindow.isVisible && !mainWindow.isMiniaturized && !mainWindow.styleMask.contains(.fullScreen)
    }

    /// Puts the launch screen in front.
    func cover(screen: NSScreen, takeFocus: Bool) {
        mode = .covering
        guard !model.isInMainWindow, !fitsInMainWindow else { return coverInMainWindow(takeFocus: takeFocus) }
        let window = backdrop ?? makeBackdrop()
        backdrop = window
        window.ignoresMouseEvents = false
        window.level = Self.coveringLevel
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.setFrame(screen.frame, display: true)
        // Cancels any fade still running from an earlier reveal.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            window.animator().alphaValue = 1
        }
        if takeFocus {
            window.makeKeyAndOrderFront(nil)
        } else {
            window.orderFrontRegardless()
        }
    }

    private func coverInMainWindow(takeFocus: Bool) {
        guard let mainWindow else { return }
        withAnimation(LarMotion.reveal) { model.isInMainWindow = true }
        // Above the game's window while it is being arranged, but never above the menu bar or system prompts.
        mainWindow.level = .floating
        mainWindow.collectionBehavior.insert(.managed)
        if takeFocus {
            mainWindow.makeKeyAndOrderFront(nil)
        } else {
            mainWindow.orderFrontRegardless()
        }
    }

    /// Whether the launch screen covers nearly all of a window placed here, measured from the top left of the primary display.
    func hides(_ frame: CGRect) -> Bool {
        guard model.isInMainWindow else { return true }
        guard let mainWindow, let primary = NSScreen.screens.first else { return false }
        var own = mainWindow.frame
        own.origin.y = primary.frame.maxY - own.maxY
        let covered = own.intersection(frame)
        return covered.width * covered.height >= frame.width * frame.height * 0.85
    }

    /// Lets another window in front without ending the launch screen.
    func stepBehind(_ windowNumber: Int, screen: NSScreen) {
        guard model.isInMainWindow else { return placeBackdrop(behind: windowNumber, screen: screen) }
        mode = .behind(windowNumber: windowNumber)
        mainWindow?.level = .normal
        mainWindow?.order(.below, relativeTo: windowNumber)
    }

    /// Lets every other app in front of Lar Games' window again, when the user turns to one.
    func stopFloating() {
        if model.isInMainWindow { mainWindow?.level = .normal }
    }

    /// Ends the launch screen. `gameWindow` is the game's window when it shares the Space with Lar Games, which
    /// then goes behind it; with `needsBackdrop` a black surround separates the two.
    func reveal(gameWindow: Int? = nil, needsBackdrop: Bool = false, screen: NSScreen? = nil) {
        guard mode != .hidden else { return }
        let wasInMainWindow = model.isInMainWindow
        if wasInMainWindow {
            mainWindow?.level = .normal
            if let gameWindow { mainWindow?.order(.below, relativeTo: gameWindow) }
            withAnimation(LarMotion.reveal) { model.isInMainWindow = false }
        }
        if needsBackdrop, let gameWindow, let screen {
            placeBackdrop(behind: gameWindow, screen: screen)
        } else {
            mode = .hidden
            if let backdrop, backdrop.isVisible { fadeOut(backdrop) }
        }
    }

    private func placeBackdrop(behind windowNumber: Int, screen: NSScreen) {
        let window = backdrop ?? makeBackdrop()
        backdrop = window
        mode = .behind(windowNumber: windowNumber)
        model.isBlank = true
        window.ignoresMouseEvents = true
        window.collectionBehavior = [.stationary, .ignoresCycle]
        window.level = .normal
        window.setFrame(screen.frame, display: true)
        window.alphaValue = 1
        window.order(.below, relativeTo: windowNumber)
    }

    private func fadeOut(_ window: GameStageWindow) {
        window.ignoresMouseEvents = true
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.28
            window.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                // A new launch may have brought it back during the fade.
                guard let self, self.mode == .hidden else { return }
                self.backdrop?.orderOut(nil)
            }
        })
    }

    private func makeBackdrop() -> GameStageWindow {
        let window = GameStageWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.backgroundColor = .black
        window.isOpaque = true
        window.hasShadow = false
        window.animationBehavior = .none
        window.isExcludedFromWindowsMenu = true
        window.title = "Lar Games"
        window.contentView = NSHostingView(rootView: GameLaunchScreen(model: model, isBlank: { [model] in model.isBlank }))
        window.onCancel = { [model] in model.onDismiss() }
        return window
    }
}

/// A game's key art and logo while it starts, filling whatever shows it.
struct GameLaunchScreen: View {
    let model: GameStageModel
    var isBlank: @MainActor () -> Bool = { false }

    var body: some View {
        ZStack {
            Color.black
            if let game = model.game, !isBlank() {
                GameBackdrop(game: game, cacheRoot: model.cacheRoot).opacity(0.4)
                LinearGradient(colors: [.black.opacity(0.1), .black.opacity(0.85)], startPoint: .top, endPoint: .bottom)
                content(game).padding(LarSpacing.page)
            }
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .ignoresSafeArea()
        .animation(LarMotion.reveal, value: model.hint)
    }

    private func content(_ game: LibraryGame) -> some View {
        VStack(spacing: LarSpacing.spacious) {
            title(game)
            HStack(spacing: LarSpacing.related) {
                ProgressView().controlSize(.small)
                Text(model.status).font(.title3).foregroundStyle(.secondary)
            }
            if let hint = model.hint {
                VStack(spacing: LarSpacing.standard) {
                    Text(hint)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    HStack(spacing: LarSpacing.standard) {
                        if model.showsSteamButton {
                            Button("Show Steam") { model.onShowSteam() }
                        }
                        Button(model.isInMainWindow ? "Back to Library" : "Show Desktop") { model.onDismiss() }
                    }
                    .controlSize(.large)
                }
                .transition(.opacity)
            }
        }
    }

    private func title(_ game: LibraryGame) -> some View {
        GameArtwork(
            game: game, slot: .logo, cacheRoot: model.cacheRoot, pixelSize: 800, treatment: .trimmed
        ) { logo in
            if let logo {
                Image(nsImage: logo).resizable().scaledToFit().frame(maxWidth: 420, maxHeight: 160)
            } else {
                Text(verbatim: game.game.title)
                    .font(.system(size: 42, weight: .bold))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(game.game.title)
        .accessibilityAddTraits(.isHeader)
    }
}
