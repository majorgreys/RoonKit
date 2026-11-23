import os

/// Unified-logging subsystem for RoonKit's `os.Logger`s. Defaults to
/// `"RoonKit"`; a host app sets its own subsystem once at startup, before
/// creating any RoonKit object, so its log predicate picks RoonKit up too.
/// Loggers are built on each use, so the assignment applies everywhere.
public enum RoonKitLog {
    nonisolated(unsafe) public static var subsystem = "RoonKit"

    static func logger(_ category: String) -> Logger {
        Logger(subsystem: subsystem, category: category)
    }
}
