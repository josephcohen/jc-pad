import Foundation

/// What Apple Numbers and Google Sheets put on the pasteboard when cells are copied, written by
/// hand (synthetic data) from the formats those apps use (2026-11-16). Each fixture names the
/// pasteboard type it stands for:
/// - `public.utf8-plain-text` (`NSPasteboard.string(forType: .string)`, `UIPasteboard.string`):
///   tab-separated rows; a cell holding a line break or a leading quote is wrapped in double
///   quotes with inner quotes doubled (Numbers and Sheets alike).
/// - `public.html` (`NSPasteboard.string(forType: .html)`, `UIPasteboard` data for `UTType.html`):
///   Sheets' own `<google-sheets-html-origin>` markup, from Chrome as written and from Safari after
///   WebKit wraps it in a document. Numbers' rich copy is RTF (`public.rtf`), which the editor never
///   reads; the HTML shape below is what Cocoa writes for an RTF table, in case a copy brings one.
/// Pure Foundation, so the same file also builds into a command-line harness beside
/// `MarkdownTables.swift` to compare outputs before and after a change.
enum SpreadsheetPasteFixtures {
    // MARK: Apple Numbers, plain text (Mac and iPhone/iPad)

    /// Header row, an empty cell, currency / percent / thousands / negative-in-parentheses
    /// numbers, a cell with a pipe and one with a comma; the trailing newline Numbers ends with.
    static let numbersTSV = "Item\tOwner\tCost\tShare\n"
        + "Rent & utilities\tEddie\t$1,234.50\t12.5%\n"
        + "Software\t\t$89.00\t0.9%\n"
        + "Fees, misc.\tA | B\t(1,000.00)\t-3%\n"

    static let numbersTSVTable = """
    | Item | Owner | Cost | Share |
    | --- | --- | ---: | ---: |
    | Rent & utilities | Eddie | $1,234.50 | 12.5% |
    | Software |  | $89.00 | 0.9% |
    | Fees, misc. | A \\| B | (1,000.00) | -3% |
    """

    /// A cell with a line break (quoted, as Numbers writes it) and one with quotes inside.
    static let numbersLineBreakTSV = "Name\tNotes\n"
        + "Eddie\t\"First line\nSecond line\"\n"
        + "Alex\t\"Said \"\"hi\"\"\nthen left\"\n"

    static let numbersLineBreakTable = """
    | Name | Notes |
    | --- | --- |
    | Eddie | First line Second line |
    | Alex | Said "hi" then left |
    """

    /// A selection that ran past the data: two empty columns on the right, an empty row below.
    static let numbersTrailingEmptyTSV = "Day\tMiles\t\t\nMon\t3\t\t\nTue\t5.5\t\t\n\t\t\t\n"

    static let numbersTrailingEmptyTable = """
    | Day | Miles |
    | --- | ---: |
    | Mon | 3 |
    | Tue | 5.5 |
    """

    /// Rows of different lengths (another app's TSV): padded to the widest row.
    static let raggedTSV = "Name\tRole\tCity\nAmy\tLead\nBen\tDesign\tOslo\n"

    static let raggedTable = """
    | Name | Role | City |
    | --- | --- | --- |
    | Amy | Lead |  |
    | Ben | Design | Oslo |
    """

    /// One column (with and without a header): no table, the text pastes as it is.
    static let numbersSingleColumn = "Amount\n$1,234.50\n$89.00\n"
    static let numbersSingleColumnNoHeader = "1,200\n3,450\n12,000\n"
    /// One row and one cell: no table.
    static let numbersSingleRow = "Item\tOwner\tCost\n"
    static let numbersSingleCell = "$1,234.50"
    static let numbersSingleCellWithBreak = "First line\nSecond line"

    // MARK: Google Sheets, HTML (Chrome writes it as is)

    private static let td = "overflow:hidden;padding:2px 3px 2px 3px;vertical-align:bottom;"

    /// Bold header (by style, as Sheets does), `&amp;` and `&nbsp;`, a formula attribute holding
    /// `>`, a two-row merge with a `<br>` inside, a link, a pipe, right-aligned numbers and a
    /// three-column merge.
    static let sheetsChromeHTML = "<meta charset='utf-8'><google-sheets-html-origin>"
        + "<style type=\"text/css\"><!--td {border: 1px solid #cccccc;}br {mso-data-placement:same-cell;}--></style>"
        + "<table xmlns=\"http://www.w3.org/1999/xhtml\" cellspacing=\"0\" cellpadding=\"0\" dir=\"ltr\" border=\"1\" "
        + "style=\"table-layout:fixed;font-size:10pt;font-family:Arial;width:0px;border-collapse:collapse;border:none\" data-sheets-root=\"1\">"
        + "<colgroup><col width=\"140\"/><col width=\"100\"/><col width=\"100\"/><col width=\"120\"/></colgroup><tbody>"
        + "<tr style=\"height:21px;\">"
        + "<td style=\"\(td)font-weight:bold;\">Project</td>"
        + "<td style=\"\(td)font-weight:bold;\">Cost</td>"
        + "<td style=\"\(td)font-weight:bold;\">Share</td>"
        + "<td style=\"\(td)font-weight:bold;\">Status</td></tr>"
        + "<tr style=\"height:21px;\">"
        + "<td style=\"\(td)\" data-sheets-value=\"{&quot;1&quot;:2,&quot;2&quot;:&quot;Rent &amp; utilities&quot;}\">Rent &amp; utilities</td>"
        + "<td style=\"\(td)text-align:right;\" data-sheets-value=\"{&quot;1&quot;:3,&quot;3&quot;:1234.5}\" "
        + "data-sheets-formula=\"=IF(R[0]C[1]>0,R[0]C[1]*10287.5,0)\">$1,234.50</td>"
        + "<td style=\"\(td)text-align:right;\">12%</td>"
        + "<td style=\"\(td)\">On&nbsp;track</td></tr>"
        + "<tr style=\"height:21px;\">"
        + "<td style=\"\(td)\" rowspan=\"2\">Website<br>redesign</td>"
        + "<td style=\"\(td)text-align:right;\">$89.00</td>"
        + "<td style=\"\(td)text-align:right;\">0.9%</td>"
        + "<td style=\"\(td)\"><a class=\"in-cell-link\" href=\"https://example.com/brief?a=1&amp;b=2\" target=\"_blank\">Brief</a></td></tr>"
        + "<tr style=\"height:21px;\">"
        + "<td style=\"\(td)text-align:right;\">(1,000.00)</td>"
        + "<td style=\"\(td)text-align:right;\">-3%</td>"
        + "<td style=\"\(td)\">A | B</td></tr>"
        + "<tr style=\"height:21px;\">"
        + "<td style=\"\(td)font-weight:bold;\" colspan=\"3\">Total across all items</td>"
        + "<td style=\"\(td)\">Done</td></tr>"
        + "</tbody></table></google-sheets-html-origin>"

    static let sheetsTable = """
    | Project | Cost | Share | Status |
    | --- | ---: | ---: | --- |
    | Rent & utilities | $1,234.50 | 12% | On track |
    | Website redesign | $89.00 | 0.9% | [Brief](https://example.com/brief?a=1&b=2) |
    |  | (1,000.00) | -3% | A \\| B |
    | Total across all items |  |  | Done |
    """

    /// The same copy from Safari: WebKit hands the page's markup over inside a document, the
    /// stylesheet as text in `<head>`.
    static let sheetsSafariHTML = "<html><head><meta charset=\"UTF-8\"><title></title>"
        + "<style type=\"text/css\">td {border: 1px solid #cccccc;}br {mso-data-placement:same-cell;}</style></head><body>"
        + sheetsChromeHTML.replacingOccurrences(of: "<meta charset='utf-8'>", with: "")
        + "</body></html>"

    /// Sheets' plain text beside its HTML: tabs, the merged cells' text in their first cell, the
    /// line break quoted.
    static let sheetsTSV = "Project\tCost\tShare\tStatus\n"
        + "Rent & utilities\t$1,234.50\t12%\tOn track\n"
        + "\"Website\nredesign\"\t$89.00\t0.9%\tBrief\n"
        + "\t(1,000.00)\t-3%\tA | B\n"
        + "Total across all items\t\t\tDone"

    static let sheetsTSVTable = """
    | Project | Cost | Share | Status |
    | --- | ---: | ---: | --- |
    | Rent & utilities | $1,234.50 | 12% | On track |
    | Website redesign | $89.00 | 0.9% | Brief |
    |  | (1,000.00) | -3% | A \\| B |
    | Total across all items |  |  | Done |
    """

    /// One row, one column, one cell (Sheets copies a lone cell as a styled span).
    static let sheetsSingleRowHTML = "<google-sheets-html-origin><table><tbody><tr><td>Item</td><td>Owner</td></tr></tbody></table></google-sheets-html-origin>"
    static let sheetsSingleColumnHTML = "<google-sheets-html-origin><table><tbody><tr><td>Amount</td></tr><tr><td>$1,234.50</td></tr></tbody></table></google-sheets-html-origin>"
    static let sheetsSingleCellHTML = "<meta charset='utf-8'><google-sheets-html-origin><style type=\"text/css\"><!--td {border: 1px solid #cccccc;}--></style>"
        + "<span style=\"font-size:10pt;font-family:Arial;font-style:normal;\" data-sheets-value=\"{&quot;1&quot;:3,&quot;3&quot;:1234.5}\">$1,234.50</span></google-sheets-html-origin>"
    static let sheetsSingleCellTableHTML = "<google-sheets-html-origin><table><tbody><tr><td>$1,234.50</td></tr></tbody></table></google-sheets-html-origin>"

    // MARK: Cocoa's HTML for an RTF table (what a Numbers copy would carry as HTML)

    static let cocoaHTML = """
    <!DOCTYPE html PUBLIC "-//W3C//DTD HTML 4.01//EN" "http://www.w3.org/TR/html4/strict.dtd">
    <html>
    <head>
    <meta http-equiv="Content-Type" content="text/html; charset=UTF-8">
    <meta http-equiv="Content-Style-Type" content="text/css">
    <title></title>
    <style type="text/css">
    p.p1 {margin: 0.0px 0.0px 0.0px 0.0px; font: 10.0px 'Helvetica Neue'}
    table.t1 {border-collapse: collapse}
    td.td1 {border-style: solid; border-width: 1.0px; padding: 4.0px}
    </style>
    </head>
    <body>
    <table cellspacing="0" cellpadding="0" class="t1">
    <tbody>
    <tr>
    <td valign="top" class="td1"><p class="p1"><b>Item</b></p></td>
    <td valign="top" class="td1"><p class="p1"><b>Cost</b></p></td>
    </tr>
    <tr>
    <td valign="top" class="td1"><p class="p1">Rent &amp; utilities</p></td>
    <td valign="top" class="td1"><p class="p1">$1,234.50</p></td>
    </tr>
    <tr>
    <td valign="top" class="td1"><p class="p1">First line</p><p class="p1">Second line</p></td>
    <td valign="top" class="td1"><p class="p1">$89.00</p></td>
    </tr>
    </tbody>
    </table>
    </body>
    </html>
    """

    static let cocoaTable = """
    | **Item** | **Cost** |
    | --- | ---: |
    | Rent & utilities | $1,234.50 |
    | First line Second line | $89.00 |
    """

    // MARK: Not tables

    /// A web page's selection: prose around a table. Converting would drop the prose.
    static let articleHTML = "<p>Our plan for the quarter.</p><table><tr><td>A</td><td>B</td></tr><tr><td>1</td><td>2</td></tr></table><p>More after the table.</p>"

    static let prose: [String] = [
        "Hi Eddie,\nThanks for the notes, see you Tuesday.\n",
        "1 Infinite Loop, Cupertino\nCA 95014, USA",
        "\tlet a = 1\n\tlet b = 2",
        "Agenda:\tMonday\nBring the notes.",
        "Just a sentence.\nAnother one, with a comma.",
        "Milk, eggs, bread\nApples, pears, plums",
        "Best,\nEddie",
        "Lines\n\twith an indent\n\tand another",
    ]

    /// Machine-made CSV (no space after its commas, a header of names) still becomes a table.
    static let csv = "Name,Plan,Seats\nEddie,\"One, then two\",3\nAlex,Lean,12"

    static let csvTable = """
    | Name | Plan | Seats |
    | --- | --- | ---: |
    | Eddie | One, then two | 3 |
    | Alex | Lean | 12 |
    """
}
