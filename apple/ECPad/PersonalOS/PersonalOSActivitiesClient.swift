import Foundation

/// The note-activities side of Personal OS (paths in `PersonalOSActivitiesAPI`).
protocol PersonalOSActivitiesTransport: Sendable {
    /// `GET` people context: the active people (ids and names) to match.
    func people(token: String) async throws -> [PersonalOSDirectory.Person]
    /// `GET` call sheet: source switches, epochs and identity keys for evidence.
    func callSheetConfig(token: String) async throws -> PersonalOSDirectory
    /// Upserts and deletes activities; a 404 (`PersonalOSCaptureError.status(404)`) means unsupported.
    func activities(_ body: NoteActivitiesBody, token: String) async throws -> NoteActivitiesReply
    /// One Call Sheet person or health record.
    func callSheet(_ record: CallSheetRecord, token: String) async throws
    /// Smart capture (adds an approved person).
    func capture(text: String, url: String?, token: String) async throws -> PersonalOSCaptureReply
}

/// Same client, origin checks, ephemeral session and no-redirect rule as capture.
extension PersonalOSCaptureClient: PersonalOSActivitiesTransport {
    func people(token: String) async throws -> [PersonalOSDirectory.Person] {
        let people = try await directory(PersonalOSActivitiesAPI.peoplePath, token: token).people
        NoteActivities.log.info("people: \(people.count, privacy: .public)")
        return people
    }

    func callSheetConfig(token: String) async throws -> PersonalOSDirectory {
        try await directory(PersonalOSActivitiesAPI.callSheetPath, token: token)
    }

    private func directory(_ path: String, token: String) async throws -> PersonalOSDirectory {
        let data = try await send(path, body: nil, token: token, log: NoteActivities.log)
        guard data.count <= 8_000_000, let directory = try? JSONDecoder().decode(PersonalOSDirectory.self, from: data) else {
            throw PersonalOSCaptureError.response
        }
        return directory
    }

    func activities(_ body: NoteActivitiesBody, token: String) async throws -> NoteActivitiesReply {
        let encoded = try PersonalOSActivitiesAPI.encode(body)
        guard encoded.count <= PersonalOSActivitiesAPI.maxBodyBytes else { throw PersonalOSCaptureError.tooLong }
        NoteActivities.log.info("activities: \(body.activities.count, privacy: .public) upserts, \(body.deleted.count, privacy: .public) deletes")
        let kind = body.activities.isEmpty
            ? (body.deleted == [PersonalOSActivitiesAPI.probeKey] ? "probe" : "\(body.deleted.count) deletes")
            : "\(body.activities.count) upserts" + (body.deleted.isEmpty ? "" : ", \(body.deleted.count) deletes")
        let data: Data
        do { data = try await send(PersonalOSActivitiesAPI.activitiesPath, body: encoded, token: token, log: NoteActivities.log, kind: kind) }
        catch PersonalOSCaptureError.status(409) {
            // A concurrent insert of the same key: once more after a second.
            try await Task.sleep(for: .seconds(1))
            data = try await send(PersonalOSActivitiesAPI.activitiesPath, body: encoded, token: token, log: NoteActivities.log, kind: kind)
        }
        guard data.count <= 65_536, let reply = try? JSONDecoder().decode(NoteActivitiesReply.self, from: data) else {
            throw PersonalOSCaptureError.response
        }
        return reply
    }

    func callSheet(_ record: CallSheetRecord, token: String) async throws {
        let encoded = try PersonalOSActivitiesAPI.encode(record)
        guard encoded.count <= PersonalOSActivitiesAPI.maxBodyBytes else { throw PersonalOSCaptureError.tooLong }
        let kind = switch record {
        case let .person(_, _, _, _, _, _, messages): "person, \(messages.count) messages"
        case let .health(status, _, _): "health " + status
        }
        _ = try await send(PersonalOSActivitiesAPI.callSheetPath, body: encoded, token: token, log: NoteActivities.log, kind: kind)
    }
}
