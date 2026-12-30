import UIKit

// Waiting for a remote job has no measurable local progress. Use the silent
// handoff only. iOS may end it at any time, without changing any Mac job.
@MainActor
final class ResultReception {
  private var grace = UIBackgroundTaskIdentifier.invalid
  private var stop: (() -> Void)?
  private var busy = false
  var delivering = false
  var caching = false
  var receiving: Bool { stop != nil }

  func submitted() { busy = true }

  func update(_ chats: [Chat]) {
    busy = chats.contains { $0.active || $0.waiting > 0 }
    settle()
  }

  func settle() {
    if !busy && !delivering && !caching { finish() }
  }

  func background(onStop: @escaping () -> Void) {
    guard BackgroundReception.shared.available || CompletionAlerts.shared.allowed,
      busy || delivering || caching
    else {
      onStop()
      return
    }
    stop = onStop
    guard grace == .invalid else { return }
    grace = UIApplication.shared.beginBackgroundTask(withName: "接收任务结果") { [weak self] in
      self?.finish()
    }
    if grace == .invalid { finish() }
  }

  func foreground() {
    stop = nil
    endGrace()
  }

  private func endGrace() {
    if grace != .invalid {
      UIApplication.shared.endBackgroundTask(grace)
      grace = .invalid
    }
  }

  func finish() {
    busy = false
    let onStop = stop
    stop = nil
    onStop?()
    endGrace()
  }
}
