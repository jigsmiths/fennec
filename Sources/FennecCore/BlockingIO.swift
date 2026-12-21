import Foundation

/// File-system calls can hang, and a few stuck in Swift's one-thread-per-core task pool would stall the app.
public enum BlockingIO {
    private static let queue = DispatchQueue(
        label: "dev.bvdwalt.fennec.blocking-io", qos: .userInitiated, attributes: .concurrent)

    public static func run<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result { try work() })
            }
        }
    }
}
