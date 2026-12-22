import Foundation
import ImageIO

@main
struct HK365PhoneE2E {
    struct Settings: Decodable {
        let port: Int
        let password: String
    }

    enum Failure: Error {
        case catalog, response, malformed, camera, timeout
    }

    final class Reader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        let trust: CameraRemoteTrust
        let count: Int
        let continuation: CheckedContinuation<Int, Error>
        var finished = false
        var buffer = Data()
        var frames = 0

        init(fingerprint: String, count: Int, continuation: CheckedContinuation<Int, Error>) {
            trust = CameraRemoteTrust(fingerprint: fingerprint)
            self.count = count
            self.continuation = continuation
        }

        func finish(_ session: URLSession, _ result: Result<Int, Error>) {
            guard !finished else { return }
            finished = true
            session.invalidateAndCancel()
            continuation.resume(with: result)
        }

        func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            trust.urlSession(session, didReceive: challenge, completionHandler: completionHandler)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            guard (response as? HTTPURLResponse)?.statusCode == 200, response.mimeType == "application/x-wirecamera-stream" else {
                completionHandler(.cancel)
                finish(session,.failure(Failure.response))
                return
            }
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive bytes: Data) {
            guard !finished else { return }
            buffer.append(bytes)
            while buffer.count >= 5 {
                let kind = buffer[buffer.startIndex]
                let size = buffer.dropFirst().prefix(4).reduce(0) { $0 * 256 + Int($1) }
                guard size <= 2097152 else { finish(session,.failure(Failure.malformed)); return }
                guard buffer.count >= 5 + size else { return }
                let data = Data(buffer.dropFirst(5).prefix(size))
                buffer.removeFirst(5 + size)
                if kind == 0 && size == 0 { continue }
                if kind == 3 { finish(session,.failure(Failure.camera)); return }
                guard kind == 1, data.starts(with: [255,216,255]), data.suffix(2) == Data([255,217]),
                      let source = CGImageSourceCreateWithData(data as CFData, nil),
                      CGImageSourceGetStatus(source) == .statusComplete,
                      let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately:true] as CFDictionary),
                      image.width == 640, image.height == 480 else { finish(session,.failure(Failure.malformed)); return }
                frames += 1
                if frames == count { finish(session,.success(frames)); return }
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            finish(session,.failure(error ?? Failure.timeout))
        }
    }

    static func subscribe(_ client: CameraRemoteClient, _ id: String, count: Int) async throws -> Int {
        let request = try client.request("/v1/live", query: [URLQueryItem(name: "sourceID", value: id)])
        return try await withCheckedThrowingContinuation { continuation in
            let reader = Reader(fingerprint: client.credentials.fingerprint, count: count, continuation: continuation)
            let config = URLSessionConfiguration.ephemeral
            config.urlCache = nil
            config.timeoutIntervalForRequest = 15
            config.timeoutIntervalForResource = 55
            let queue = OperationQueue()
            queue.maxConcurrentOperationCount = 1
            let session = URLSession(configuration: config, delegate: reader, delegateQueue: queue)
            session.dataTask(with: request).resume()
        }
    }

    static func main() async {
        let args = CommandLine.arguments
        let file = URL(fileURLWithPath: args[1])
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/WireCamera")
        var result: [String: Any] = ["passed":false, "catalogOnly":args.contains("--catalog")]
        do {
            let settings = try JSONDecoder().decode(Settings.self, from: Data(contentsOf: folder.appendingPathComponent("remote/settings.json")))
            let client = try await CameraRemoteClient.pair(host: "127.0.0.1", port: settings.port, password: settings.password)
            defer { client.close() }
            result["paired"] = true
            let cameras: [CameraRemoteDevice] = try await client.fetch("/v1/cameras")
            let devices = cameras.filter { $0.id.hasPrefix("x8:") }
            result["x8Count"] = devices.count
            guard let device = devices.first(where: { $0.online }), !device.recording,
                  Set(devices.map(\.id)).count == devices.count, devices.allSatisfy({ !$0.id.contains("HK-IOT") && $0.name.hasPrefix("X8") && !$0.name.contains("HK-IOT") && !$0.name.contains(".") }) else { throw Failure.catalog }
            let trust = CameraRemoteTrust(fingerprint: client.credentials.fingerprint)
            let session = URLSession(configuration: .ephemeral, delegate: trust, delegateQueue: nil)
            defer { session.invalidateAndCancel() }
            for path in ["/v1/cameras", "/v1/live"] {
                var request = try client.request(path, query: [URLQueryItem(name: "sourceID", value: device.id)])
                request.setValue(nil, forHTTPHeaderField: "Authorization")
                let (_, response) = try await session.data(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 401 else { throw Failure.response }
            }
            result["anonymousRejected"] = true
            if !args.contains("--catalog") {
                async let first = subscribe(client, device.id, count: 15)
                async let second = subscribe(client, device.id, count: 45)
                let counts = try await [first, second]
                result["decodedFrames"] = counts
                let after: [CameraRemoteDevice] = try await client.fetch("/v1/cameras")
                guard after.contains(where: { $0.id == device.id && !$0.recording }),
                      cameras.filter(\.recording).allSatisfy({ old in after.contains { $0.id == old.id && $0.recording } }) else { throw Failure.catalog }
                result["recordingUnchanged"] = true
            }
            result["passed"] = true
        } catch let error as Failure {
            result["failure"] = String(describing: error)
        } catch {
            result["failureCode"] = (error as NSError).code
        }
        let data = try! JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted,.sortedKeys])
        try! data.write(to: file, options: .atomic)
        print(String(decoding: data, as: UTF8.self))
        exit(result["passed"] as? Bool == true ? 0 : 1)
    }
}
