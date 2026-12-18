import Combine
import ServiceManagement

@MainActor
protocol LoginItemService {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

extension SMAppService: LoginItemService {}

@MainActor
final class LoginItemSettings: ObservableObject {
    @Published private(set) var status: SMAppService.Status = .notRegistered
    @Published private(set) var errorMessage: String?
    private let service: any LoginItemService

    init(service: any LoginItemService) {
        self.service = service
    }

    func refresh() {
        let current = service.status
        if current != status {
            status = current
            errorMessage = nil
        }
    }

    func setEnabled(_ enabled: Bool) {
        refresh()
        if matchesRequest(enabled) { return }
        let failure: String
        do {
            if enabled { try service.register() }
            else { try service.unregister() }
            failure = "系统尚未确认更改，请重新检查。"
        } catch {
            failure = enabled ? "无法开启登录启动。" : "无法关闭登录启动。"
        }
        refresh()
        errorMessage = matchesRequest(enabled) ? nil : failure
    }

    private func matchesRequest(_ enabled: Bool) -> Bool {
        enabled ? (status == .enabled || status == .requiresApproval) : status == .notRegistered
    }
}
