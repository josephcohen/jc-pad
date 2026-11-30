import Foundation
import XCTest
@testable import SelfDriveKit

final class RequestTests: XCTestCase {
    private let id = "0b9d6f0e-6c1a-4c55-9a52-2b1f3f6f0a11"
    private let endpoint = SelfDriveEndpoint(base: URL(string: "https://ref.supabase.co/functions/v1/pos")!, appKey: "k3y")

    private func json(_ request: URLRequest) throws -> NSDictionary {
        let body = try XCTUnwrap(request.httpBody)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? NSDictionary)
    }

    private func assertAuthorized(_ request: URLRequest, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer k3y", file: file, line: line)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json", file: file, line: line)
    }

    func testListFeedback() {
        let request = SelfDriveRequest.listFeedback(endpoint)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.absoluteString, "https://ref.supabase.co/functions/v1/pos/api/feedback")
        XCTAssertNil(request.httpBody)
        assertAuthorized(request)
    }

    func testBaseWithATrailingSlashOrNoPath() {
        let slashed = SelfDriveEndpoint(base: URL(string: "https://ref.supabase.co/functions/v1/pos/")!, appKey: "k")
        XCTAssertEqual(SelfDriveRequest.listFeedback(slashed).url?.absoluteString, "https://ref.supabase.co/functions/v1/pos/api/feedback")
        let bare = SelfDriveEndpoint(base: URL(string: "https://os.example")!, appKey: "k")
        XCTAssertEqual(SelfDriveRequest.listFeedback(bare).url?.absoluteString, "https://os.example/api/feedback")
    }

    func testCreateFeedback() throws {
        let new = NewFeedback(text: "  Make the drawer wider \n", platform: "ios", appVersion: "1.0 (195)")
        let request = try SelfDriveRequest.createFeedback(endpoint, new)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.absoluteString, "https://ref.supabase.co/functions/v1/pos/api/feedback")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        assertAuthorized(request)
        XCTAssertEqual(try json(request), ["text": "Make the drawer wider", "platform": "ios", "appVersion": "1.0 (195)"])
    }

    func testAnswerCarriesReplyTo() throws {
        let new = NewFeedback(text: "The left one", platform: "macos", appVersion: "1.0 (195)", replyTo: id)
        let request = try SelfDriveRequest.createFeedback(endpoint, new)
        XCTAssertEqual(try json(request), ["text": "The left one", "platform": "macos", "appVersion": "1.0 (195)", "replyTo": id])
    }

    func testRecordingCarriesMediaPath() throws {
        let new = NewFeedback(text: "(screen recording)", platform: "ios", appVersion: "1.0 (195)", mediaPath: "abc.mp4")
        let request = try SelfDriveRequest.createFeedback(endpoint, new)
        XCTAssertEqual(try json(request)["mediaPath"] as? String, "abc.mp4")
        XCTAssertNil(try json(request)["replyTo"])
    }

    func testNewFeedbackKeepsWithinLimits() {
        let new = NewFeedback(text: String(repeating: "x", count: 6000), platform: "ios", appVersion: String(repeating: "9", count: 50))
        XCTAssertEqual(new.text.count, 5000)
        XCTAssertEqual(new.appVersion.count, 40)
    }

    func testSetStatus() throws {
        let request = try SelfDriveRequest.setStatus(endpoint, id: id, status: .wontDo)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.absoluteString, "https://ref.supabase.co/functions/v1/pos/api/feedback/\(id)/status")
        assertAuthorized(request)
        XCTAssertEqual(try json(request), ["status": "wont_do"])

        let planned = try SelfDriveRequest.setStatus(endpoint, id: id.uppercased(), status: .planned, resolution: "Go ahead")
        XCTAssertEqual(planned.url?.lastPathComponent, "status")
        XCTAssertTrue(planned.url?.absoluteString.contains(id) ?? false)
        XCTAssertEqual(try json(planned), ["status": "planned", "resolution": "Go ahead"])
    }

    func testIdsThatAreNotUUIDsAreRefused() {
        XCTAssertThrowsError(try SelfDriveRequest.setStatus(endpoint, id: "../reader", status: .planned)) { error in
            XCTAssertEqual(error as? SelfDriveError, .invalidID)
        }
        let answer = NewFeedback(text: "Hi", platform: "ios", appVersion: "1", replyTo: "nope")
        XCTAssertThrowsError(try SelfDriveRequest.createFeedback(endpoint, answer))
    }

    func testCreateMediaUpload() throws {
        let request = SelfDriveRequest.createMediaUpload(endpoint)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.absoluteString, "https://ref.supabase.co/functions/v1/pos/api/feedback/media")
        assertAuthorized(request)
        XCTAssertEqual(try json(request), [:])
    }

    func testUploadMediaHasNoAppKey() throws {
        let url = try XCTUnwrap(URL(string: "https://ref.supabase.co/storage/v1/object/upload/sign/feedback-media/a.mp4?token=t"))
        let request = SelfDriveRequest.uploadMedia(to: url)
        XCTAssertEqual(request.httpMethod, "PUT")
        XCTAssertEqual(request.url, url)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "video/mp4")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
    }

    func testSignedUploadURL() {
        let base = endpoint.base
        XCTAssertEqual(SelfDriveRequest.signedUploadURL("https://x.supabase.co/storage/v1/u?token=t", base: base)?.absoluteString,
                       "https://x.supabase.co/storage/v1/u?token=t")
        XCTAssertEqual(SelfDriveRequest.signedUploadURL("/storage/v1/u?token=t", base: base)?.absoluteString,
                       "https://ref.supabase.co/storage/v1/u?token=t")
        XCTAssertNil(SelfDriveRequest.signedUploadURL("http://x.example/u", base: base))
    }

    // MARK: Configuration

    func testValidatedBase() {
        XCTAssertNotNil(SelfDriveEndpoint.validatedBase("https://ref.supabase.co/functions/v1/pos"))
        XCTAssertNotNil(SelfDriveEndpoint.validatedBase(" https://os.example "))
        XCTAssertNil(SelfDriveEndpoint.validatedBase("http://os.example"))
        XCTAssertNil(SelfDriveEndpoint.validatedBase("https://user:pw@os.example"))
        XCTAssertNil(SelfDriveEndpoint.validatedBase("https://os.example/?q=1"))
        XCTAssertNil(SelfDriveEndpoint.validatedBase("https://os.example/#top"))
        XCTAssertNil(SelfDriveEndpoint.validatedBase(""))
    }

    func testResolveConfiguration() {
        let bundled = "https://ref.supabase.co/functions/v1/pos"
        XCTAssertEqual(SelfDriveConfiguration.resolve(savedOrigin: nil, bundledBase: bundled, appKey: "k"),
                       .success(SelfDriveEndpoint(base: URL(string: bundled)!, appKey: "k")))
        XCTAssertEqual(SelfDriveConfiguration.resolve(savedOrigin: "", bundledBase: bundled, appKey: " k \n"),
                       .success(SelfDriveEndpoint(base: URL(string: bundled)!, appKey: "k")))
        XCTAssertEqual(SelfDriveConfiguration.resolve(savedOrigin: "https://mine.example/pos", bundledBase: bundled, appKey: "k"),
                       .success(SelfDriveEndpoint(base: URL(string: "https://mine.example/pos")!, appKey: "k")))
        XCTAssertEqual(SelfDriveConfiguration.resolve(savedOrigin: nil, bundledBase: bundled, appKey: nil), .failure(.missingKey))
        XCTAssertEqual(SelfDriveConfiguration.resolve(savedOrigin: nil, bundledBase: bundled, appKey: "  "), .failure(.missingKey))
        XCTAssertEqual(SelfDriveConfiguration.resolve(savedOrigin: nil, bundledBase: nil, appKey: "k"), .failure(.missingBase))
        XCTAssertEqual(SelfDriveConfiguration.resolve(savedOrigin: nil, bundledBase: "$(JCPAD_API_BASE)", appKey: "k"), .failure(.missingBase))
        XCTAssertEqual(SelfDriveConfiguration.resolve(savedOrigin: "http://plain.example", bundledBase: bundled, appKey: "k"), .failure(.invalidBase))
    }

    func testKeychainIsShieldedInTests() {
        XCTAssertTrue(SelfDriveKeychain.isTestHost)
        XCTAssertNil(SelfDriveKeychain.readAppKey())
    }

    func testAppVersionFormat() {
        XCTAssertTrue(SelfDriveEnvironment.appVersion(bundle: Bundle(for: RequestTests.self)).contains("("))
        XCTAssertTrue(["ios", "macos"].contains(SelfDriveEnvironment.platform))
    }
}
