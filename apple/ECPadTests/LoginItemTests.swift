import AppKit
import ServiceManagement
import SwiftUI
import XCTest

/// Open at Login: the first-run default registers once, the writer's Off is respected, the
/// toggle shows the system's status. A stand-in replaces `SMAppService` (never registered here).
@MainActor
final class LoginItemTests: XCTestCase {
    private final class FakeService: LoginItemService {
        var status: SMAppService.Status = .notRegistered
        var registers = 0, unregisters = 0, opened = 0
        var registerStatus: SMAppService.Status = .enabled
        var fails = false
        func register() throws {
            registers += 1
            if fails { throw NSError(domain: "SMAppServiceErrorDomain", code: 1) }
            status = registerStatus
        }
        func unregister() throws {
            unregisters += 1
            if fails { throw NSError(domain: "SMAppServiceErrorDomain", code: 1) }
            status = .notRegistered
        }
        func openLoginItemsSettings() { opened += 1 }
    }

    private var defaults: UserDefaults!
    private var suite = ""

    override func setUp() {
        suite = "ecpad.tests.login.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
    }

    func testFirstLaunchRegistersOnceThenLeavesItAlone() {
        let service = FakeService()
        let item = LoginItem(service: service, defaults: defaults)
        item.applyDefault()
        XCTAssertEqual(service.registers, 1)
        XCTAssertEqual(item.status, .on)
        XCTAssertTrue(item.isOn)
        XCTAssertEqual(defaults.object(forKey: LoginItem.preferenceKey) as? Bool, true)
        XCTAssertNil(item.note)

        // Later launches only read the status, even after it was removed in System Settings.
        service.status = .notRegistered
        let next = LoginItem(service: service, defaults: defaults)
        next.applyDefault()
        XCTAssertEqual(service.registers, 1, "The default applies once")
        XCTAssertEqual(next.status, .off)
    }

    func testTurningItOffIsRespectedAtLaunch() {
        let service = FakeService()
        let item = LoginItem(service: service, defaults: defaults)
        item.applyDefault()
        item.setOn(false)
        XCTAssertEqual(service.unregisters, 1)
        XCTAssertEqual(item.status, .off)
        XCTAssertFalse(item.isOn)
        XCTAssertEqual(defaults.object(forKey: LoginItem.preferenceKey) as? Bool, false)

        let relaunch = LoginItem(service: service, defaults: defaults)
        relaunch.applyDefault()
        XCTAssertEqual(service.registers, 1, "Off stays off")
        XCTAssertFalse(relaunch.isOn)

        relaunch.setOn(true)
        XCTAssertEqual(service.registers, 2)
        XCTAssertTrue(relaunch.isOn)
    }

    func testApprovalPendingShowsTheWayToSystemSettings() {
        let service = FakeService()
        service.registerStatus = .requiresApproval
        let item = LoginItem(service: service, defaults: defaults)
        item.applyDefault()
        XCTAssertEqual(item.status, .needsApproval)
        XCTAssertTrue(item.isOn, "Registered: the toggle is on while approval is pending")
        XCTAssertEqual(item.note, "Allow EC Pad in System Settings › General › Login Items to open it at login.")
        item.openLoginItemsSettings()
        XCTAssertEqual(service.opened, 1)
        // Already registered: turning it on again does not register twice.
        item.setOn(true)
        XCTAssertEqual(service.registers, 1)
    }

    func testFailuresAreShownAndUnavailableIsSaidPlainly() {
        let service = FakeService()
        service.fails = true
        let item = LoginItem(service: service, defaults: defaults)
        item.applyDefault()
        XCTAssertEqual(item.status, .off)
        XCTAssertEqual(item.note, "EC Pad couldn't be added to your login items.")
        service.fails = false
        service.status = .notFound
        item.refresh()
        item.setOn(false)
        XCTAssertEqual(service.unregisters, 0, "Nothing to remove")
        XCTAssertEqual(item.status, .unavailable)
        XCTAssertEqual(item.note, "Open at login isn't available for this copy of EC Pad.")
        XCTAssertEqual(LoginItem.status(.enabled), .on)
        XCTAssertEqual(LoginItem.status(.notRegistered), .off)
    }

    /// Settings › Writing with Open at Login on, and waiting for approval, light + dark.
    /// PNGs: `settings-writing-login-<on|approval>-<light|dark>.png`.
    func testSettingsSnapshots() throws {
        for (name, registered) in [("on", SMAppService.Status.enabled), ("approval", .requiresApproval)] {
            let service = FakeService()
            service.registerStatus = registered
            let model = AppModel(lock: AppLock(enabled: false))
            model.loginItem = LoginItem(service: service, defaults: defaults)
            defaults.removeObject(forKey: LoginItem.preferenceKey)
            model.loginItem.applyDefault()
            let form = SettingsForm(panes: [.writing], refreshesKey: false).environment(model).environment(\.theme, .standard).environment(\.solidGlass, true)
            let fitted = NSHostingView(rootView: form).fittingSize
            XCTAssertGreaterThanOrEqual(fitted.width, Theme.standard.settingsWidth,
                                        "560 pt is the resizable window's minimum, not a fixed content width")
            for dark in [false, true] {
                let host = NSHostingView(rootView: form)
                host.frame = NSRect(origin: .zero, size: NSSize(width: Theme.standard.settingsWidth, height: fitted.height))
                let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
                window.appearance = appearance
                window.contentView = host
                RunLoop.current.run(until: Date().addingTimeInterval(0.3))
                var data: Data?
                appearance.performAsCurrentDrawingAppearance {
                    guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
                    host.cacheDisplay(in: host.bounds, to: rep)
                    data = rep.representation(using: .png, properties: [:])
                }
                window.close()
                _ = try EditorSnapshotTests.write(XCTUnwrap(data), name: "settings-writing-login-\(name)-\(dark ? "dark" : "light")")
            }
        }
    }
}
