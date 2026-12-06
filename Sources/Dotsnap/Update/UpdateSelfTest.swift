import AppKit

/// `Dotsnap --self-test update`: versions, GitHub's answer, the notes, and the signature rule.
///
/// With DOTSNAP_UPDATE_TEST_IMAGE=<a Dotsnap disk image> it also runs a whole install, on a copy of this app
/// made in the scratch folder: download (from the file), check, put in place. An image Apple has notarized goes
/// through under the real rule. One that Apple has never seen has to be refused under it; the steps after the
/// check are then tried under a stand-in rule that only asks for the app's identifier. The app this runs from
/// is never touched, nothing is started, and nothing is asked of the network.
@MainActor
enum UpdateSelfTest {
    /// A rule for the checks alone: Dotsnap by its identifier, whoever signed it.
    private static let standIn = "identifier \"\(App.bundleID)\""

    static func run() async -> Int {
        versions()
        feed()
        notes()
        await model()
        let fm = FileManager.default
        let scratch = App.home.appendingPathComponent("UpdateTest-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: scratch) }
        await dailyLook(scratch)
        signatures(scratch)
        if let image = App.environment["DOTSNAP_UPDATE_TEST_IMAGE"] {
            await install(from: image, scratch: scratch)
        } else {
            print("     no install: DOTSNAP_UPDATE_TEST_IMAGE is not set")
        }
        print(SelfTest.failed == 0 ? "all \(SelfTest.count) checks pass" : "\(SelfTest.failed) of \(SelfTest.count) FAILED")
        return SelfTest.failed
    }

    private static func version(_ text: String) -> AppVersion { AppVersion(text)! }

    private static func versions() {
        SelfTest.check(version("2.10") > version("2.9"), "2.10 comes after 2.9")
        SelfTest.check(version("1.0.1") > version("1.0"), "1.0.1 comes after 1.0")
        SelfTest.check(version("2.0.10") > version("2.0.9"), "2.0.10 comes after 2.0.9")
        SelfTest.check(version("v2.1") == version("2.1.0"), "v2.1 is 2.1.0")
        SelfTest.check(!(version("1.0") > version("1.0")) && !(version("1.0") > version("1.0.0")), "1.0 is not newer than itself")
        SelfTest.check(version("10.0") > version("9.9.9"), "10.0 comes after 9.9.9")
        SelfTest.check(AppVersion("latest") == nil && AppVersion("2.0-beta") == nil && AppVersion("") == nil && AppVersion("1..2") == nil && AppVersion("1.2.3.4.5") == nil, "a tag that is not a version is refused")
        SelfTest.check(AppVersion.running.description == App.version, "this copy knows its own version (\(AppVersion.running))")
    }

    private static func canned(tag: String = "v1.1", asset: String = "https://github.com/ysrdevs/dotsnap/releases/download/v1.1/Dotsnap-1.1.dmg", name: String = "Dotsnap-1.1.dmg", size: Int64 = 4_248_709) -> Data {
        Data("""
        {"tag_name":"\(tag)","name":"Dotsnap 1.1","draft":false,"prerelease":false,"html_url":"https://github.com/ysrdevs/dotsnap/releases/tag/v1.1",
         "body":"Lighter.\\r\\n\\r\\n## Fixed\\r\\n\\r\\n- One thing.\\r\\n\\r\\n## Install\\r\\n\\r\\nDownload the image below.\\r\\n\\r\\n## Checksum\\r\\n\\r\\nabc",
         "assets":[{"name":"notes.txt","browser_download_url":"https://example.com/notes.txt","size":3},{"name":"\(name)","browser_download_url":"\(asset)","size":\(size)}]}
        """.utf8)
    }

    private static func feed() {
        let parsed = UpdateFeed.parse(canned(), localFiles: false)
        SelfTest.check(parsed?.version == "1.1" && parsed?.image.lastPathComponent == "Dotsnap-1.1.dmg" && parsed?.size == 4_248_709, "GitHub's answer gives the version, the image and its size")
        SelfTest.check(parsed?.notes == "Lighter.\n\n## Fixed\n\n- One thing.", "the notes stop before Install")
        SelfTest.check(parsed?.page.absoluteString == "https://github.com/ysrdevs/dotsnap/releases/tag/v1.1", "and the release's page")
        SelfTest.check(UpdateFeed.parse(canned(asset: "http://example.com/Dotsnap-1.1.dmg"), localFiles: false) == nil, "an image that does not come over HTTPS is refused")
        SelfTest.check(UpdateFeed.parse(canned(asset: "file:///tmp/Dotsnap-1.1.dmg"), localFiles: false) == nil && UpdateFeed.parse(canned(asset: "file:///tmp/Dotsnap-1.1.dmg"), localFiles: true) != nil, "a local image is refused unless the feed is a local one")
        SelfTest.check(UpdateFeed.parse(canned(name: "Dotsnap-1.1.zip"), localFiles: false) == nil, "a release with no disk image is refused")
        SelfTest.check(UpdateFeed.parse(canned(tag: "nightly"), localFiles: false) == nil, "a release whose tag is not a version is refused")
        let text = String(decoding: canned(), as: UTF8.self)
        let draft = Data(text.replacingOccurrences(of: "\"draft\":false", with: "\"draft\":true").utf8)
        let early = Data(text.replacingOccurrences(of: "\"prerelease\":false", with: "\"prerelease\":true").utf8)
        SelfTest.check(UpdateFeed.parse(draft, localFiles: false) == nil && UpdateFeed.parse(early, localFiles: false) == nil, "a draft or a pre-release is refused")
        SelfTest.check(UpdateFeed.parse(Data("{\"message\":\"Not Found\"}".utf8), localFiles: false) == nil && UpdateFeed.parse(Data("<html>".utf8), localFiles: false) == nil, "an answer that is not a release is refused")
        SelfTest.check(UpdateFeed.source.absoluteString == "https://api.github.com/repos/ysrdevs/dotsnap/releases/latest" || UpdateFeed.override != nil, "the question goes to GitHub's latest release of \(App.repository)")
    }

    private static func notes() {
        typealias Block = UpdateNotes.Block
        let blocks = UpdateNotes.blocks("Lighter.\n\n## New\n\n- **One** thing\n  that runs on.\n- Another, with `code`.\n  - Inside it.\n\n1. First\n2. Second\n\n```\nopen -a Dotsnap\n```\n<!-- a note to self -->\n---\n> Said")
        let wanted: [Block] = [
            .paragraph("Lighter."), .heading(2, "New"),
            .entry(level: 0, marker: nil, text: "**One** thing that runs on."), .entry(level: 0, marker: nil, text: "Another, with `code`."), .entry(level: 1, marker: nil, text: "Inside it."),
            .entry(level: 0, marker: "1.", text: "First"), .entry(level: 0, marker: "2.", text: "Second"),
            .code("open -a Dotsnap"), .rule, .quote("Said"),
        ]
        SelfTest.check(blocks == wanted, "release notes are read as headings, lists, code, rules and quotations")
        if blocks != wanted { print("     got \(blocks)") }

        let plain = UpdateNotes.inline("**Bold**, *slanted*, `code_here`, snake_case, 2 * 3, a [link](https://example.com/a) and ~~gone~~.", font: Look.font(13), color: Look.label, accent: Look.accent)
        SelfTest.check(plain.string == "Bold, slanted, \u{200A}code_here\u{200A}, snake_case, 2 * 3, a link and gone.", "the marks of Markdown are taken out of the words")
        if !plain.string.hasPrefix("Bold, slanted") { print("     got \(plain.string)") }
        let bold = plain.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        let regular = plain.attribute(.font, at: 4, effectiveRange: nil) as? NSFont
        SelfTest.check(bold != nil && bold != regular, "bold words are set bold")
        let linked = (plain.string as NSString).range(of: "link")
        SelfTest.check((plain.attribute(.link, at: linked.location, effectiveRange: nil) as? URL)?.absoluteString == "https://example.com/a", "a link keeps where it leads")
        let unsafe = UpdateNotes.inline("[here](javascript:alert(1)) and [there](file:///etc/hosts)", font: Look.font(13), color: Look.label, accent: Look.accent)
        var links = 0
        unsafe.enumerateAttribute(.link, in: NSRange(location: 0, length: unsafe.length)) { value, _, _ in if value != nil { links += 1 } }
        SelfTest.check(links == 0, "only links to https pages can be clicked")
        let whole = UpdateNotes.render(UpdateModel.demoLongNotes)
        SelfTest.check(whole.length > 400 && !whole.string.contains("**") && !whole.string.contains("##") && !whole.string.contains("```"), "a long release is set without a mark left in it")
    }

    private static func model() async {
        // This run has a scratch home and no made-up feed, so nothing here may ask GitHub.
        guard UpdateFeed.override == nil, UpdateModel.demo == nil else {
            print("     the model's checks are left out with a made-up feed or state")
            return
        }
        SelfTest.check(UpdateModel.offline, "a test run does not ask GitHub by itself")
        let model = UpdateModel()
        var shown: [Bool] = []
        model.present = { shown.append($0) }
        model.start()
        model.check()
        for _ in 0..<50 where model.phase == .idle || model.phase == .checking { try? await Task.sleep(for: .milliseconds(20)) }
        var said = ""
        if case .failed(let why) = model.phase { said = why }
        SelfTest.check(shown == [false] && said.contains("test run"), "asked by hand in a test run, the window comes up and says so")
        SelfTest.check(!model.waiting && !model.busy && model.release == nil, "and nothing is offered")

        let preferences = Preferences.shared
        let moment = Date(timeIntervalSince1970: 1_800_000_000)
        preferences.setNote(moment, for: "updateCheckedAt")
        preferences.setNote("9.9", for: "updateSkipped")
        let again = UpdateModel()
        SelfTest.check(again.checkedAt == moment, "when the last look was is remembered")
        preferences.setNote(nil, for: "updateCheckedAt")
        preferences.setNote(nil, for: "updateSkipped")
    }

    private static func settle(_ seconds: Double, until done: () -> Bool) async {
        for _ in 0..<Int(seconds * 50) where !done() { try? await Task.sleep(for: .milliseconds(20)) }
    }

    /// The look nobody asks for, against feeds written into the scratch folder.
    private static func dailyLook(_ scratch: URL) async {
        guard UpdateFeed.override == nil, UpdateModel.demo == nil else { return }
        let newer = scratch.appendingPathComponent("newer.json")
        let same = scratch.appendingPathComponent("same.json")
        try? canned(tag: "v99.0").write(to: newer)
        try? canned(tag: "v\(App.version)").write(to: same)
        let preferences = Preferences.shared
        let wanted = preferences.checksForUpdates
        defer { if preferences.checksForUpdates != wanted { preferences.checksForUpdates = wanted } }

        if !preferences.checksForUpdates { preferences.checksForUpdates = true }
        let model = UpdateModel()
        model.source = newer
        var shown: [Bool] = []
        model.present = { shown.append($0) }
        model.start()
        await settle(4) { model.phase == .available }
        SelfTest.check(model.phase == .available && model.release?.version == "99.0" && shown == [true], "the daily look finds a newer release by itself and brings the window up without taking the keyboard")
        SelfTest.check(model.checkedAt.map { Date().timeIntervalSince($0) < 10 } ?? false && preferences.note("updateCheckedAt") == nil, "it notes when it looked, and a made-up feed leaves no trace in the settings")
        model.skip()
        model.lookQuietly()
        try? await Task.sleep(for: .milliseconds(300))
        SelfTest.check(shown == [true] && model.phase == .available, "a skipped version is not brought up again by a look nobody asked for")
        model.check()
        await settle(2) { shown.count >= 3 }
        SelfTest.check(shown == [true, false, false] && model.phase == .available, "asking by hand still finds it")
        model.stop()

        let level = UpdateModel()
        level.source = same
        var levelShown: [Bool] = []
        level.present = { levelShown.append($0) }
        level.lookQuietly()
        await settle(2) { level.phase == .current }
        SelfTest.check(level.phase == .current && levelShown.isEmpty && !level.waiting, "a release of the version that is running is nothing to offer")

        let broken = UpdateModel()
        broken.source = scratch.appendingPathComponent("missing.json")
        var brokenShown: [Bool] = []
        broken.present = { brokenShown.append($0) }
        broken.lookQuietly()
        try? await Task.sleep(for: .milliseconds(300))
        SelfTest.check(broken.phase == .idle && brokenShown.isEmpty && broken.checkedAt == nil, "a look nobody asked for that fails says nothing, and is not counted as a look")
        broken.check()
        await settle(2) { if case .failed = broken.phase { return true } else { return false } }
        SelfTest.check(broken.phase == .failed(UpdateError.unreachable.localizedDescription) && brokenShown == [false], "the same failure by hand is said plainly")

        preferences.checksForUpdates = false
        let off = UpdateModel()
        off.source = newer
        var offShown: [Bool] = []
        off.present = { offShown.append($0) }
        off.start()
        try? await Task.sleep(for: .milliseconds(1800))
        SelfTest.check(off.phase == .idle && offShown.isEmpty, "with the setting off, nothing is looked for")
        off.stop()
    }

    private static func program(_ app: URL) -> Data {
        (try? Data(contentsOf: app.appendingPathComponent("Contents/MacOS/\(App.name)"))) ?? Data()
    }

    private static func shortVersion(_ app: URL) -> String {
        (NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String) ?? "?"
    }

    private static func refusal(_ body: () throws -> Void) -> UpdateError? {
        do { try body() } catch { return error as? UpdateError }
        return nil
    }

    /// Changes one bit in the middle of a file. False when it could not.
    private static func flipBit(in file: URL) -> Bool {
        guard var data = try? Data(contentsOf: file), !data.isEmpty else { return false }
        data[data.count / 2] ^= 0x01
        return (try? data.write(to: file)) != nil
    }

    /// The signature rule, on this copy and on copies of it made in the scratch folder.
    private static func signatures(_ scratch: URL) {
        let fm = FileManager.default
        let own = Bundle.main.bundleURL
        SelfTest.check(UpdateInstaller.whyNotInPlace(URL(fileURLWithPath: "/System/Applications/Calculator.app")) != nil, "a folder that cannot be changed is noticed")
        SelfTest.check(UpdateInstaller.whyNotInPlace(URL(fileURLWithPath: "/private/var/folders/xx/T/AppTranslocation/1234/d/Dotsnap.app")) != nil, "so is a copy macOS runs from a temporary place")
        SelfTest.check(UpdateInstaller.requirement.contains("identifier \"\(App.bundleID)\"") && UpdateInstaller.requirement.contains("subject.OU] = \"\(UpdateInstaller.team)\"") && UpdateInstaller.requirement.hasSuffix("and notarized"), "the rule names the app, the developer's team and Apple's notarization")

        // Whatever this copy is, another developer's app must not pass for Dotsnap.
        let calculator = URL(fileURLWithPath: "/System/Applications/Calculator.app")
        SelfTest.check(refusal { try UpdateInstaller.verify(calculator, newerThan: version("0")) } == .signature, "another app is refused")
        SelfTest.check(refusal { try UpdateInstaller.verify(calculator, newerThan: version("0"), rule: standIn) } == .signature, "and refused by its identifier alone")

        guard own.pathExtension == "app" else {
            SelfTest.check(false, "the signature checks need the app bundle, not the bare program")
            return
        }
        let released = UpdateInstaller.satisfies(own, UpdateInstaller.requirement)
        let developerID = UpdateInstaller.satisfies(own, "anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = \"\(UpdateInstaller.team)\"")
        let notarized = UpdateInstaller.satisfies(own, "notarized")
        print("     this copy: \(released ? "a release" : "not a release") (Developer ID \(developerID ? "yes" : "no"), notarized \(notarized ? "yes" : "no"))")
        let asUpdate = refusal { try UpdateInstaller.verify(own, newerThan: version("0")) }
        SelfTest.check(released ? asUpdate == nil : asUpdate == .signature, released ? "this copy, a release, would be accepted as an update" : "this copy, not signed for release and not notarized, is refused as an update")

        guard UpdateInstaller.satisfies(own, standIn) else {
            SelfTest.check(false, "this copy is signed at all")
            return
        }
        let copy = scratch.appendingPathComponent("Copy/\(own.lastPathComponent)")
        func fresh() -> Bool {
            try? fm.removeItem(at: copy)
            try? fm.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
            return (try? fm.copyItem(at: own, to: copy)) != nil
        }
        // The rule the real one is built on, with the developer and Apple left out: the same check of every
        // file in the copy, which is what the changes below have to trip.
        SelfTest.check(fresh() && refusal { try UpdateInstaller.verify(copy, newerThan: version("0"), rule: standIn) } == nil, "a whole copy passes the check of its files")
        SelfTest.check(refusal { try UpdateInstaller.verify(copy, newerThan: version("99")) } == (released ? .notNewer(shortVersion(own)) : .signature), "the signature is judged before the version")
        SelfTest.check(refusal { try UpdateInstaller.verify(copy, newerThan: version(shortVersion(own)), rule: standIn) } == .notNewer(shortVersion(own)), "a copy of the same version is not newer")
        SelfTest.check(fresh() && flipBit(in: copy.appendingPathComponent("Contents/MacOS/\(App.name)")) && refusal { try UpdateInstaller.verify(copy, newerThan: version("0"), rule: standIn) } == .signature, "a copy with one bit of its program changed is refused")
        SelfTest.check(fresh() && flipBit(in: copy.appendingPathComponent("Contents/Info.plist")) && refusal { try UpdateInstaller.verify(copy, newerThan: version("0"), rule: standIn) } == .signature, "a copy with one bit of its Info.plist changed is refused")
        let stowaway = copy.appendingPathComponent("Contents/MacOS/extra")
        SelfTest.check(fresh() && (try? Data("#!/bin/sh\n".utf8).write(to: stowaway)) != nil && refusal { try UpdateInstaller.verify(copy, newerThan: version("0"), rule: standIn) } == .signature, "a copy with a file added to it is refused")
        try? fm.removeItem(at: copy.deletingLastPathComponent())
    }

    private final class Steps: @unchecked Sendable {
        private let lock = NSLock()
        private var seen: [String] = []
        func add(_ step: String) { lock.lock(); seen.append(step); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return seen }
    }

    /// What is in the folder downloads are checked in: nothing, when every one was cleared away.
    private static func leftBehind() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: UpdateInstaller.workRoot.path)) ?? []).filter { $0.hasPrefix("\(App.name)-update-") || $0.hasPrefix("\(App.name)-staged-") }
    }

    private static func word(_ phase: UpdateModel.Phase) -> String {
        switch phase {
        case .idle: return "idle"
        case .checking: return "checking"
        case .current: return "current"
        case .available: return "available"
        case .downloading: return "downloading"
        case .verifying: return "verifying"
        case .restarting: return "restarting"
        case .byHand: return "by hand"
        case .failed: return "failed"
        }
    }

    /// The same install as a person would start it: a look by hand, the window's own view following along,
    /// Install pressed. The model is pointed at the scratch feed and a scratch copy, and told not to start
    /// anything when it is done. It runs under the real rule, so an image Apple has not seen ends in a refusal.
    private static func throughTheModel(_ feedFile: URL, scratch: URL) async {
        let fm = FileManager.default
        let own = Bundle.main.bundleURL
        let installed = scratch.appendingPathComponent("Applications 2/\(own.lastPathComponent)")
        try? fm.createDirectory(at: installed.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? fm.copyItem(at: own, to: installed)) != nil else {
            SelfTest.check(false, "a second scratch copy could be made")
            return
        }
        let mark = installed.appendingPathComponent("Contents/Resources/old-copy")
        try? fm.createDirectory(at: mark.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data("old".utf8).write(to: mark)

        let model = UpdateModel()
        model.source = feedFile
        model.destination = installed
        var restarted: URL?
        model.restart = { restarted = $0 }
        var shown: [Bool] = []
        model.present = { shown.append($0) }
        let view = UpdateView(model: model)
        var phases: [String] = []
        var heights: [String: CGFloat] = [:]
        model.changed = {
            let now = word(model.phase)
            if phases.last != now { phases.append(now) }
            view.render()
            heights[now] = view.fittingHeight
        }
        model.check()
        await settle(5) { model.phase == .available }
        SelfTest.check(model.phase == .available && model.release?.version == "99.0" && shown == [false, false], "asked by hand, the model finds the release in the feed and shows it")
        SelfTest.check(Preferences.shared.note("updateCheckedAt") == nil, "a look at a made-up feed is not remembered")
        model.install()
        await settle(90) { !model.busy || restarted != nil }
        if restarted != nil {
            SelfTest.check(phases == ["checking", "available", "downloading", "verifying", "restarting"], "pressing Install goes through download, check and restart (\(phases.joined(separator: ", ")))")
            SelfTest.check(restarted == installed && !fm.fileExists(atPath: mark.path), "and the new copy is where the old one was, with nothing started")
        } else {
            var why = ""
            if case .failed(let said) = model.phase { why = said }
            SelfTest.check(phases == ["checking", "available", "downloading", "verifying", "failed"], "pressing Install goes through download and check, and stops there (\(phases.joined(separator: ", ")))")
            // A development image fails the signature rule; a real release of this same version is refused as not newer.
            SelfTest.check(why == UpdateError.signature.localizedDescription || why.contains("not newer"), "the window says why: \(why)")
            SelfTest.check(model.waiting && fm.fileExists(atPath: mark.path) && program(installed) == program(own), "the copy is left as it was and the release is still on offer")
            SelfTest.check((heights["failed"] ?? 0) > (heights["available"] ?? .greatestFiniteMagnitude), "the window grows to make room for the reason")
        }
        SelfTest.check((heights["available"] ?? 0) > (heights["checking"] ?? .greatestFiniteMagnitude), "the window is taller with notes to show than without")
        model.changed = {}
    }

    private static func install(from imagePath: String, scratch: URL) async {
        let fm = FileManager.default
        let own = Bundle.main.bundleURL
        guard own.pathExtension == "app" else {
            SelfTest.check(false, "the install test needs the app bundle, not the bare program")
            return
        }
        let ownProgram = program(own)
        let ownChanged = (try? fm.attributesOfItem(atPath: own.path))?[.modificationDate] as? Date
        let folder = scratch.appendingPathComponent("Applications", isDirectory: true)
        let installed = folder.appendingPathComponent(own.lastPathComponent)
        defer { chmod(folder.path, 0o755) }
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try fm.copyItem(at: own, to: installed)
        } catch {
            SelfTest.check(false, "the scratch copy could be made (\(error.localizedDescription))")
            return
        }
        // Something only the old copy has, so that it is plain which one is there afterwards.
        let mark = installed.appendingPathComponent("Contents/Resources/old-copy")
        try? fm.createDirectory(at: mark.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data("old".utf8).write(to: mark)

        let size = ((try? fm.attributesOfItem(atPath: imagePath))?[.size] as? NSNumber)?.int64Value ?? 0
        let feedFile = scratch.appendingPathComponent("latest.json")
        try? canned(tag: "v99.0", asset: URL(fileURLWithPath: imagePath).absoluteString, name: "Dotsnap-99.0.dmg", size: size).write(to: feedFile)
        let read = try? await UpdateFeed.latest(from: feedFile)
        SelfTest.check(read?.version == "99.0" && read?.image.isFileURL == true && read?.size == size && size > 0, "a local feed is read")
        guard let release = read, size > 0 else { return }

        // A file that is not a disk image.
        let junk = scratch.appendingPathComponent("junk.dmg")
        try? Data((0..<4096).map { _ in UInt8.random(in: 0...255) }).write(to: junk)
        var junkError: UpdateError?
        do { _ = try await UpdateInstaller.prepare(UpdateRelease(version: "99.0", notes: "", page: release.page, image: junk, size: 4096), destination: installed, running: version("0.1"), report: { _ in }) } catch { junkError = error as? UpdateError }
        SelfTest.check(junkError == .image, "a file that is not a disk image is refused")
        var wrongSize = release
        wrongSize.size = size + 1
        var sizeError: UpdateError?
        do { _ = try await UpdateInstaller.prepare(wrongSize, destination: installed, running: version("0.1"), report: { _ in }) } catch { sizeError = error as? UpdateError }
        SelfTest.check(sizeError == .tooBig, "an image that is not the size the feed gave is refused")

        // The real rule first. An image Apple has notarized goes on from here under it.
        var rule = UpdateInstaller.requirement
        var first: UpdateInstaller.Prepared?
        var firstError: UpdateError?
        do { first = try await UpdateInstaller.prepare(release, destination: installed, running: version("0.1"), report: { _ in }) } catch { firstError = error as? UpdateError }
        if case .staged(_, let work)? = first {
            print("     the image is a release: the install below runs under the real rule")
            try? fm.removeItem(at: work)
        } else {
            SelfTest.check(firstError == .signature, "an image Apple has not notarized is refused (\(firstError.map { "\($0)" } ?? "no error"))")
            SelfTest.check(fm.fileExists(atPath: mark.path) && program(installed) == program(own), "and the installed copy is left as it was")
            SelfTest.check(leftBehind().isEmpty, "and nothing of the download is left behind")
            print("     the steps after the check are tried under the stand-in rule")
            rule = standIn
        }

        // An old release must not be put back over a newer copy.
        var notNewer = false
        do { _ = try await UpdateInstaller.prepare(release, destination: installed, running: version("98.0"), rule: rule, report: { _ in }) } catch { if case .notNewer = error as? UpdateError { notNewer = true } }
        SelfTest.check(notNewer, "a version that is not newer is refused")
        SelfTest.check(fm.fileExists(atPath: mark.path), "and the copy is left as it was")

        // A folder the app may not change: the checked image is kept for the person to open.
        chmod(folder.path, 0o555)
        if case .byHand(let image, let why)? = try? await UpdateInstaller.prepare(release, destination: installed, running: version("0.1"), rule: rule, report: { _ in }) {
            SelfTest.check(fm.fileExists(atPath: image.path), "where it cannot replace itself, the checked image is kept (\(why))")
            try? fm.removeItem(at: image.deletingLastPathComponent())
        } else {
            SelfTest.check(false, "where it cannot replace itself, the checked image is kept")
        }
        chmod(folder.path, 0o755)

        // The whole way.
        let steps = Steps()
        do {
            let prepared = try await UpdateInstaller.prepare(release, destination: installed, running: version("0.1"), rule: rule) { step in
                if case .checking = step { steps.add("checking") }
            }
            guard case .staged(let staged, let work) = prepared else {
                SelfTest.check(false, "the image is checked and a copy made ready")
                return
            }
            SelfTest.check(fm.fileExists(atPath: staged.path) && steps.all == ["checking"], "the image is checked and a copy made ready")
            let newVersion = shortVersion(staged)
            let newProgram = program(staged)
            try UpdateInstaller.swap(staged: staged, work: work, destination: installed)
            SelfTest.check(!fm.fileExists(atPath: mark.path) && program(installed) == newProgram && !newProgram.isEmpty && shortVersion(installed) == newVersion, "the new copy takes the old one's place (version \(newVersion))")
            SelfTest.check(!fm.fileExists(atPath: work.path), "the old copy and the working folder are gone")
            SelfTest.check(UpdateInstaller.satisfies(installed, rule), "what was installed still passes the rule it was checked by")
        } catch {
            SelfTest.check(false, "the install goes through (\(error))")
        }

        // The installed copy came out of the image: change one bit of it two ways.
        for (what, path) in [("its program", "Contents/MacOS/\(App.name)"), ("its Info.plist", "Contents/Info.plist")] {
            let copy = scratch.appendingPathComponent("changed.app")
            try? fm.removeItem(at: copy)
            try? fm.copyItem(at: installed, to: copy)
            let changed = flipBit(in: copy.appendingPathComponent(path))
            SelfTest.check(changed && refusal { try UpdateInstaller.verify(copy, newerThan: version("0.1"), rule: rule) } == .signature, "an installed copy with one bit of \(what) changed is refused")
        }

        await throughTheModel(feedFile, scratch: scratch)
        SelfTest.check(leftBehind().isEmpty, "no download or opened image is left behind")
        SelfTest.check(program(own) == ownProgram && ((try? fm.attributesOfItem(atPath: own.path))?[.modificationDate] as? Date) == ownChanged && !fm.fileExists(atPath: own.appendingPathComponent("Contents/Resources/old-copy").path), "the copy this ran from is untouched (\(shortVersion(own)) at \(own.lastPathComponent))")
    }
}
