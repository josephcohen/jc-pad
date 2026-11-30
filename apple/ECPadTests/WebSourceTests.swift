import XCTest

/// A linked web page read as draft material: text only, nothing that runs or styles it.
final class WebSourceTests: XCTestCase {
    func testPageKeepsReadableTextAndTitle() {
        let html = """
        <!doctype html><html><head><title>Q3 &amp; Q4 &#8211; Report</title><style>p { color: red }</style>
        <script>var secret = "never";</script></head>
        <body><nav><a href="/">Home</a> Menu items</nav>
        <h1>Results</h1><p>Revenue grew &gt; 10% &mdash; slower than planned.</p>
        <p>Second   paragraph,
        wrapped.</p><!-- a comment -->
        <ul><li>One</li><li>Two&nbsp;items</li></ul><script type="module">alert(1)</script>
        <footer>Copyright</footer><p>It&#x2019;s &amp;lt;fine&amp;gt;.</p></body></html>
        """
        let page = WebSource.page(fromHTML: html)
        XCTAssertEqual(page.title, "Q3 & Q4 – Report")
        XCTAssertEqual(page.text, "Results\nRevenue grew > 10% — slower than planned.\nSecond paragraph, wrapped.\nOne\nTwo items\nIt’s &lt;fine&gt;.")
        for gone in ["never", "color", "Menu items", "Copyright", "comment", "alert"] { XCTAssertFalse(page.text.contains(gone), gone) }
    }

    func testPageWithoutTitleAndTheCap() {
        XCTAssertNil(WebSource.page(fromHTML: "<p>Plain</p>").title)
        XCTAssertNil(WebSource.page(fromHTML: "<title>  </title><p>Plain</p>").title)
        let long = "<p>" + String(repeating: "word ", count: WebSource.maxText) + "</p>"
        XCTAssertEqual(WebSource.page(fromHTML: long).text.count, WebSource.maxText)
    }
}
