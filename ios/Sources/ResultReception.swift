import BackgroundTasks
import OSLog
import UIKit

// Keep one user-visible receive operation for the chats submitted from this
// device. Ending it only closes the phone's subscription, never the Mac job.
@MainActor
final class ResultReception {
  private let identifier = (Bundle.main.bundleIdentifier ?? "") + ".results.receive"
  private var registered = false
  private var pending: UUID?
  private var task: BGTask?
  private var grace = UIBackgroundTaskIdentifier.invalid
  private var remaining = Set<String>()
  private var total = 0
  private var stop: (() -> Void)?
  private var deliveries = 0

  var caching = false

  func settle() {
    if deliveries == 0 && remaining.isEmpty && !caching { finish(success: true) }
  }

  var receiving: Bool { stop != nil }

  func sent(chat: String) {
    // Continued processing presents system progress. Silent-only reception
    // uses the background handoff and scheduled refresh below.
    guard !chat.isEmpty, CompletionAlerts.shared.allowed,
      UIApplication.shared.applicationState == .active,
      remaining.insert(chat).inserted
    else { return }
    total += 1
    guard #available(iOS 26.0, *) else { return }
    if pending != nil || task != nil {
      updateProgress()
      return
    }
    if !registered {
      registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main)
      {
        [weak self] task in
        MainActor.assumeIsolated {
          guard let self, self.pending != nil, !self.remaining.isEmpty,
            let operation = task as? BGContinuedProcessingTask
          else {
            task.setTaskCompleted(success: false)
            return
          }
          self.pending = nil
          self.task = operation
          operation.expirationHandler = { [weak self, weak operation] in
            Task { @MainActor in
              guard let self, let operation, self.task === operation else { return }
              self.finish(success: false)
            }
          }
          self.updateProgress()
          self.endGrace()
        }
      }
    }
    guard registered else { return }
    let submission = UUID()
    pending = submission
    let request = BGContinuedProcessingTaskRequest(
      identifier: identifier, title: "正在接收任务结果", subtitle: "已发送到 Mac")
    request.strategy = .fail
    Task {
      guard pending == submission else { return }
      do {
        if #available(iOS 27.0, *) {
          try await BGTaskScheduler.shared.submitTaskRequest(request)
        } else {
          try BGTaskScheduler.shared.submit(request)
        }
      } catch {
        guard pending == submission else { return }
        pending = nil
        Logger().info(
          "Continued reception unavailable (code \((error as NSError).code)), using UIKit")
      }
    }
  }

  @available(iOS 26.0, *)
  private func updateProgress() {
    guard let operation = task as? BGContinuedProcessingTask else { return }
    // Each chat has two measurable steps: accepted by the Mac, then settled.
    operation.progress.totalUnitCount = Int64(total * 2)
    operation.progress.completedUnitCount = Int64(total * 2 - remaining.count)
    operation.updateTitle("正在接收任务结果", subtitle: "已接收 \(total - remaining.count) / \(total) 个会话")
  }

  func update(_ chats: [Chat], results: [Chat], pin: String) {
    let active = Set(chats.lazy.filter { $0.active || $0.waiting > 0 }.map(\.id))
    if !remaining.isSubset(of: active) {
      remaining.formIntersection(active)
      if #available(iOS 26.0, *) { updateProgress() }
    }
    if !results.isEmpty {
      deliveries += 1
      Task {
        for result in results { await CompletionAlerts.shared.send(result, pin: pin) }
        deliveries -= 1
        settle()
      }
    } else {
      settle()
    }
  }

  func background(_ chats: [Chat], onStop: @escaping () -> Void) {
    guard BackgroundReception.shared.available || CompletionAlerts.shared.allowed else {
      finish(success: false)
      onStop()
      return
    }
    if remaining.isEmpty {
      remaining = Set(chats.lazy.filter { $0.active || $0.waiting > 0 }.map(\.id))
      total = remaining.count
    }
    guard !remaining.isEmpty || deliveries > 0 || caching else {
      onStop()
      return
    }
    stop = onStop
    guard task == nil, grace == .invalid else { return }
    grace = UIApplication.shared.beginBackgroundTask(withName: "接收任务结果") { [weak self] in
      self?.finish(success: false)
    }
    if grace == .invalid { finish(success: false) }
  }

  func foreground() {
    stop = nil
    // A short handoff may also have included desktop-only chats. Do not
    // carry those into a future user-initiated receive operation.
    if grace != .invalid && pending == nil && task == nil {
      remaining.removeAll()
      total = 0
    }
    endGrace()
  }

  private func endGrace() {
    if grace != .invalid {
      UIApplication.shared.endBackgroundTask(grace)
      grace = .invalid
    }
  }

  func finish(success: Bool) {
    if pending != nil {
      pending = nil
      BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
    }
    task?.setTaskCompleted(success: success)
    task = nil
    remaining.removeAll()
    total = 0
    stop?()
    stop = nil
    endGrace()
  }
}
