import SwiftUI
import XCTest

/// Insights people matched to Personal OS people (synthetic directory, mocked transport).
@MainActor
final class PersonalOSPeopleMatchTests: XCTestCase {
    private typealias Person = PersonalOSDirectory.Person
    private let directory = [
        Person(id: "p-ada", name: "Ada Lovelace"),
        Person(id: "p-bo", name: "Bo Synthetic", aliases: ["Bobby"]),
        Person(id: "p-jo1", name: "Jo Alpha"),
        Person(id: "p-jo2", name: "Jo Beta"),
        Person(id: "p-ren", name: "René Ödegaard"),
    ]

    private func trend(_ name: String, aliases: [String] = []) -> PersonTrend {
        PersonTrend(name: name, aliases: aliases, mentions: 1, lastDay: "2026-10-05", change: "", quotes: [])
    }

    func testMatchesByNameAliasAndUniqueFirstName() {
        XCTAssertEqual(PersonalOSPeopleMatch.person(for: trend("ada  lovelace"), in: directory)?.id, "p-ada", "case and spacing")
        XCTAssertEqual(PersonalOSPeopleMatch.person(for: trend("Ada"), in: directory)?.id, "p-ada", "the only Ada")
        XCTAssertEqual(PersonalOSPeopleMatch.person(for: trend("Bobby"), in: directory)?.id, "p-bo", "a Personal OS alias")
        XCTAssertEqual(PersonalOSPeopleMatch.person(for: trend("B.", aliases: ["Bo Synthetic"]), in: directory)?.id, "p-bo", "an Insights alias")
        XCTAssertEqual(PersonalOSPeopleMatch.person(for: trend("Rene Odegaard"), in: directory)?.id, "p-ren", "accents")
    }

    func testAmbiguousOrUnknownNamesStayAsWritten() {
        XCTAssertNil(PersonalOSPeopleMatch.person(for: trend("Jo"), in: directory), "two Jos")
        XCTAssertNil(PersonalOSPeopleMatch.person(for: trend("Ada Byron"), in: directory), "a full name never matches a first name alone")
        XCTAssertNil(PersonalOSPeopleMatch.person(for: trend("Carla"), in: directory))
        XCTAssertNil(PersonalOSPeopleMatch.person(for: trend("Ada"), in: []), "unpaired: no directory")
    }

    func testProfileLinkIsTheCallSheetRoute() {
        XCTAssertEqual(PersonalOSPeopleMatch.profileURL(origin: "https://personal.example", id: "p-ada")?.absoluteString,
                       "https://personal.example/friends?person=p-ada")
        XCTAssertEqual(PersonalOSPeopleMatch.profileURL(origin: "https://personal.example/", id: "a&b c")?.absoluteString,
                       "https://personal.example/friends?person=a%26b%20c")
        XCTAssertNil(PersonalOSPeopleMatch.profileURL(origin: "http://personal.example", id: "p-ada"), "HTTPS only")
        XCTAssertNil(PersonalOSPeopleMatch.profileURL(origin: "https://personal.example", id: ""))
    }

    func testTheDirectoryIsReadOnlyWhenPaired() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockGranolaProtocol.self]
        MockGranolaProtocol.reset { _ in
            .init(json: #"{"people":[{"id":"p-ada","name":"Ada Lovelace","phone":null,"email":null,"contextAt":null}]}"#)
        }
        func controller(token: String?) -> PersonalOSActivitiesController {
            let c = PersonalOSActivitiesController(location: { _ in URL(fileURLWithPath: "/dev/null") },
                client: { try PersonalOSCaptureClient(origin: $0, configuration: config) },
                readToken: { token }, debounce: .seconds(3600), interval: .seconds(3600))
            c.origin = { "https://personal.example" }
            return c
        }

        let unpaired = controller(token: nil)
        XCTAssertNil(unpaired.links(for: [trend("Ada")]), "directory not read yet: the shared copy keeps its links")
        unpaired.loadDirectory()
        await unpaired.finishDirectory()
        XCTAssertTrue(MockGranolaProtocol.paths.isEmpty, "no token: no request")
        XCTAssertNil(unpaired.match(trend("Ada")), "unpaired: names as written")
        XCTAssertEqual(unpaired.links(for: [trend("Ada")]), [:], "unpaired: no links")

        let paired = controller(token: "synthetic-token")
        var changes = 0
        paired.onDirectoryChange = { changes += 1 }
        paired.loadDirectory()
        await paired.finishDirectory()
        XCTAssertEqual(changes, 1, "the shared Insights copy is relinked once the directory arrives")
        XCTAssertEqual(paired.links(for: [trend("Ada"), trend("Carla")]),
                       ["Ada": PersonalOSLink(name: "Ada Lovelace", url: "https://personal.example/friends?person=p-ada")])
        XCTAssertEqual(MockGranolaProtocol.paths, ["/api/capture/people/context"])
        let match = paired.match(trend("Ada"))
        XCTAssertEqual(match?.person.name, "Ada Lovelace")
        XCTAssertEqual(match?.url?.absoluteString, "https://personal.example/friends?person=p-ada")
        paired.loadDirectory()
        await paired.finishDirectory()
        XCTAssertEqual(MockGranolaProtocol.paths.count, 1, "read at most every 5 minutes")
    }

    /// Offscreen: the People row by its Personal OS name with the quiet link (`personalos-people-*.png`).
    func testThePeopleRowShowsThePersonalOSName() throws {
        let person = trend("Ada")
        for dark in [false, true] {
            let view = VStack(alignment: .leading, spacing: 24) {
                PersonTrendView(person: person, match: ("Ada Lovelace", URL(string: "https://personal.example/friends?person=p-ada")))
                PersonTrendView(person: trend("Carla"))
            }
            .padding(24).frame(width: 520, height: 180, alignment: .topLeading)
            .background(Theme.standard.mainBg.color)
            .environment(\.theme, Theme.standard).environment(\.solidGlass, true)
            let host = NSHostingView(rootView: view)
            host.frame = NSRect(x: 0, y: 0, width: 520, height: 180)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
            window.appearance = appearance
            window.contentView = host
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            var data: Data?
            appearance.performAsCurrentDrawingAppearance {
                guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
                host.cacheDisplay(in: host.bounds, to: rep)
                data = rep.representation(using: .png, properties: [:])
            }
            window.close()
            _ = try EditorSnapshotTests.write(XCTUnwrap(data), name: "personalos-people-\(dark ? "dark" : "light")")
        }
    }
}
