import CryptoKit
import Foundation
import Network

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) { completionHandler(nil) }
}

// URLSession still speaks HTTPS to the pinned Mac inside the tunnel. Only
// opaque TLS records cross this loopback socket and the outer WebSocket.
@MainActor
final class Tunnel {
  let route: String
  private let listener: NWListener
  private let session: URLSession
  private let request: URLRequest
  private var connections: [ObjectIdentifier: NWConnection] = [:]
  private(set) var local: String?

  init(route: String, token: String) throws {
    guard let url = URL(string: route), Pair.validRelay(route), url.scheme == "wss" else {
      throw Failure("中继地址无效")
    }
    self.route = route
    let key = SymmetricKey(data: Data(token.utf8))
    let proof = HMAC<SHA256>.authenticationCode(
      for: Data(("codex-mobile-relay/v1 " + route).utf8), using: key)
    var r = URLRequest(url: url, timeoutInterval: 12)
    r.setValue(
      "Bearer " + proof.map { String(format: "%02x", $0) }.joined(),
      forHTTPHeaderField: "Authorization")
    request = r
    let params = NWParameters.tcp
    params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    listener = try NWListener(using: params)
    let config = URLSessionConfiguration.ephemeral
    config.urlCache = nil
    config.httpCookieStorage = nil
    session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
  }

  private var waiter: CheckedContinuation<String, Error>?

  func start() async throws -> String {
    listener.newConnectionHandler = { [weak self] conn in
      MainActor.assumeIsolated {
        guard let self, self.local != nil, self.connections.count < 12 else {
          conn.cancel()
          return
        }
        self.bridge(conn)
      }
    }
    return try await withCheckedThrowingContinuation { continuation in
      waiter = continuation
      listener.stateUpdateHandler = { [weak self] state in
        MainActor.assumeIsolated {
          guard let self, let continuation = self.waiter else { return }
          switch state {
          case .ready:
            self.waiter = nil
            guard let port = self.listener.port else {
              continuation.resume(throwing: Failure("无法启动本地连接"))
              return
            }
            let address = "https://127.0.0.1:\(port.rawValue)"
            self.local = address
            continuation.resume(returning: address)
          case .failed(let error):
            self.waiter = nil
            continuation.resume(throwing: error)
          case .cancelled:
            self.waiter = nil
            continuation.resume(throwing: CancellationError())
          default: break
          }
        }
      }
      listener.start(queue: .main)
    }
  }

  private func bridge(_ conn: NWConnection) {
    let id = ObjectIdentifier(conn)
    connections[id] = conn
    let socket = session.webSocketTask(with: request)
    socket.maximumMessageSize = 128 * 1024
    socket.resume()
    conn.start(queue: .main)
    let upload = Task {
      defer { socket.cancel(with: .goingAway, reason: nil) }
      while !Task.isCancelled {
        let chunk: Data = try await withCheckedThrowingContinuation { resume in
          conn.receive(minimumIncompleteLength: 1, maximumLength: 32 * 1024) { bytes, _, _, error in
            if let error {
              resume.resume(throwing: error)
            } else {
              resume.resume(returning: bytes ?? Data())
            }
          }
        }
        if chunk.isEmpty { return }
        try await socket.send(.data(chunk))
      }
    }
    Task {
      defer {
        upload.cancel()
        conn.cancel()
        socket.cancel()
        connections.removeValue(forKey: id)
      }
      do {
        while case .data(let bytes) = try await socket.receive() {
          try await withCheckedThrowingContinuation { (resume: CheckedContinuation<Void, Error>) in
            conn.send(
              content: bytes,
              completion: .contentProcessed { error in
                if let error { resume.resume(throwing: error) } else { resume.resume() }
              })
          }
        }
      } catch { return }
    }
  }

  func stop() {
    waiter?.resume(throwing: CancellationError())
    waiter = nil
    local = nil
    listener.cancel()
    session.invalidateAndCancel()
    for conn in connections.values { conn.cancel() }
    connections.removeAll()
  }
}
