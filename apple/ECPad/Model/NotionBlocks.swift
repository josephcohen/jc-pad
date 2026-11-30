import Foundation
import UniformTypeIdentifiers

struct NotionAnnotations: Codable, Equatable, Sendable {
    var bold = false, italic = false, strikethrough = false, underline = false, code = false
    var color = "default"
}

struct NotionRichText: Codable, Equatable, Sendable {
    var text: String
    var annotations = NotionAnnotations()
    var link: String?
    static func plain(_ text: String) -> Self { .init(text: text) }
}

struct NotionBlock: Equatable, Sendable {
    var type: String
    var richText: [NotionRichText]?
    var children: [NotionBlock]?
    var checked: Bool?
    var language: String?
    var externalURL: String?
    var fileUploadID: String?
    var localImageName: String?
    /// A `file` block's name (an uploaded file that is not a PDF, image, video or audio).
    var fileName: String?
    var tableWidth: Int?
    var hasColumnHeader: Bool?
    var cells: [[NotionRichText]]?
    var clientID = UUID().uuidString

    var plainText: String { richText?.map(\.text).joined() ?? "" }
    static func paragraph(_ text: String) -> Self { .init(type: "paragraph", richText: NotionBlocks.richText(text)) }

    func json(depth: Int = 0) -> [String: Any] {
        if type == "divider" { return ["object": "block", "type": type, type: [:]] }
        if type == "image" {
            let image: [String: Any]
            if let externalURL { image = ["type": "external", "external": ["url": externalURL]] }
            else { image = ["type": "file_upload", "file_upload": ["id": fileUploadID ?? ""]] }
            return ["object": "block", "type": type, type: image]
        }
        if NotionBlocks.uploadKinds.contains(type), let fileUploadID {
            var body: [String: Any] = ["type": "file_upload", "file_upload": ["id": fileUploadID]]
            if type == "file", let fileName { body["name"] = fileName }
            return ["object": "block", "type": type, type: body]
        }
        if type == "table_row" { return ["object": "block", "type": type, type: ["cells": (cells ?? []).map(NotionBlocks.json)]] }
        if type == "table" {
            var body: [String: Any] = ["table_width": tableWidth ?? 1, "has_column_header": hasColumnHeader ?? false,
                                       "has_row_header": false]
            if depth < 2 { body["children"] = (children ?? []).map { $0.json(depth: depth + 1) } }
            return ["object": "block", "type": type, type: body]
        }
        var body: [String: Any] = ["rich_text": NotionBlocks.json(richText ?? [])]
        if let checked { body["checked"] = checked }
        if let language { body["language"] = language }
        if depth < 1, let children, !children.isEmpty { body["children"] = children.map { $0.json(depth: depth + 1) } }
        return ["object": "block", "type": type, type: body]
    }
}

enum NotionBlocks {
    /// The block types that hold an uploaded file besides `image`.
    static let uploadKinds: Set<String> = ["pdf", "video", "audio", "file"]

    /// The block a file named `name` shows as, by its type: `pdf`, `image`, `video`, `audio`, else `file`.
    static func fileKind(_ name: String) -> String {
        guard let type = UTType(filenameExtension: (name as NSString).pathExtension) else { return "file" }
        if type.conforms(to: .pdf) { return "pdf" }
        if type.conforms(to: .image) { return "image" }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return "video" }
        if type.conforms(to: .audio) { return "audio" }
        return "file"
    }

    /// The one block of a page that holds an uploaded file (`fileKind`); a `file` block keeps its name.
    static func uploadedFile(id: String, name: String) -> NotionBlock {
        let kind = fileKind(name)
        return NotionBlock(type: kind, fileUploadID: id, fileName: kind == "file" ? name : nil)
    }

    static func convert(_ markdown: String) -> [NotionBlock] {
        let lines = markdown.components(separatedBy: .newlines)
        var out: [NotionBlock] = [], i = 0
        var lists: [(indent: Int, block: NotionBlock)] = []
        func flushLists() {
            while lists.count > 1 {
                let child = lists.removeLast().block
                var parent = lists.removeLast()
                parent.block.children = (parent.block.children ?? []) + [child]
                lists.append(parent)
            }
            if let first = lists.first { out.append(first.block) }
            lists.removeAll()
        }
        while i < lines.count {
            let line = lines[i]
            if line.trimmingCharacters(in: .whitespaces).isEmpty { flushLists(); i += 1; continue }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == "**Supporting excerpts**", i + 1 < lines.count,
               lines[(i + 1)...].first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty })?.trimmingCharacters(in: .whitespaces) == "> **Full transcript**" {
                flushLists(); i += 1; continue
            }
            if trimmed == "> **Full transcript**" {
                flushLists(); i += 1; var children: [NotionBlock] = []
                while i < lines.count {
                    let next = lines[i].trimmingCharacters(in: .whitespaces)
                    if next.isEmpty { i += 1; continue }
                    guard next.hasPrefix(">") else { break }
                    var text = next.dropFirst().trimmingCharacters(in: .whitespaces)
                    text = text.replacingOccurrences(of: #"^\*\*[^*]+:\*\*\s*"#, with: "", options: .regularExpression)
                    if !text.isEmpty { children.append(.paragraph(text)) }
                    i += 1
                }
                out.append(.init(type: "toggle", richText: [.plain("Transcript")], children: children)); continue
            }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                flushLists(); let fence = String(trimmed.prefix(3)); let language = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                i += 1; var body: [String] = []
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(fence) { body.append(lines[i]); i += 1 }
                if i < lines.count { i += 1 }
                out.append(.init(type: "code", richText: richText(body.joined(separator: "\n")), language: language.isEmpty ? "plain text" : language)); continue
            }
            if trimmed == "---" || trimmed == "***" || trimmed == "___" { flushLists(); out.append(.init(type: "divider")); i += 1; continue }
            if let image = NoteImages.parse(trimmed) {
                flushLists();
                if let url = URL(string: image.source), ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                    out.append(.init(type: "image", externalURL: image.source))
                } else { out.append(.init(type: "image", localImageName: (image.source as NSString).lastPathComponent)) }
                i += 1; continue
            }
            if trimmed.hasPrefix("|") && i + 1 < lines.count && isTableDivider(lines[i + 1]) {
                flushLists(); let headers = tableCells(trimmed); i += 2; var rows = [headers]
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("|") { rows.append(tableCells(lines[i])); i += 1 }
                let width = max(1, rows.map(\.count).max() ?? 1)
                out.append(.init(type: "table", children: rows.map { row in
                    .init(type: "table_row", cells: (0..<width).map { $0 < row.count ? richText(row[$0]) : [] })
                }, tableWidth: width, hasColumnHeader: true)); continue
            }
            if let list = listLine(line) {
                let block = NotionBlock(type: list.type, richText: richText(list.text), checked: list.checked)
                while let last = lists.last, last.indent >= list.indent {
                    if lists.count == 1 { flushLists(); break }
                    let child = lists.removeLast().block; var parent = lists.removeLast(); parent.block.children = (parent.block.children ?? []) + [child]; lists.append(parent)
                }
                lists.append((list.indent, block)); i += 1; continue
            }
            flushLists()
            if let heading = line.range(of: #"^\s*(#{1,})\s+(.+)$"#, options: .regularExpression) {
                let s = String(line[heading]); let count = s.prefix(while: { $0 == "#" || $0 == " " }).filter { $0 == "#" }.count
                let text = s.drop(while: { $0 == "#" || $0 == " " }); out.append(.init(type: "heading_\(min(3, count))", richText: richText(String(text)))); i += 1; continue
            }
            if trimmed.hasPrefix(">") { out.append(.init(type: "quote", richText: richText(String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)))); i += 1; continue }
            var paragraph = [line]; i += 1
            while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).isEmpty, !isBlockStart(lines[i]) { paragraph.append(lines[i]); i += 1 }
            out.append(.init(type: "paragraph", richText: richText(paragraph.joined(separator: "\n"))))
        }
        flushLists(); return out
    }

    static func richText(_ source: String) -> [NotionRichText] {
        let pattern = try! NSRegularExpression(pattern: #"(\*\*([^*]+)\*\*|\*([^*]+)\*|~~([^~]+)~~|`([^`]+)`|\[([^\]]+)\]\((https?://[^)]+)\))"#)
        let ns = source as NSString; var result: [NotionRichText] = [], at = 0
        for match in pattern.matches(in: source, range: NSRange(location: 0, length: ns.length)) {
            if match.range.location > at { result += split(.plain(ns.substring(with: NSRange(location: at, length: match.range.location - at)))) }
            var item = NotionRichText.plain("")
            if match.range(at: 2).location != NSNotFound { item.text = ns.substring(with: match.range(at: 2)); item.annotations.bold = true }
            else if match.range(at: 3).location != NSNotFound { item.text = ns.substring(with: match.range(at: 3)); item.annotations.italic = true }
            else if match.range(at: 4).location != NSNotFound { item.text = ns.substring(with: match.range(at: 4)); item.annotations.strikethrough = true }
            else if match.range(at: 5).location != NSNotFound { item.text = ns.substring(with: match.range(at: 5)); item.annotations.code = true }
            else { item.text = ns.substring(with: match.range(at: 6)); item.link = ns.substring(with: match.range(at: 7)) }
            result += split(item); at = NSMaxRange(match.range)
        }
        if at < ns.length { result += split(.plain(ns.substring(from: at))) }
        return result.isEmpty ? split(.plain(source)) : result
    }

    private static func split(_ item: NotionRichText) -> [NotionRichText] {
        var text = item.text, out: [NotionRichText] = []
        while !text.isEmpty { var copy = item; copy.text = String(text.prefix(2_000)); out.append(copy); text.removeFirst(copy.text.count) }
        return out
    }
    static func json(_ text: [NotionRichText]) -> [[String: Any]] { text.map {
        var value: [String: Any] = ["content": $0.text]
        if let link = $0.link { value["link"] = ["url": link] }
        return ["type": "text", "text": value, "annotations": ["bold": $0.annotations.bold, "italic": $0.annotations.italic, "strikethrough": $0.annotations.strikethrough, "underline": false, "code": $0.annotations.code, "color": "default"]]
    } }
    private static func listLine(_ line: String) -> (indent: Int, type: String, text: String, checked: Bool?)? {
        let ns = line as NSString; let re = try! NSRegularExpression(pattern: #"^(\s*)([-+*]|\d+[.)])\s+(?:\[([ xX])\]\s+)?(.+)$"#)
        guard let m = re.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let marker = ns.substring(with: m.range(at: 2)); let task = m.range(at: 3).location != NSNotFound
        return (ns.substring(with: m.range(at: 1)).count / 2, task ? "to_do" : (marker.first?.isNumber == true ? "numbered_list_item" : "bulleted_list_item"), ns.substring(with: m.range(at: 4)), task ? ns.substring(with: m.range(at: 3)).lowercased() == "x" : nil)
    }
    private static func tableCells(_ line: String) -> [String] { line.trimmingCharacters(in: CharacterSet(charactersIn: "| ")).split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) } }
    private static func isTableDivider(_ line: String) -> Bool { line.range(of: #"^\s*\|?\s*:?-{3,}"#, options: .regularExpression) != nil }
    private static func isBlockStart(_ line: String) -> Bool { let t = line.trimmingCharacters(in: .whitespaces); return t.hasPrefix("#") || t.hasPrefix(">") || t.hasPrefix("```") || t.hasPrefix("~~~") || t == "---" || listLine(line) != nil || NoteImages.parse(t) != nil }
}

struct NotionAppendOperation: Equatable { var parentID: String; var blocks: [NotionBlock] }
enum NotionAppendPlan {
    static func make(parentID: String, blocks: [NotionBlock]) -> [NotionAppendOperation] {
        var top = blocks; var deferred: [NotionAppendOperation] = []
        func strip(_ blocks: inout [NotionBlock], depth: Int) {
            for i in blocks.indices where blocks[i].children != nil {
                if depth >= 1, let children = blocks[i].children { deferred.append(.init(parentID: blocks[i].clientID, blocks: children)); blocks[i].children = nil }
                else if blocks[i].children != nil { strip(&blocks[i].children!, depth: depth + 1) }
            }
        }
        strip(&top, depth: 0)
        return stride(from: 0, to: top.count, by: 100).map { .init(parentID: parentID, blocks: Array(top[$0..<min($0 + 100, top.count)])) } + deferred
    }
}
