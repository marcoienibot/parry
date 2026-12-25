import ServiceManagement
import SwiftUI

protocol LoginService {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

extension SMAppService: LoginService {}

@MainActor final class LoginItem: ObservableObject {
    private let service: LoginService
    let readOnly: Bool
    @Published private(set) var status: SMAppService.Status
    @Published private(set) var failure: String?

    init(service: LoginService = SMAppService.mainApp,
         readOnly: Bool = (try? Bundle.main.bundleURL.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == true) {
        self.service = service
        self.readOnly = readOnly
        status = service.status
    }

    // A login item awaiting approval can still be enabled from System Settings.
    var isRegistered: Bool { status == .enabled || status == .requiresApproval }

    func refresh() {
        let current = service.status
        if status != current {
            status = current
            failure = nil
        }
    }

    func setEnabled(_ enabled: Bool) {
        // System Settings may have changed the registration since the last refresh.
        refresh()
        failure = nil
        do {
            if enabled {
                guard !readOnly, !isRegistered else { return }
                try service.register()
            } else {
                guard isRegistered else { return }
                try service.unregister()
            }
            refresh()
        } catch {
            refresh()
            // Registration can throw even though macOS saved the item for approval.
            if enabled && status == .requiresApproval { return }
            failure = error.localizedDescription
        }
    }
}

struct LoginToggle: View {
    @ObservedObject var login: LoginItem

    var body: some View {
        Toggle(L("launchAtLogin"), isOn: Binding(get: { login.status == .enabled }, set: { enabled in
            login.setEnabled(enabled)
            if enabled && login.status == .requiresApproval {
                SMAppService.openSystemSettingsLoginItems()
            }
        }))
        .disabled(login.readOnly && login.status != .enabled)
        .onAppear(perform: login.refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            login.refresh()
        }
        if let failure = login.failure {
            VStack(alignment: .leading, spacing: 5) {
                Text(L("loginFailed")).foregroundStyle(.red)
                Text(failure).font(.callout).fixedSize(horizontal: false, vertical: true)
                Button(L("loginItems"), action: SMAppService.openSystemSettingsLoginItems)
            }
        } else if login.readOnly && login.status != .enabled {
            Text(L("loginInstall")).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else if login.status == .requiresApproval {
            Button(L("loginApproval"), action: SMAppService.openSystemSettingsLoginItems)
        }
    }
}
