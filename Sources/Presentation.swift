import Foundation

extension Status {
    /// Template image for the most urgent session in the menu bar.
    var face: String {
        switch self {
        case .needsApproval: return "mochiMenuApproval"
        case .needsYou: return "mochiMenuAsking"
        case .maybeWaiting: return "mochiMenuMaybe"
        case .working: return "mochiMenuWorking"
        case .done: return "mochiMenuDone"
        case .idle: return "mochiMenu"
        }
    }

    /// One menu row may stand for several sessions. Count them before collapsing.
    static func badges(_ all: [Status]) -> [(Status, Int)] {
        guard let top = all.max(), top != .idle else { return [] }
        return (top == .working ? [top] : [top, .working]).compactMap { state in
            let n = all.filter { $0 == state }.count
            return n > 0 ? (state, n) : nil
        }
    }
}

enum WindowMatch {
    /// Match a whole project name. Without a unique hit use an app summary.
    static func index(title: String, names: [String]) -> Int? {
        guard !title.isEmpty else { return nil }
        let separators = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-.")).inverted
        let matches = names.indices.filter { i in
            let name = names[i]
            guard !name.isEmpty else { return false }
            var search = title.startIndex..<title.endIndex
            while let hit = title.range(of: name, options: [], range: search) {
                let left = title[..<hit.lowerBound].unicodeScalars.last
                let right = title[hit.upperBound...].unicodeScalars.first
                if left.map(separators.contains) != false && right.map(separators.contains) != false { return true }
                search = hit.upperBound..<title.endIndex
            }
            return false
        }
        return matches.count == 1 ? matches[0] : nil
    }
}
