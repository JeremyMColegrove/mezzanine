import Foundation
import MediaCore
import Testing
@testable import AppCore

extension AppModelTests {
    // MARK: Household users

    @Test func switchingUserReplacesTheSessionAndLibrary() async throws {
        let (app, service, accounts) = try model(saved: true)
        await app.start()
        let kid = HomeUser(id: "kid", name: "Kid", isRestricted: true)
        service.household.withLock { $0 = [HomeUser(id: "owner", name: "Owner", isAdmin: true), kid] }
        #expect(try await app.homeUsers().count == 2)
        let before = app.library
        try await app.switchUser(to: kid, pin: nil)
        #expect(app.phase == .signedIn(Account(backend: .fake, id: "kid", username: "Kid")))
        #expect(try accounts.load()?.token == "token-kid")
        #expect(app.library != nil && app.library !== before)
        #expect(app.isCurrentUser(kid))
    }

    @Test func theCurrentUserIsMatchedByAccountIDNotName() async throws {
        let (app, _, _) = try model(saved: true)
        await app.start()
        guard case let .signedIn(account) = app.phase else { Issue.record("not signed in"); return }
        let me = HomeUser(id: "switch-me", accountID: account.id, name: "Someone Else")
        let namesake = HomeUser(id: "switch-other", accountID: "other-\(account.id)", name: account.displayName)
        #expect(app.isCurrentUser(me))
        #expect(!app.isCurrentUser(namesake), "same name, different user")
    }

    @Test func wrongPINKeepsTheCurrentUser() async throws {
        let (app, service, accounts) = try model(saved: true)
        await app.start()
        let owner = HomeUser(id: "owner", name: "Owner", isAdmin: true, isProtected: true)
        service.pins.withLock { $0 = ["owner": "1234"] }
        await #expect(throws: MediaError.wrongPIN) { try await app.switchUser(to: owner, pin: "0000") }
        #expect(try accounts.load()?.token == "saved-token")
        try await app.switchUser(to: owner, pin: "1234")
        #expect(try accounts.load()?.token == "token-owner")
    }
}
