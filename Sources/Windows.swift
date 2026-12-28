import CoreGraphics
import Foundation

// Which windows the overview shows and where. No AppKit, so it can be tested on its own.

struct WindowInfo: Equatable {
    var id: UInt32
    var pid: Int32
    var layer: Int
    var frame: CGRect          // from the top left of the main screen
    var onScreen: Bool
    var title: String          // empty without permission to record the screen
}

enum Windows {
    /// `all` is front to back. The result keeps the order of `pids`.
    static func pick(_ all: [WindowInfo], pids: [Int32]) -> [WindowInfo] {
        pids.flatMap { pid -> [WindowInfo] in
            let own = all.filter {
                $0.pid == pid && $0.layer == 0 && $0.frame.width.isFinite && $0.frame.height.isFinite
                    && $0.frame.width >= 200 && $0.frame.height >= 120
            }
            let visible = own.filter(\.onScreen)
            // Keep titled windows on other desktops and in the Dock. Untitled hidden
            // windows may be internal helpers, so use only one as a last resort.
            let hidden = own.filter { !$0.onScreen && !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            if !visible.isEmpty || !hidden.isEmpty { return visible + hidden }
            return own.max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }.map { [$0] } ?? []
        }
    }

    /// Accessibility windows have no public CG window number. Use the title to
    /// distinguish identical frames, and avoid guessing if several still match.
    static func match(_ window: WindowInfo, in candidates: [(title: String, frame: CGRect?)]) -> Int? {
        let named = candidates.indices.filter { !window.title.isEmpty && candidates[$0].title == window.title }
        if named.count == 1 { return named[0] }
        let matches = (named.isEmpty ? Array(candidates.indices) : named).filter { i in
            guard let frame = candidates[i].frame else { return false }
            return abs(frame.minX - window.frame.minX) < 2 && abs(frame.minY - window.frame.minY) < 2
                && abs(frame.width - window.frame.width) < 2 && abs(frame.height - window.frame.height) < 2
        }
        return matches.count == 1 ? matches[0] : nil
    }

    /// Rows of equal height, as large as fits, in reading order. No window is shown larger than it is.
    /// `label` is the room kept under each window.
    static func layout(_ sizes: [CGSize], in area: CGRect, gap: CGFloat, label: CGFloat) -> [CGRect] {
        guard !sizes.isEmpty, area.width > 0, area.height > 0 else { return [] }
        let label = min(label, area.height / 2)
        let shapes = sizes.map { max($0.width, 1) / max($0.height, 1) }
        var best: (height: CGFloat, rows: [Range<Int>]) = (0, [])
        for count in 1...sizes.count {
            let rows = split(shapes, into: count)
            let room = (area.height - gap * CGFloat(rows.count - 1)) / CGFloat(rows.count) - label
            if room <= 0 { break }
            let height = rows.map { (area.width - gap * CGFloat($0.count - 1)) / shapes[$0].reduce(0, +) }.reduce(room, min)
            if height > best.height { best = (height, rows) }
        }
        // On small screens the gaps alone can take up all the space.
        if best.height < 16 && gap > 0 {
            return layout(sizes, in: area, gap: gap >= 2 ? gap / 2 : 0, label: label)
        }
        var out: [CGRect] = []
        let used = CGFloat(best.rows.count) * (best.height + label + gap) - gap
        var y = area.minY + (area.height - used) / 2
        for row in best.rows {
            let fitted = row.map { i -> CGSize in
                let h = min(best.height, sizes[i].height)
                return CGSize(width: h * shapes[i], height: h)
            }
            var x = area.midX - (fitted.map(\.width).reduce(0, +) + gap * CGFloat(row.count - 1)) / 2
            for size in fitted {
                out.append(CGRect(x: x, y: y + best.height - size.height, width: size.width, height: size.height))
                x += size.width + gap
            }
            y += best.height + label + gap
        }
        return out
    }

    /// Cuts the list into rows of about the same width.
    private static func split(_ shapes: [CGFloat], into count: Int) -> [Range<Int>] {
        let target = shapes.reduce(0, +) / CGFloat(count)
        var rows: [Range<Int>] = [], start = 0, sum: CGFloat = 0
        for (i, shape) in shapes.enumerated() {
            if i > start, rows.count < count - 1, sum + shape / 2 > target * CGFloat(rows.count + 1) {
                rows.append(start..<i)
                start = i
            }
            sum += shape
        }
        return rows + [start..<shapes.count]
    }

    /// The window that an arrow key goes to.
    static func next(from i: Int, dx: CGFloat, dy: CGFloat, _ frames: [CGRect]) -> Int {
        guard frames.indices.contains(i) else { return i }
        let from = CGPoint(x: frames[i].midX, y: frames[i].midY)
        func cost(_ f: CGRect) -> CGFloat? {
            let x = f.midX - from.x, y = f.midY - from.y
            let along = x * dx + y * dy, across = abs(x * dy) + abs(y * dx)
            return along > 1 && along > across / 4 ? along + across * 2 : nil
        }
        return frames.indices.filter { $0 != i }.compactMap { j in cost(frames[j]).map { (j, $0) } }.min { $0.1 < $1.1 }?.0 ?? i
    }
}
