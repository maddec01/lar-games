import CoreGraphics
import Foundation
import LarGamesCore

/// Packed shelf row where every card shares the EXACT same artwork height (`rowHeight`)
/// and scales its width to its natural box or artwork aspect ratio — zero vertical gaps and zero cropped art.
struct ShelfRow: Identifiable {
    struct Entry: Identifiable {
        let game: LibraryGame
        let width: CGFloat
        let aspectRatio: CGFloat
        var id: String { game.id }
    }

    let index: Int
    let artworkHeight: CGFloat
    let entries: [Entry]
    var id: Int { index }
}

/// Pure, deterministic equal-row-height shelf packer (macOS Photos / physical game shelf style).
enum AdaptiveShelfPacker {
    /// Packs games into justified equal-row-height rows for `nativeBoxShape`, or uniform 2:3 rows for `uniformPoster`.
    static func pack(
        games: [LibraryGame],
        availableWidth: CGFloat,
        mode: GridAspectMode,
        artworkAspects: [String: Double],
        spacing: CGFloat = 18,
        targetRowHeight: CGFloat = 216
    ) -> [ShelfRow] {
        guard !games.isEmpty, availableWidth > 120 else { return [] }

        switch mode {
        case .uniformPoster:
            let minCardWidth: CGFloat = 152
            let maxCardWidth: CGFloat = 188
            let count = max(1, Int(floor((availableWidth + spacing) / (minCardWidth + spacing))))
            let rawWidth = (availableWidth - CGFloat(count - 1) * spacing) / CGFloat(count)
            let cardWidth = min(maxCardWidth, max(minCardWidth, rawWidth))
            let posterAspect: CGFloat = 2.0 / 3.0
            let rowHeight = floor(cardWidth / posterAspect)

            var rows: [ShelfRow] = []
            var rowIndex = 0
            var cursor = 0
            while cursor < games.count {
                let end = min(cursor + count, games.count)
                let slice = games[cursor..<end]
                let entries = slice.map { ShelfRow.Entry(game: $0, width: cardWidth, aspectRatio: posterAspect) }
                rows.append(ShelfRow(index: rowIndex, artworkHeight: rowHeight, entries: entries))
                rowIndex += 1
                cursor = end
            }
            return rows

        case .nativeBoxShape:
            let minRowHeight: CGFloat = 154
            let maxRowHeight: CGFloat = 244
            var rows: [ShelfRow] = []
            var currentBatch: [(game: LibraryGame, aspect: CGFloat)] = []
            var aspectSum: CGFloat = 0

            func flushRow(justify: Bool) {
                guard !currentBatch.isEmpty else { return }
                let gaps = CGFloat(max(0, currentBatch.count - 1)) * spacing
                let usableWidth = max(120, availableWidth - gaps)
                let rowHeight: CGFloat
                if justify {
                    let exact = usableWidth / max(aspectSum, 0.1)
                    rowHeight = min(maxRowHeight, max(minRowHeight, exact))
                } else {
                    // Last partial row stays natural height without stretching awkwardly across the whole window.
                    let natural = min(targetRowHeight, usableWidth / max(aspectSum, 0.1))
                    rowHeight = max(minRowHeight, natural)
                }

                let entries = currentBatch.map { item in
                    ShelfRow.Entry(
                        game: item.game,
                        width: max(96, floor(rowHeight * item.aspect)),
                        aspectRatio: item.aspect
                    )
                }
                rows.append(ShelfRow(index: rows.count, artworkHeight: floor(rowHeight), entries: entries))
                currentBatch.removeAll(keepingCapacity: true)
                aspectSum = 0
            }

            for game in games {
                let aspect = CGFloat(resolvedAspect(for: game, artworkAspects: artworkAspects))
                let nextCount = currentBatch.count + 1
                let nextGaps = CGFloat(max(0, nextCount - 1)) * spacing
                let nextWidthAtTarget = (aspectSum + aspect) * targetRowHeight + nextGaps

                if !currentBatch.isEmpty && nextWidthAtTarget > availableWidth + (targetRowHeight * 0.28) {
                    flushRow(justify: true)
                }
                currentBatch.append((game, aspect))
                aspectSum += aspect

                // If adding this item fills the row cleanly (within 92%..115% of available width), flush justified.
                let curGaps = CGFloat(max(0, currentBatch.count - 1)) * spacing
                let curWidthAtTarget = aspectSum * targetRowHeight + curGaps
                if curWidthAtTarget >= availableWidth * 0.92 {
                    flushRow(justify: true)
                }
            }
            flushRow(justify: false)
            return rows
        }
    }

    /// Computes true aspect ratio from loaded artwork dimensions when available (so 460x215 Steam headers,
    /// wide SNES boxes, square GB covers, and tall PSP cases each get their exact uncropped shape!),
    /// falling back to the platform's authentic physical box ratio.
    static func resolvedAspect(for game: LibraryGame, artworkAspects: [String: Double]) -> Double {
        if let measured = artworkAspects[game.id], measured > 0.2 {
            return min(max(measured, 0.56), 2.20)
        }
        return min(max(game.game.platformSystem.nativeBoxAspectRatio, 0.56), 2.20)
    }

    /// Computes natural 2D spatial neighbor when navigating justified variable-width rows with a gamepad.
    static func moveSelection(
        from currentID: String?,
        in rows: [ShelfRow],
        direction: GamepadCommand
    ) -> String? {
        guard !rows.isEmpty else { return nil }
        let flat = rows.flatMap(\.entries)
        guard !flat.isEmpty else { return nil }

        guard let currentID,
              let rowIdx = rows.firstIndex(where: { $0.entries.contains { $0.id == currentID } }),
              let colIdx = rows[rowIdx].entries.firstIndex(where: { $0.id == currentID })
        else {
            return flat.first?.id
        }

        switch direction {
        case .moveRight:
            if let flatIdx = flat.firstIndex(where: { $0.id == currentID }) {
                return flat[min(flatIdx + 1, flat.count - 1)].id
            }
            return currentID
        case .moveLeft:
            if let flatIdx = flat.firstIndex(where: { $0.id == currentID }) {
                return flat[max(flatIdx - 1, 0)].id
            }
            return currentID
        case .moveDown, .moveUp:
            let targetRowIdx = direction == .moveDown
                ? min(rowIdx + 1, rows.count - 1)
                : max(rowIdx - 1, 0)
            guard targetRowIdx != rowIdx else { return currentID }
            // Match horizontal center X to jump straight vertically across variable-width rows!
            let currentCenterX = centerX(ofColumn: colIdx, in: rows[rowIdx])
            let targetRow = rows[targetRowIdx]
            var bestEntry = targetRow.entries[0]
            var bestDist = CGFloat.greatestFiniteMagnitude
            for (idx, entry) in targetRow.entries.enumerated() {
                let dist = abs(centerX(ofColumn: idx, in: targetRow) - currentCenterX)
                if dist < bestDist {
                    bestDist = dist
                    bestEntry = entry
                }
            }
            return bestEntry.id
        default:
            return currentID
        }
    }

    private static func centerX(ofColumn col: Int, in row: ShelfRow, spacing: CGFloat = 18) -> CGFloat {
        var x: CGFloat = 0
        for idx in 0..<col {
            x += row.entries[idx].width + spacing
        }
        return x + row.entries[col].width / 2
    }
}
