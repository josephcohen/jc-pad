import Foundation

/// A synthetic library with the real library's shape (measured 2026-09-26 with
/// find / stat only, never reading a note): 465 notes, file depth 2–6 (mostly
/// 3–5), median ~620 B, p90 ~4.8 KB, four notes of 78–95 KB, one of ~650 KB,
/// 13 `assets/` folders with ~200 binaries. Content is generated Lorem-style
/// Markdown from a fixed seed, so every run sees the same bytes.
enum BenchmarkLibrary {
    static let noteCount = 465
    static let bigNote = "Imported/Archive/Journal/big-journal.md"
    static let smallNote = "Imported/Work/small-note.md"

    /// Built once per test run in the temp folder (re-used when already there).
    static let root: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ec-bench-library-v1", isDirectory: true)
        if !FileManager.default.fileExists(atPath: url.appendingPathComponent(bigNote).path) {
            try? FileManager.default.removeItem(at: url)
            build(at: url)
        }
        return url
    }()

    // MARK: Generation

    private struct RNG {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state >> 33
        }
        mutating func int(_ n: Int) -> Int { Int(next() % UInt64(max(n, 1))) }
        mutating func unit() -> Double { Double(next() % 1_000_000) / 1_000_000 }
    }

    private static let words = """
    lorem ipsum dolor sit amet consectetur adipiscing elit sed do eiusmod tempor incididunt ut labore et dolore \
    magna aliqua enim ad minim veniam quis nostrud exercitation ullamco laboris nisi aliquip ex ea commodo \
    consequat duis aute irure in reprehenderit voluptate velit esse cillum fugiat nulla pariatur excepteur sint \
    occaecat cupidatat non proident sunt culpa qui officia deserunt mollit anim id est laborum harbor morning \
    river window quiet notebook garden letter
    """.split(separator: " ").map(String.init)

    /// Size quantiles of the real notes (bytes): p0, p25, p50, p75, p90, p99, p99.5.
    private static let quantiles: [(Double, Double)] = [(0, 40), (0.25, 199), (0.5, 624), (0.75, 1850), (0.9, 4794), (0.99, 51_269), (1, 60_000)]

    private static func sampleSize(_ rng: inout RNG) -> Int {
        let u = rng.unit()
        for i in 1..<quantiles.count where u <= quantiles[i].0 {
            let (p0, s0) = quantiles[i - 1], (p1, s1) = quantiles[i]
            let t = (u - p0) / (p1 - p0)
            return Int(s0 * pow(s1 / s0, t))  // log-linear between quantiles
        }
        return 60_000
    }

    private static func sentence(_ rng: inout RNG) -> String {
        var out: [String] = []
        for i in 0..<(6 + rng.int(14)) {
            var w = words[rng.int(words.count)]
            if i == 0 { w = w.prefix(1).uppercased() + w.dropFirst() }
            switch rng.int(40) {
            case 0: w = "**\(w)**"
            case 1: w = "*\(w)*"
            case 2: w = "`\(w)`"
            case 3: w = "[\(w)](https://example.com/\(w))"
            default: break
            }
            out.append(w)
        }
        return out.joined(separator: " ") + "."
    }

    /// Journal-like Markdown of about `bytes` bytes.
    static func markdown(bytes: Int, seed: UInt64) -> String {
        var rng = RNG(state: seed)
        var s = "# \(sentence(&rng).dropLast())\n\n"
        while s.utf8.count < bytes {
            switch rng.int(12) {
            case 0: s += "### \(String(format: "%02d.%02d.26", 1 + rng.int(12), 1 + rng.int(28)))\n\n"
            case 1: s += (0..<(2 + rng.int(4))).map { _ in "- \(sentence(&rng))" }.joined(separator: "\n") + "\n\n"
            case 2: s += "- [ ] \(sentence(&rng))\n- [x] \(sentence(&rng))\n\n"
            case 3: s += "> \(sentence(&rng)) \(sentence(&rng))\n\n"
            case 4 where rng.int(4) == 0: s += "```\nlet value = \(rng.int(1000))\nprint(value)\n```\n\n"
            case 5 where rng.int(6) == 0: s += "![photo](assets/photo-\(rng.int(20)).jpg)\n\n"
            default: s += (0..<(1 + rng.int(4))).map { _ in sentence(&rng) }.joined(separator: " ") + "\n\n"
            }
        }
        return s
    }

    static func build(at root: URL) {
        let fm = FileManager.default
        var rng = RNG(state: 0x45C0_7AD)
        // Folder tree (depth = path components): Imported/<Area>/<Topic>/<Sub>/<Leaf>, 66 folders + Imported.
        var folders: [(path: String, depth: Int)] = []
        for a in 0..<6 {
            let area = "Imported/Area \(a)"
            folders.append((area, 2))
            for t in 0..<4 {
                let topic = "\(area)/Topic \(t)"
                folders.append((topic, 3))
                let sub = "\(topic)/Sub 0"
                folders.append((sub, 4))
                if t < 2 { folders.append(("\(sub)/Leaf", 5)) }
            }
        }
        // File depth histogram of the real library: 2:1, 3:69, 4:211, 5:144, 6:40.
        let byDepth: [Int: Int] = [2: 1, 3: 69, 4: 211, 5: 144, 6: 40]
        var paths: [String] = []
        for (depth, count) in byDepth.sorted(by: { $0.key < $1.key }) {
            let dirs = folders.filter { $0.depth == depth - 1 }.map(\.path)
            for i in 0..<count {
                let dir = depth == 2 ? "Imported" : (dirs.isEmpty ? "Imported" : dirs[i % dirs.count])
                paths.append("\(dir)/note-\(depth)-\(i).md")
            }
        }
        // The fixed big ones replace generated notes (count stays 465).
        paths.removeLast(6)
        paths += [bigNote, "Imported/Area 1/long-1.md", "Imported/Area 2/Topic 1/long-2.md",
                  "Imported/Area 3/long-3.md", "Imported/Area 4/Topic 0/long-4.md", smallNote]
        let fixed: [String: Int] = [bigNote: 650_000, "Imported/Area 1/long-1.md": 95_000,
                                    "Imported/Area 2/Topic 1/long-2.md": 89_000, "Imported/Area 3/long-3.md": 82_000,
                                    "Imported/Area 4/Topic 0/long-4.md": 79_000, smallNote: 5_000]
        let now = Date()
        for (i, path) in paths.enumerated() {
            let url = root.appendingPathComponent(path)
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let size = fixed[path] ?? sampleSize(&rng)
            try? Data(markdown(bytes: size, seed: UInt64(i + 1)).utf8).write(to: url)
            let age = Double(rng.int(3 * 365 * 86_400))
            try? fm.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: url.path)
        }
        // 13 assets/ folders, 213 binaries (small: a scan only lists them).
        let assetDirs = folders.prefix(13).map { root.appendingPathComponent($0.path).appendingPathComponent("assets") }
        for i in 0..<213 {
            let dir = assetDirs[i % assetDirs.count]
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try? Data(count: 4096 + rng.int(60_000)).write(to: dir.appendingPathComponent("photo-\(i).jpg"))
        }
    }
}

/// The benchmark library plus nine projects of 40 notes of 20–40 KB each (2026-11-14, the
/// autosave-cascade benchmark): 360 more notes in `Clients/Project N/`, every project naming
/// four people; one note in ten carries an “AI summary of …” disclosure line. Built fresh in
/// `root` (a save writes into it), from fixed seeds, so every run sees the same bytes.
enum BenchmarkProjectLibrary {
    static let projectCount = 9
    static let notesPerProject = 40
    static let people = ["Ana Ruiz", "Ben Ode", "Carla Diaz", "Dmitri Volkov"]

    static func folder(_ project: Int) -> String { ProjectFile.folder + "/Project \(project)" }
    static func notePath(_ project: Int, _ note: Int) -> String { "Clients/Project \(project)/note-\(note).md" }

    static func build(at root: URL) throws {
        let fm = FileManager.default
        BenchmarkLibrary.build(at: root) // its own copy: the shared one in the temp folder is rebuilt by concurrent runs
        let now = Date()
        for project in 0..<projectCount {
            var entries: [(String, ProjectFile.Section)] = []
            for note in 0..<notesPerProject {
                let path = notePath(project, note)
                let seed = UInt64(10_000 + project * 100 + note)
                var text = BenchmarkLibrary.markdown(bytes: 20_000 + (note * 523 + project * 997) % 20_000, seed: seed)
                if note % 5 == 0 { text += "\nMet \(people[(project + note) % people.count]) about it.\n" }
                if note % 10 == 3 { text += "\nAI summary of the call, made with Claude.\n" }
                let url = root.appendingPathComponent(path)
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(text.utf8).write(to: url)
                try fm.setAttributes([.modificationDate: now.addingTimeInterval(-Double(project * 86_400 * 3 + note * 3_600))],
                                     ofItemAtPath: url.path)
                entries.append((path, .notes))
            }
            try ProjectPageTests.writeProject(root, name: "Project \(project)", entries: entries)
            let url = root.appendingPathComponent(ProjectFile.path(folder: folder(project)))
            let text = try String(contentsOf: url, encoding: .utf8)
            try Data(ProjectFile.settingPeople(people.map { ProjectPerson(name: $0, reason: "") }, in: text).utf8).write(to: url)
        }
    }
}
