import Foundation
import RefbinCore
import UserNotifications

// App-side implementations of the RefbinCore service protocols. In Phase 5 the plugin
// engines and the local HTTP API receive `AppModel` as their `RefbinHostService`.

extension AppModel: RefbinHostService, SelectionService {
    var currentLibrary: LibrarySession? { session }
    var selection: any SelectionService { self }
    var notifications: any HostNotificationService { notificationService }
    var commandService: any CommandService { commandRegistry }

    func select(_ ids: Set<AssetID>) {
        selectedAssetIDs = ids
    }
}

final class LocalNotificationService: HostNotificationService {
    func post(title: String, body: String?) {
        let content = UNMutableNotificationContent()
        content.title = title
        if let body { content.body = body }
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}

@MainActor
final class CommandRegistry: CommandService {
    private(set) var commands: [HostCommand] = []

    func register(_ command: HostCommand) {
        commands.removeAll { $0.id == command.id }
        commands.append(command)
    }

    func run(_ id: String) async {
        await commands.first { $0.id == id }?.perform()
    }
}
