import CoreGraphics

func checkWindows() throws {
    let frame = CGRect(x: 20, y: 40, width: 1000, height: 700)
    func window(_ id: UInt32, _ title: String, visible: Bool = false) -> WindowInfo {
        WindowInfo(id: id, pid: 7, layer: 0, frame: frame, onScreen: visible, title: title)
    }
    let a = window(1, "A"), b = window(2, "B"), helper = window(3, " "), c = window(4, "", visible: true)
    check(Windows.pick([a, b, helper, c], pids: [7]).map(\.id) == [4, 1, 2],
          "visible windows come first, followed by titled windows on other desktops or in the Dock")
    check(Windows.pick([a, helper, b], pids: [7]) == [a, b], "keep multiple named windows even when all are hidden")
    check(Windows.pick([helper, window(5, "")], pids: [7]).count == 1, "only one untitled fallback per hidden app")

    let moved = frame.offsetBy(dx: 100, dy: 100)
    check(Windows.match(b, in: [("A", frame), ("B", frame)]) == 1, "title distinguishes overlapping windows")
    check(Windows.match(b, in: [("B", moved), ("B", frame)]) == 1, "geometry distinguishes repeated titles")
    check(Windows.match(b, in: [("A", frame), ("B", nil)]) == 1, "unique title works without a minimized window's frame")
    check(Windows.match(c, in: [("A", frame), ("B", frame)]) == nil, "do not raise an arbitrary window on a tie")
    check(Windows.match(c, in: [("A", moved), ("B", frame)]) == 1, "unique frame works without screen recording")

    let area = CGRect(x: 48, y: 48, width: 704, height: 470)
    let frames = Windows.layout(Array(repeating: frame.size, count: 155), in: area, gap: 32, label: 34)
    check(frames.count == 155 && frames.allSatisfy { $0.width > 0 && $0.height > 0 && area.insetBy(dx: -1, dy: -1).contains($0) },
          "a crowded overview still has a frame for every card")
    check(Windows.next(from: 0, dx: 1, dy: 0, []) == 0, "arrow keys are safe before layout")
}
