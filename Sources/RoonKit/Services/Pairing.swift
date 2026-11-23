import Foundation

public struct ExtensionInfo: Sendable, Equatable {
    public let displayName: String       // shown in Roon's Extensions list, e.g. "my-extension"
    public let displayVersion: String    // "0.1.0"
    public let publisher: String         // e.g. "Example Publisher"
    public let email: String             // contact email
    public let website: String?
    public let extensionId: String       // reverse-DNS, e.g. "com.example.my-extension"
    /// Roon service names this extension needs in order to function
    /// (e.g. `"com.roonlabs.transport:2"`). Roon refuses requests against
    /// services not declared here with `COMPLETE Unauthorized`.
    public let requiredServices: [String]
    public let optionalServices: [String]
    public let providedServices: [String]

    public init(
        displayName: String,
        displayVersion: String,
        publisher: String,
        email: String,
        website: String?,
        extensionId: String,
        requiredServices: [String] = [],
        optionalServices: [String] = [],
        providedServices: [String] = []
    ) {
        self.displayName = displayName
        self.displayVersion = displayVersion
        self.publisher = publisher
        self.email = email
        self.website = website
        self.extensionId = extensionId
        self.requiredServices = requiredServices
        self.optionalServices = optionalServices
        self.providedServices = providedServices
    }
}

public protocol PairingPersistence: Sendable {
    func loadCoreId() async -> String?
    func storeCoreId(_ id: String) async
    func clear() async
}

public struct PairedCore: Sendable, Equatable {
    public let coreId: String
    public let displayName: String

    public init(coreId: String, displayName: String) {
        self.coreId = coreId
        self.displayName = displayName
    }
}

public actor PairingService {
    private let transport: MOOTransport
    private let info: ExtensionInfo
    private let persistence: any PairingPersistence

    public init(transport: MOOTransport, info: ExtensionInfo, persistence: any PairingPersistence) {
        self.transport = transport
        self.info = info
        self.persistence = persistence
    }

    public func pair() async throws -> PairedCore {
        _ = try await transport.request(path: "\(RoonService.registry)/info", body: Data("{}".utf8))

        var registerPayload: [String: Any] = [
            "extension_id": info.extensionId,
            "display_name": info.displayName,
            "display_version": info.displayVersion,
            "publisher": info.publisher,
            "email": info.email,
            "required_services": info.requiredServices,
            "optional_services": info.optionalServices,
            "provided_services": info.providedServices,
        ]
        if let website = info.website { registerPayload["website"] = website }
        if let saved = await persistence.loadCoreId() {
            registerPayload["token"] = saved
        }
        let body = try JSONSerialization.data(withJSONObject: registerPayload)
        // No timeout: on first run Roon replies only after the user clicks
        // Enable under Settings -> Extensions, which can take minutes.
        // A closed socket or a cancelled caller still ends the wait.
        let regBody = try await transport.request(
            path: "\(RoonService.registry)/register",
            body: body,
            successStatuses: ["Success", "Registered"],
            timeout: nil
        )
        let reg = try RoonJSON.decoder.decode(RegisterResponse.self, from: regBody)
        // Persist Roon's `token` (not core_id) so re-register skips the user-approval round-trip.
        // The protocol method is named `storeCoreId` for legacy reasons; rename pending.
        if let token = reg.token, !token.isEmpty {
            await persistence.storeCoreId(token)
        }
        return PairedCore(coreId: reg.coreId, displayName: reg.displayName)
    }

    private struct RegisterResponse: Decodable {
        let coreId: String
        let displayName: String
        let token: String?
    }
}
