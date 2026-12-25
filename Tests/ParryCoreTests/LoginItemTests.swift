import Foundation
import ServiceManagement
import Testing
@testable import parry

private final class TestLoginService: LoginService {
    var status: SMAppService.Status = .notRegistered
    var nextStatus: SMAppService.Status = .enabled
    var shouldFail = false
    var registrations = 0
    var removals = 0

    func register() throws {
        registrations += 1
        status = nextStatus
        if shouldFail { throw CocoaError(.fileWriteNoPermission) }
    }

    func unregister() throws {
        removals += 1
        if shouldFail { throw CocoaError(.fileWriteNoPermission) }
        status = .notRegistered
    }
}

@Test @MainActor func loginChangesRequireAnExplicitRequestAndFollowSystemSettings() {
    let service = TestLoginService()
    let login = LoginItem(service: service, readOnly: false)
    #expect(!login.isRegistered)
    login.setEnabled(false)
    #expect(service.registrations == 0)
    #expect(service.removals == 0)

    service.status = .enabled
    login.setEnabled(true)
    #expect(service.registrations == 0)
    #expect(login.status == .enabled)
    service.status = .notRegistered
    login.setEnabled(false)
    #expect(service.removals == 0)
    #expect(!login.isRegistered)
    service.status = .enabled
    login.refresh()
    #expect(login.isRegistered)
}

@Test @MainActor func loginResetAlsoRemovesUnapprovedRegistrations() {
    let service = TestLoginService()
    service.nextStatus = .requiresApproval
    let login = LoginItem(service: service, readOnly: false)
    login.setEnabled(true)
    #expect(login.status == .requiresApproval)
    #expect(login.isRegistered)
    login.setEnabled(true)
    #expect(service.registrations == 1)
    login.setEnabled(false)
    #expect(service.removals == 1)
    #expect(!login.isRegistered)
}

@Test @MainActor func loginRegistrationErrorCanStillLeaveAnItemAwaitingApproval() {
    let service = TestLoginService()
    service.nextStatus = .requiresApproval
    service.shouldFail = true
    let login = LoginItem(service: service, readOnly: false)
    login.setEnabled(true)
    #expect(service.registrations == 1)
    #expect(login.status == .requiresApproval)
    #expect(login.failure == nil)

    login.setEnabled(false)
    #expect(service.removals == 1)
    #expect(login.status == .requiresApproval)
    #expect(login.failure != nil)
}

@Test @MainActor func loginFailureKeepsActualStateAndCanBeRetried() {
    let service = TestLoginService()
    let login = LoginItem(service: service, readOnly: false)
    service.nextStatus = .notRegistered
    service.shouldFail = true
    login.setEnabled(true)
    #expect(login.failure != nil)
    #expect(!login.isRegistered)
    service.nextStatus = .enabled
    service.shouldFail = false
    login.setEnabled(true)
    #expect(login.failure == nil)
    #expect(login.status == .enabled)
    service.shouldFail = true
    login.setEnabled(false)
    #expect(login.failure != nil)
    #expect(login.isRegistered)
    service.status = .notRegistered
    login.refresh()
    #expect(login.failure == nil)
}

@Test @MainActor func readOnlyAppDoesNotRegisterAtLogin() {
    let service = TestLoginService()
    let login = LoginItem(service: service, readOnly: true)
    login.setEnabled(true)
    #expect(service.registrations == 0)
    #expect(!login.isRegistered)
}

@Test func loginIsSearchableInGeneral() {
    #expect(Page.general.matches(L("launchAtLogin")))
    #expect(Page.general.matches(L("loginItems")))
}
