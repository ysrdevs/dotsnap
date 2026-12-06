import AppKit

/// Checks that run inside the app. Each prints a line for every check and a last line with the count.
@MainActor
enum SelfTest {
    private(set) static var failed = 0
    private(set) static var count = 0

    static func check(_ ok: Bool, _ what: String) {
        count += 1
        if !ok { failed += 1 }
        print(ok ? "ok   \(what)" : "FAILED \(what)")
    }

    static func finish() -> Int {
        print(failed == 0 ? "all \(count) checks pass" : "\(failed) of \(count) FAILED")
        return failed
    }

    static func run(_ name: String) async -> Int {
        failed = 0
        count = 0
        switch name {
        case "core": return await CoreSelfTest.run()
        case "update": return await UpdateSelfTest.run()
        case "screen": return await ScreenSelfTest.run()
        default:
            print("no such check: \(name)")
            return 1
        }
    }
}
