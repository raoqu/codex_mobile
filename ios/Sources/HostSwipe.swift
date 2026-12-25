import SwiftUI

// Install on the enclosing controller so the tab pager, lists and their headers
// all receive the same gesture. A presented sheet has its own view hierarchy.
struct HostSwipe: UIViewControllerRepresentable {
  let action: () -> Void

  func makeUIViewController(context: Context) -> Controller { Controller() }

  func updateUIViewController(_ controller: Controller, context: Context) {
    controller.action = action
  }

  final class Controller: UIViewController, UIGestureRecognizerDelegate {
    var action: (() -> Void)?
    private lazy var swipe = TwoFingerLeft(target: self, action: #selector(recognized))

    override func loadView() {
      view = UIView()
      view.isUserInteractionEnabled = false
    }

    override func didMove(toParent parent: UIViewController?) {
      super.didMove(toParent: parent)
      guard swipe.view !== parent?.view else { return }
      swipe.view?.removeGestureRecognizer(swipe)
      swipe.delegate = self
      parent?.view.addGestureRecognizer(swipe)
    }

    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
      return touch.type == .direct && view.window != nil
        && view.bounds.contains(touch.location(in: view))
    }

    func gestureRecognizer(
      _ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer
    ) -> Bool {
      return other is UIPanGestureRecognizer
    }

    @objc private func recognized() { action?() }
  }
}

private final class TwoFingerLeft: UIGestureRecognizer {
  private var starts: [UITouch: CGPoint] = [:]

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    super.touchesBegan(touches, with: event)
    for touch in touches { starts[touch] = touch.location(in: view) }
    if starts.count > 2 { state = .failed }
  }

  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
    super.touchesMoved(touches, with: event)
    // Release a single-finger drag before the system pager starts scrolling.
    var ready = starts.count == 2
    for (touch, start) in starts {
      let point = touch.location(in: view)
      let left = start.x - point.x
      let vertical = abs(point.y - start.y)
      if (starts.count == 1 && max(abs(left), vertical) > 8)
        || left < -10 || (vertical > 12 && vertical > left)
      {
        state = .failed
        return
      }
      if left < 48 || left < 1.5 * vertical { ready = false }
    }
    if ready { state = .recognized }
  }

  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
    super.touchesEnded(touches, with: event)
    state = .failed
  }

  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
    super.touchesCancelled(touches, with: event)
    state = .failed
  }

  override func canBePrevented(by other: UIGestureRecognizer) -> Bool {
    // SwiftUI can claim the first contact before a slightly staggered second
    // finger lands. Keep observing until movement decides the gesture.
    return starts.isEmpty && super.canBePrevented(by: other)
  }

  override func reset() {
    super.reset()
    starts.removeAll()
  }
}
