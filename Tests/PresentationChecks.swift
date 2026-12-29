import Foundation

func checkPresentation() throws {
    check(Status.needsYou.face == "mochiMenuAsking", "a question uses the tilted face with a question mark")
    check(Status.needsApproval.face == "mochiMenuApproval", "an approval uses the waiting face with paws")
    let prompts: [Status] = [.needsYou, .working, .needsApproval]
    check(prompts.max() == .needsApproval && Status.badges(prompts).map(\.0) == [.needsApproval, .working],
          "the approval face and badge take priority over questions")
    check(Status.maybeWaiting.face == "mochiMenuMaybe", "an uncertain wait keeps its own expression")
    let badges = Status.badges([.done, .working, .working])
    check(badges.map(\.0) == [.done, .working] && badges.map(\.1) == [1, 2], "mixed sessions in one app keep their counts")
    check(Status.badges([.working, .working]).count == 1 && Status.badges([.idle]).isEmpty, "no duplicate or idle badges")
    let names = ["App", "MyApp", "项目乙"]
    check(WindowMatch.index(title: "MyApp — Codex", names: names) == 1, "no substring-only terminal match")
    check(WindowMatch.index(title: "cd /w/项目乙", names: names) == 2, "a Chinese project in a terminal title")
    check(WindowMatch.index(title: "App | MyApp", names: names) == nil, "ambiguous titles use a host summary")
    check(WindowMatch.index(title: "", names: names) == nil, "missing title uses a host summary")
    try checkOrca()
}
