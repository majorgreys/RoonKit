import Foundation
@testable import RoonKit

actor InMemoryPairingPersistence: PairingPersistence {
    private var coreId: String?
    func loadCoreId() async -> String? { coreId }
    func storeCoreId(_ id: String) async { coreId = id }
    func clear() async { coreId = nil }
}
