import CoreGraphics
import Foundation

// Image coordinates are oriented source pixels. Scroll view coordinates are points.
struct PhotoLayout {
  let pixels: CGSize
  let screen: CGSize
  let initial: CGFloat
  let alternate: CGFloat
  let maximum: CGFloat
  var minimum: CGFloat { min(initial, alternate) }

  init(pixels: CGSize, screen: CGSize, displayScale: CGFloat) {
    self.pixels = pixels
    self.screen = screen
    let width = screen.width / pixels.width
    let height = screen.height / pixels.height
    let native = 1 / displayScale
    initial = native <= min(width, height) ? native : width
    // Matching aspect ratios would otherwise make the double tap a no-op.
    alternate = abs(height - initial) < initial * 0.01 ? initial * 2 : height
    maximum = max(width * 4, alternate * 2, native * 2)
  }

  func zoomRect(at point: CGPoint, zoom: CGFloat) -> CGRect {
    let target = abs(zoom - initial) < initial * 0.01 ? alternate : initial
    let w = screen.width / target
    let h = screen.height / target
    return CGRect(
      x: max(0, min(point.x - w / 2, pixels.width - w)),
      y: max(0, min(point.y - h / 2, pixels.height - h)), width: w, height: h)
  }

  func overflows(at zoom: CGFloat) -> Bool {
    pixels.height * zoom > screen.height + 0.5 || pixels.width * zoom > screen.width + 0.5
  }

  func shouldDismiss(distance: CGFloat, velocity: CGFloat) -> Bool {
    guard distance > 12, velocity > -120 else { return false }
    return distance > min(160, screen.height * 0.18) || velocity > 850
  }
}

// UIScrollView reports a negative vertical offset when the finger pulls the top
// edge down. Keep its native scrolling physics but show only a small elastic gap.
struct PhotoTopPull {
  let distance: CGFloat

  init(offsetY: CGFloat) {
    distance = max(0, -offsetY)
  }

  var visibleGap: CGFloat { 24 * distance / (24 + distance) }

  func shouldDismiss(fingerVelocity: CGPoint) -> Bool {
    distance > 6 && fingerVelocity.y > 850 && fingerVelocity.y > abs(fingerVelocity.x)
  }
}

#if os(iOS)
  import ImageIO
  import SwiftUI

  struct PhotoBitmap {
    let image: UIImage
    let pixels: CGSize
    let animated: Bool

    init(source: CGImageSource, pixelBudget: CGFloat) throws {
      guard let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
        let width = info[kCGImagePropertyPixelWidth] as? Int,
        let height = info[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0
      else { throw Failure("无法读取图片") }
      let rotated = (info[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
      pixels = rotated ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
      let ratio = min(1, sqrt(pixelBudget / (pixels.width * pixels.height)))
      let limit = min(32768, max(pixels.width, pixels.height) * ratio)
      image = try DraftFile.thumbnail(source, limit: max(1, Int(limit)))
      animated = CGImageSourceGetCount(source) > 1 && image.size == pixels
    }
  }

  struct PhotoCanvas: UIViewRepresentable {
    let bitmap: PhotoBitmap
    var url: URL?
    var actions: (() -> Void)?
    var dragging: (Bool) -> Void = { _ in }
    let close: () -> Void

    func makeUIView(context: Context) -> Canvas {
      Canvas(self)
    }

    func updateUIView(_ view: Canvas, context: Context) {
      view.owner = self
    }

    final class Canvas: UIView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
      var owner: PhotoCanvas
      private let scroll = UIScrollView()
      private let photo = UIImageView()
      private var layout: PhotoLayout?
      private var anchor = CGPoint.zero
      private var singleFingerPan = false

      init(_ owner: PhotoCanvas) {
        self.owner = owner
        super.init(frame: .zero)
        backgroundColor = .black
        scroll.delegate = self
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.panGestureRecognizer.addTarget(self, action: #selector(scrollPan))
        addSubview(scroll)
        photo.image = owner.bitmap.image
        photo.isAccessibilityElement = true
        photo.accessibilityIdentifier = "preview-image"
        photo.accessibilityLabel = owner.url?.lastPathComponent ?? "图片"
        scroll.addSubview(photo)
        if owner.bitmap.animated, let url = owner.url {
          CGAnimateImageAtURLWithBlock(url as CFURL, nil) { [weak photo] _, image, stop in
            guard let photo else {
              stop.pointee = true
              return
            }
            photo.image = UIImage(cgImage: image)
          }
        }

        let double = UITapGestureRecognizer(target: self, action: #selector(zoom))
        double.numberOfTapsRequired = 2
        let single = UITapGestureRecognizer(target: self, action: #selector(close))
        single.require(toFail: double)
        addGestureRecognizer(double)
        addGestureRecognizer(single)
        if owner.actions != nil {
          let press = UILongPressGestureRecognizer(target: self, action: #selector(showActions))
          press.minimumPressDuration = 0.45
          addGestureRecognizer(press)
        }
        let drag = UIPanGestureRecognizer(target: self, action: #selector(pull))
        drag.maximumNumberOfTouches = 1
        // Touches land on the nested scroll view. Decide ownership before its pan begins.
        drag.delegate = self
        scroll.panGestureRecognizer.require(toFail: drag)
        addGestureRecognizer(drag)
      }

      required init?(coder: NSCoder) { nil }

      override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != layout?.screen, bounds.width > 0, bounds.height > 0 else { return }
        let pixels = owner.bitmap.pixels
        let next = PhotoLayout(
          pixels: pixels, screen: bounds.size, displayScale: traitCollection.displayScale)
        layout = next
        scroll.frame = bounds
        scroll.minimumZoomScale = min(1, next.minimum)
        scroll.maximumZoomScale = max(1, next.maximum)
        scroll.zoomScale = 1
        photo.frame = CGRect(origin: .zero, size: pixels)
        scroll.contentSize = pixels
        scroll.zoomScale = next.initial
        scroll.minimumZoomScale = next.minimum
        scroll.maximumZoomScale = next.maximum
        scroll.contentOffset = .zero
        scrollViewDidZoom(scroll)
      }

      func viewForZooming(in scrollView: UIScrollView) -> UIView? { photo }

      private var oversized: Bool { layout?.overflows(at: scroll.zoomScale) == true }

      func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
        singleFingerPan = false
      }

      func scrollViewDidZoom(_ scrollView: UIScrollView) {
        // A wide photo fitted to the screen height also needs vertical input.
        scrollView.alwaysBounceVertical = oversized
        photo.center = CGPoint(
          x: max(scrollView.contentSize.width, scrollView.bounds.width) / 2,
          y: max(scrollView.contentSize.height, scrollView.bounds.height) / 2)
      }

      func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard oversized, !scrollView.isZooming else { return }
        let pull = PhotoTopPull(offsetY: scrollView.contentOffset.y)
        let middle = max(scrollView.contentSize.height, scrollView.bounds.height) / 2
        photo.center.y = middle - (pull.distance - pull.visibleGap)
      }

      // Observe the same pan that scrolls the photo. A pull can cross the top
      // mid-gesture, but momentum after the finger lifts must never dismiss.
      @objc private func scrollPan(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began:
          singleFingerPan = pan.numberOfTouches == 1 && !scroll.isZooming
        case .changed:
          if pan.numberOfTouches > 1 { singleFingerPan = false }
        case .ended:
          defer { singleFingerPan = false }
          guard oversized, singleFingerPan, !scroll.isZooming, !scroll.isZoomBouncing else {
            return
          }
          let pull = PhotoTopPull(offsetY: scroll.contentOffset.y)
          let velocity = pan.velocity(in: self)
          if pull.shouldDismiss(fingerVelocity: velocity) {
            owner.dragging(true)
            finishPull(speed: velocity.y)
          }
        default:
          singleFingerPan = false
        }
      }

      @objc private func zoom(_ tap: UITapGestureRecognizer) {
        guard let layout else { return }
        let rect = layout.zoomRect(at: tap.location(in: photo), zoom: scroll.zoomScale)
        scroll.zoom(to: rect, animated: !UIAccessibility.isReduceMotionEnabled)
      }

      @objc private func close() { owner.close() }

      override func accessibilityPerformEscape() -> Bool {
        close()
        return true
      }

      @objc private func showActions(_ press: UILongPressGestureRecognizer) {
        if press.state == .began { owner.actions?() }
      }

      override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard gesture.view === self, let drag = gesture as? UIPanGestureRecognizer else {
          return super.gestureRecognizerShouldBegin(gesture)
        }
        guard layout != nil, !oversized, !scroll.isZooming else { return false }
        let velocity = drag.velocity(in: self)
        return velocity.y > abs(velocity.x)
      }

      @objc private func pull(_ drag: UIPanGestureRecognizer) {
        guard let layout else { return }
        let delta = drag.translation(in: self)
        let distance = max(0, delta.y)
        switch drag.state {
        case .began:
          anchor = drag.location(in: self)
          owner.dragging(true)
        case .changed:
          let progress = min(1, distance / (bounds.height * 0.5))
          let shrink = UIAccessibility.isReduceMotionEnabled ? 0 : 0.36 * progress
          scroll.transform = CGAffineTransform(
            translationX: delta.x + (anchor.x - bounds.midX) * shrink,
            y: distance + (anchor.y - bounds.midY) * shrink
          ).scaledBy(x: 1 - shrink, y: 1 - shrink)
          backgroundColor = UIColor.black.withAlphaComponent(1 - progress * 0.9)
        case .ended, .cancelled, .failed:
          let speed = drag.velocity(in: self).y
          if drag.state == .ended && layout.shouldDismiss(distance: distance, velocity: speed) {
            finishPull(speed: speed)
          } else {
            UIView.animate(
              withDuration: 0.32, delay: 0, usingSpringWithDamping: 0.86,
              initialSpringVelocity: 0, options: [.beginFromCurrentState]
            ) {
              self.scroll.transform = .identity
              self.backgroundColor = .black
            }
            owner.dragging(false)
          }
        default: break
        }
      }

      private func finishPull(speed: CGFloat) {
        isUserInteractionEnabled = false
        UIView.animate(withDuration: 0.16, delay: 0, options: .curveEaseOut) {
          self.alpha = 0
          if !UIAccessibility.isReduceMotionEnabled {
            self.scroll.transform.ty += min(220, max(60, speed * 0.12))
          }
        } completion: { _ in
          self.close()
        }
      }
    }
  }

  struct DraftImagePreview: View {
    let draft: DraftFile
    @Environment(\.dismiss) private var dismiss
    @State private var failure: String?
    #if SHARE_EXTENSION
      @State private var bitmap: PhotoBitmap?
    #else
      @State private var file: ReceivedFile?
    #endif

    var body: some View {
      Group {
        #if SHARE_EXTENSION
          if let bitmap {
            PhotoCanvas(bitmap: bitmap) { dismiss() }.ignoresSafeArea()
          } else {
            waiting
          }
        #else
          if let file {
            PhotoPreview(file: file)
          } else {
            waiting
          }
        #endif
      }
      .preferredColorScheme(.dark).statusBarHidden()
      .task {
        do {
          #if SHARE_EXTENSION
            // Extensions have a smaller memory budget and don't export the draft.
            bitmap = try await Task.detached {
              guard let source = CGImageSourceCreateWithData(draft.data as CFData, nil)
              else { throw Failure("无法读取图片") }
              return try PhotoBitmap(source: source, pixelBudget: 4_000_000)
            }.value
          #else
            file = try await Task.detached { try ReceivedFile(draft: draft) }.value
          #endif
        } catch { failure = error.localizedDescription }
      }
    }

    private var waiting: some View {
      ZStack {
        Color.black.ignoresSafeArea()
        if let failure {
          Text(failure).padding()
        } else {
          ProgressView()
        }
      }
      .overlay(alignment: .topTrailing) { Button("完成") { dismiss() }.padding() }
      .tint(.white)
    }
  }
#endif
