import Foundation

enum Screenshot {
    enum CaptureError: Error {
        case processFailed
    }

    /// Shells out to `screencapture -x` (silent, no camera-shutter sound) to
    /// grab the whole display — the same pixels the user sees, chrome included
    /// only if the caller didn't hide it first.
    static func captureFullScreen(completion: @escaping (Result<URL, Error>) -> Void) {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let filename = "whiteboard-\(formatter.string(from: Date())).png"
        let destination = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Desktop")
            .appendingPathComponent(filename)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-x", destination.path]
        process.terminationHandler = { proc in
            let ok = proc.terminationStatus == 0 && FileManager.default.fileExists(atPath: destination.path)
            completion(ok ? .success(destination) : .failure(CaptureError.processFailed))
        }

        do {
            try process.run()
        } catch {
            completion(.failure(error))
        }
    }
}
