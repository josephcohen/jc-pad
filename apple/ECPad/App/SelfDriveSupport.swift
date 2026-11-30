import Foundation
import SelfDriveKit

@MainActor
enum ECPadSelfDrive {
    static let shared = SelfDriveSession(projectSlug: "ec-pad")
}
