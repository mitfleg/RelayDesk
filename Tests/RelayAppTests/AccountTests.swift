import Foundation
import XCTest
import RelayCore
@testable import RelayApp

final class AccountTests: XCTestCase {
    func testCompanionOnlyReportsPublicPlansOfSignedInAccount() throws {
        typealias Status = LocalExtensionServer.CompanionAccount
        let plans = ["private", "plus", "private", "admin", "token", "person@example.org"]
        for state in [Status.State.checking, .delayed, .signedOut] {
            XCTAssertEqual(Status(state: state, plans: plans).plans, [])
        }
        let data = try JSONEncoder().encode(Status(state: .signedIn, plans: plans))
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["state", "plans"])
        XCTAssertEqual(json["plans"] as? [String], ["plus", "private"])
        XCTAssertEqual(json["state"] as? String, "signedIn")
    }

    let first = "00000000-0000-4000-8000-000000000001"
    let next = "00000000-0000-4000-8000-000000000002"
    func grant(_ uuid: String, _ host: String, id: String = "subscription") -> Subscription {
        Subscription(id: id, plan: "plus", code: "pl", until: 2200000000000, status: .ready, revision: host,
                     link: "vless://\(uuid)@\(host):443?security=tls&type=tcp")
    }

    @MainActor func testRotatingCredentialsKeepsRoutesAndRollsBack() async throws {
        let paths = Paths(home: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: paths.home) }
        let (original, secret) = try AccountProfiles.prepare(grant(first,"203.0.113.6"), previous: nil) { _, _ in ("192.0.2.1",nil) }
        var database = Profiles()
        let initial = AccountProfiles.applying(original,to: database)
        XCTAssertEqual(initial.activeID,original.id)
        XCTAssertEqual(initial.geminiID,original.id)
        XCTAssertEqual(initial.bbID,original.id)
        try await AccountProfiles.commit(initial, replacing: database, paths: paths, secret: (original, secret)) { database = $0 }
        let custom = Profile(name: "Own",host: "203.0.113.5",username: "user",egressIP: "192.0.2.2")
        database.servers.append(custom)
        database.activeID = custom.id
        database.backupID = original.id
        let old = database
        let (new, password) = try AccountProfiles.prepare(grant(next,"203.0.113.7"),previous:original) { _, _ in ("192.0.2.3",nil) }
        XCTAssertEqual(original.id, new.id)
        let updated = AccountProfiles.applying(new,to:database)
        XCTAssertEqual(updated.backupID,original.id)
        XCTAssertEqual(updated.active,custom)
        XCTAssertEqual(Session.changedServices(from:database,to:updated),[.antigravity,.bb])
        do {
            try await AccountProfiles.commit(updated, replacing: old, paths: paths, secret: (new,password)) { _ in
                XCTAssertEqual(UpstreamSecretStore.load(for:new.secretID,paths:paths),password)
                throw DeviceError.invalid
            }
            XCTFail("Expected failed switch")
        } catch DeviceError.invalid {}
        XCTAssertEqual(database,old)
        XCTAssertEqual(UpstreamSecretStore.load(for:original.secretID,paths:paths),secret)
        XCTAssertNil(UpstreamSecretStore.load(for:new.secretID,paths:paths))
        try await AccountProfiles.commit(updated,replacing:old,paths:paths,secret:(new,password)) { database = $0 }
        XCTAssertNil(UpstreamSecretStore.load(for:original.secretID,paths:paths))
        XCTAssertEqual(AccountProfiles.known(database,paths:paths),["subscription":"203.0.113.7"])
        let encoded = try JSONEncoder().encode(database)
        XCTAssertFalse(String(decoding:encoded,as:UTF8.self).contains(next))
        XCTAssertEqual(try JSONDecoder().decode(Profiles.self,from:encoded),database)
        let clean = AccountProfiles.removing([custom.id,original.id],from:database)
        try await AccountProfiles.commit(clean,replacing:database,paths:paths) { database = $0 }
        XCTAssertEqual(database.active,custom)
        XCTAssertEqual(database.servers,[custom])
        XCTAssertNil(database.backupID)
        XCTAssertNil(database.geminiID)
        XCTAssertNil(UpstreamSecretStore.load(for:new.secretID,paths:paths))
    }

    func testSeparateSubscriptionsNeverOverwriteEachOther() throws {
        let (a,_) = try AccountProfiles.prepare(grant(first,"203.0.113.6"), previous:nil) { _,_ in ("192.0.2.1",nil) }
        let other = grant(next,"203.0.113.6",id:"second")
        XCTAssertThrowsError(try AccountProfiles.prepare(other,previous:a) { _,_ in XCTFail();return ("",nil) })
        XCTAssertThrowsError(try AccountProfiles.prepare(grant(first,"203.0.113.7"),previous:a) { _,_ in throw DeviceError.invalid })
        let (b,_) = try AccountProfiles.prepare(other,previous:nil) { _,_ in ("192.0.2.1",nil) }
        let db = AccountProfiles.applying(b,to:Profiles(activeID:a.id,servers:[a]))
        XCTAssertEqual(db.servers.count,2)
        XCTAssertEqual(db.active,a)
        XCTAssertNil(db.geminiID)
    }

    func testSwiftClientWithLocalCabinet() async throws {
        guard ProcessInfo.processInfo.environment["RELAYDESK_TEST_CABINET"] == "1" else {
            throw XCTSkip("Requires Node and a temporary loopback listener")
        }
        let root = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath:"/usr/bin/env")
        process.arguments = ["node",root.appendingPathComponent("website/tests/native-fixture.mjs").path]
        process.standardInput = input; process.standardOutput = output
        try process.run()
        defer { input.fileHandleForWriting.closeFile(); process.waitUntilExit() }
        func line() throws -> String {
            var data = Data()
            while let byte = try output.fileHandleForReading.read(upToCount:1)?.first, byte != 10 { data.append(byte) }
            return String(decoding:data,as:UTF8.self)
        }
        let url = try XCTUnwrap(URL(string:try line()))
        let api = AccountClient(cabinet:url)
        let pair = try await api.begin()
        let key = DeviceKey(ticket:pair.ticket,secret:pair.secret)
        let pending = try await api.sync(key,known:[:])
        XCTAssertNil(pending)
        input.fileHandleForWriting.write(Data("\(pair.ticket) \(pair.code)\n".utf8))
        XCTAssertEqual(try line(),"ready")
        let initial = try await api.sync(key,known:[:])
        let one = try XCTUnwrap(initial?.grants.first)
        XCTAssertEqual(one.code,"nl")
        let known = [one.id:try XCTUnwrap(one.revision)]
        let unchanged = try await api.sync(key,known:known)
        XCTAssertNil(unchanged?.grants.first?.link)
        input.fileHandleForWriting.write(Data("rotate\n".utf8))
        XCTAssertEqual(try line(),"ready")
        let updated = try await api.sync(key,known:known)
        let two = try XCTUnwrap(updated?.grants.first)
        XCTAssertEqual(two.id,one.id)
        XCTAssertEqual(two.until,one.until)
        XCTAssertEqual(two.code,"pl")
        XCTAssertNotEqual(one.link,two.link)
        try await api.disconnect(key)
        do { _ = try await api.sync(key,known:[:]); XCTFail("Revoked key accepted") }
        catch DeviceError.revoked {}
    }
}
