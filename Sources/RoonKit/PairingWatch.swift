import Foundation

/// Follows a client's connection states during a one-shot connect, for
/// short-lived consumers (the CLI) that have no UI to show "approve in Roon".
public enum PairingWatch {

    /// Reads `states` until `.connected`, calling `onAwaitingPairing` once, the
    /// first time `.awaitingPairing` appears (Roon is waiting for the user to
    /// click Enable). Returns the paired Core, or nil if the stream ends or the
    /// calling task is cancelled first.
    ///
    /// `RoonClient.connectionState` is a single-consumer stream: run this as the
    /// only reader, started before `connect()`.
    public static func firstPairedCore(
        in states: AsyncStream<RoonClient.ConnectionState>,
        onAwaitingPairing: @Sendable () -> Void
    ) async -> PairedCore? {
        var hinted = false
        for await state in states {
            switch state {
            case .awaitingPairing where !hinted:
                hinted = true
                onAwaitingPairing()
            case .connected(let core):
                return core
            default:
                continue
            }
        }
        return nil
    }

    /// One-line instruction for enabling the extension named `extensionName`.
    public static func hint(extensionName: String) -> String {
        "Waiting for approval in Roon: open Settings → Extensions and click Enable next to \"\(extensionName)\"."
    }
}
