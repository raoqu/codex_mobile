import Foundation

// Each operation owns its counters. A cancelled thumbnail or an earlier retry
// cannot publish into the next request. Sample only while its bar is visible.
final class FileProgress: Sendable {
  @MainActor weak var task: URLSessionTask?
  enum Kind: Equatable {
    case reading(Int, Int)
    case upload, download, waiting
  }
  let title: String
  let kind: Kind
  let units: Progress

  init(_ title: String, _ kind: Kind = .waiting, total: Int = -1) {
    self.title = title
    self.kind = kind
    units = Progress.discreteProgress(totalUnitCount: Int64(total))
  }

  @MainActor private var counts: (Int64, Int64) {
    if let task {
      switch kind {
      case .upload:
        return (task.countOfBytesSent, max(units.totalUnitCount, task.countOfBytesExpectedToSend))
      case .download: return (task.countOfBytesReceived, task.countOfBytesExpectedToReceive)
      default: break
      }
    }
    return (units.completedUnitCount, units.totalUnitCount)
  }

  func fraction(_ done: Int64, _ total: Int64) -> Double? {
    if case .reading(let index, let count) = kind {
      let current = min(1, max(0, units.fractionCompleted))
      guard index > 0 || current > 0 else { return nil }
      return (Double(index) + current) / Double(count)
    }
    return total > 0 ? min(1, max(0, Double(done) / Double(total))) : nil
  }

}

#if os(iOS)
  import SwiftUI

  extension FileProgress {
    struct Bar: View {
      let step: FileProgress
      var compact = false

      var body: some View {
        TimelineView(.periodic(from: .now, by: 0.12)) { _ in
          let (done, total) = step.counts
          let fraction = step.fraction(done, total)
          let percent = fraction.map { "\(Int($0 * 100))%" }
          let title = step.kind == .upload && fraction == 1 ? "等待 Mac 确认" : step.title
          VStack(spacing: 5) {
            if !compact {
              HStack(spacing: 6) {
                Text(title).lineLimit(1)
                Spacer(minLength: 0)
                if case .reading(let index, let count) = step.kind {
                  Text("\(index + 1)/\(count) 项")
                } else if done > 0 || total > 0 {
                  Text(total > 0 ? "\(size(done)) / \(size(total))" : size(done))
                }
                if let percent { Text(percent).fontWeight(.medium).foregroundStyle(Color.iris) }
              }.font(.caption).foregroundStyle(.secondary).minimumScaleFactor(0.8)
            }
            ProgressView(value: fraction).progressViewStyle(.linear).tint(Color.iris)
            if compact, let percent { Text(percent).font(.caption2) }
          }
          .monospacedDigit()
          .accessibilityElement(children: .combine)
          .accessibilityIdentifier("file-progress")
        }
      }

      private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
      }
    }
  }
#endif
