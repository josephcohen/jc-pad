import Foundation

/// Notion blocks (the API's JSON) as standard Markdown, the reverse of `NotionBlocks.convert`.
/// Pure. Children come from the reader (`NotionClient.blocks`, a block's "children") or, in the
/// request shape `NotionBlock.json()` writes, inside the block's body. Unknown block types are
/// skipped, never fatal.
enum NotionMarkdown {
    static func convert(_ blocks: [[String: Any]]) -> String {
        var lines: [String] = []
        render(blocks, indent: "", into: &lines)
        while lines.last?.isEmpty == true { lines.removeLast() }
        while lines.first?.isEmpty == true { lines.removeFirst() }
        return lines.joined(separator: "\n")
    }

    private static let listTypes: Set<String> = ["bulleted_list_item", "numbered_list_item", "to_do"]

    /// Appends `blocks` as Markdown lines. Top-level blocks are separated by a blank line; list
    /// items of one list stay together; `indent` nests a list's children under their item.
    private static func render(_ blocks: [[String: Any]], indent: String, into lines: inout [String]) {
        var number = 0
        var previousType: String?
        for block in blocks {
            guard let type = block["type"] as? String else { continue }
            let body = block[type] as? [String: Any] ?? [:]
            let children = children(of: block, body: body)
            let nextNumber = type == "numbered_list_item" ? (previousType == "numbered_list_item" ? number + 1 : 1) : 0
            var out: [String] = []
            guard renderBlock(type: type, body: body, block: block, children: children,
                              number: nextNumber, indent: indent, into: &out) else { continue }
            // A blank line between blocks, except inside one list's run of items and under an item.
            let continuesList = listTypes.contains(type) && previousType.map(listTypes.contains) == true
            if indent.isEmpty, !continuesList, lines.last.map({ !$0.isEmpty }) == true { lines.append("") }
            lines += out
            number = nextNumber
            previousType = type
        }
    }

    /// One block; false when it is skipped (an unknown type, an empty paragraph).
    private static func renderBlock(type: String, body: [String: Any], block: [String: Any],
                                    children: [[String: Any]], number: Int, indent: String,
                                    into lines: inout [String]) -> Bool {
        let text = richText(body["rich_text"])
        switch type {
        case "paragraph":
            if text.isEmpty && children.isEmpty { return false }
            if !text.isEmpty { lines += prefixed(text, first: indent, rest: indent) }
            renderNested(children, indent: indent, into: &lines)
        case "heading_1", "heading_2", "heading_3":
            let level = Int(type.suffix(1)) ?? 1
            lines.append(indent + String(repeating: "#", count: level) + " " + oneLine(text))
            renderNested(children, indent: indent, into: &lines)
        case "bulleted_list_item", "numbered_list_item", "to_do":
            let marker: String
            switch type {
            case "numbered_list_item": marker = "\(max(1, number)). "
            case "to_do": marker = (body["checked"] as? Bool == true) ? "- [x] " : "- [ ] "
            default: marker = "- "
            }
            lines += prefixed(text, first: indent + marker, rest: indent + "  ")
            render(children, indent: indent + "  ", into: &lines)
        case "quote", "callout":
            var content = text
            if type == "callout", let icon = (body["icon"] as? [String: Any])?["emoji"] as? String, !icon.isEmpty {
                content = icon + " " + content
            }
            lines += prefixed(content, first: indent + "> ", rest: indent + "> ")
            var nested: [String] = []
            render(children, indent: "", into: &nested)
            lines += nested.map { $0.isEmpty ? indent + ">" : indent + "> " + $0 }
        case "code":
            let language = (body["language"] as? String).flatMap { $0 == "plain text" ? nil : $0 } ?? ""
            lines.append(indent + "```" + language)
            lines += plainText(body["rich_text"]).components(separatedBy: "\n").map { indent + $0 }
            lines.append(indent + "```")
        case "divider":
            lines.append(indent + "---")
        case "toggle":
            if !text.isEmpty { lines += prefixed(text, first: indent, rest: indent) }
            renderNested(children, indent: indent, into: &lines)
        case "table":
            let rows = children.filter { $0["type"] as? String == "table_row" }.map { row -> [String] in
                let cells = (row["table_row"] as? [String: Any])?["cells"] as? [Any] ?? []
                return cells.map { tableCell(richText($0)) }
            }
            guard !rows.isEmpty else { return false }
            let width = max(1, (body["table_width"] as? Int) ?? rows.map(\.count).max() ?? 1)
            func line(_ cells: [String]) -> String {
                indent + "| " + (0..<width).map { $0 < cells.count ? cells[$0] : "" }.joined(separator: " | ") + " |"
            }
            lines.append(line(rows[0]))
            lines.append(indent + "|" + Array(repeating: " --- |", count: width).joined())
            lines += rows.dropFirst().map(line)
        case "image":
            let caption = oneLine(plainText(body["caption"]))
            guard let file = fileLink(body) else { return false }
            lines.append(indent + (file.hosted ? "*Image\(caption.isEmpty ? "" : ": " + caption)*"
                                               : "![\(caption)](\(file.url))"))
        case "file", "pdf", "video", "audio":
            let caption = oneLine(plainText(body["caption"]))
            let name = caption.isEmpty ? (body["name"] as? String ?? type.capitalized) : caption
            guard let file = fileLink(body) else { return false }
            // Notion-hosted files are signed links that expire within the hour: name them only.
            lines.append(indent + (file.hosted ? "*\(type.capitalized): \(name)*" : "[\(name)](\(file.url))"))
        case "bookmark", "embed", "link_preview":
            guard let url = body["url"] as? String, !url.isEmpty else { return false }
            let caption = oneLine(plainText(body["caption"]))
            lines.append(indent + "[\(caption.isEmpty ? url : caption)](\(url))")
        case "child_page", "child_database":
            let title = (body["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Untitled"
            guard let id = block["id"] as? String else { lines.append(indent + title); return true }
            lines.append(indent + "[\(title)](https://www.notion.so/\(id.replacingOccurrences(of: "-", with: "")))")
        case "equation":
            guard let expression = body["expression"] as? String, !expression.isEmpty else { return false }
            lines.append(indent + "$$ \(expression) $$")
        case "column_list", "column", "synced_block":
            // Layout only: their blocks, in order.
            guard !children.isEmpty else { return false }
            var nested: [String] = []
            render(children, indent: "", into: &nested)
            lines += nested.map { $0.isEmpty ? "" : indent + $0 }
        default:
            return false
        }
        return true
    }

    /// Children below a paragraph, heading or toggle: their own blocks, a blank line apart.
    private static func renderNested(_ children: [[String: Any]], indent: String, into lines: inout [String]) {
        guard !children.isEmpty else { return }
        var nested: [String] = []
        render(children, indent: "", into: &nested)
        guard !nested.isEmpty else { return }
        lines.append("")
        lines += nested.map { $0.isEmpty ? "" : indent + $0 }
    }

    private static func children(of block: [String: Any], body: [String: Any]) -> [[String: Any]] {
        (block["children"] as? [[String: Any]]) ?? (body["children"] as? [[String: Any]]) ?? []
    }

    /// `text` split into lines, the first after `first`, the rest after `rest`.
    private static func prefixed(_ text: String, first: String, rest: String) -> [String] {
        text.components(separatedBy: "\n").enumerated().map { ($0.offset == 0 ? first : rest) + $0.element }
    }

    private static func oneLine(_ text: String) -> String {
        text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
    }

    private static func tableCell(_ text: String) -> String {
        oneLine(text).replacingOccurrences(of: "|", with: "\\|")
    }

    private static func fileLink(_ body: [String: Any]) -> (url: String, hosted: Bool)? {
        if let external = body["external"] as? [String: Any], let url = external["url"] as? String, !url.isEmpty {
            return (url, false)
        }
        if let file = body["file"] as? [String: Any], let url = file["url"] as? String, !url.isEmpty {
            return (url, true)
        }
        if body["file_upload"] != nil { return ("", true) }
        return nil
    }

    // MARK: Rich text

    /// The runs' text with no formatting (code blocks, captions).
    static func plainText(_ value: Any?) -> String {
        (value as? [[String: Any]] ?? []).map(runText).joined()
    }

    /// Rich text runs as Markdown: code, bold, italic, strikethrough and links. Emphasis wraps the
    /// run's words; its surrounding spaces stay outside the markers.
    static func richText(_ value: Any?) -> String {
        (value as? [[String: Any]] ?? []).map { run -> String in
            let text = runText(run)
            guard !text.isEmpty else { return "" }
            let annotations = run["annotations"] as? [String: Any] ?? [:]
            let leading = String(text.prefix { $0 == " " })
            let trailing = String(text.reversed().prefix { $0 == " " })
            guard leading.count < text.count else { return text }
            var core = String(text.dropFirst(leading.count).dropLast(trailing.count))
            if annotations["code"] as? Bool == true { core = "`\(core)`" }
            if annotations["bold"] as? Bool == true { core = "**\(core)**" }
            if annotations["italic"] as? Bool == true { core = "*\(core)*" }
            if annotations["strikethrough"] as? Bool == true { core = "~~\(core)~~" }
            if let link = runLink(run) { core = "[\(core)](\(link))" }
            return leading + core + trailing
        }.joined()
    }

    private static func runText(_ run: [String: Any]) -> String {
        if let plain = run["plain_text"] as? String { return plain }
        if let text = run["text"] as? [String: Any], let content = text["content"] as? String { return content }
        return ""
    }

    private static func runLink(_ run: [String: Any]) -> String? {
        if let href = run["href"] as? String, !href.isEmpty { return href }
        let link = (run["text"] as? [String: Any])?["link"] as? [String: Any]
        return (link?["url"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }
}
