import SwiftUI

struct Mark: View {
  static let displayName = "二狗子"
  var size: CGFloat = 34

  var body: some View {
    Image(.dog).renderingMode(.original).resizable().frame(width: size, height: size)
      .accessibilityLabel(Self.displayName)
  }
}

struct ShareMark: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private struct Pose {
    var tilt = 0.0
    var lift: CGFloat = 0
  }

  var body: some View {
    if reduceMotion {
      Mark()
    } else {
      Mark().keyframeAnimator(initialValue: Pose()) { icon, pose in
        icon.rotationEffect(.degrees(pose.tilt), anchor: UnitPoint(x: 0.5, y: 0.75))
          .offset(y: -pose.lift)
      } keyframes: { _ in
        KeyframeTrack(\.tilt) {
          CubicKeyframe(-14, duration: 0.42)
          LinearKeyframe(-14, duration: 0.24)
          CubicKeyframe(9, duration: 0.48)
          CubicKeyframe(0, duration: 0.42)
          LinearKeyframe(0, duration: 2.4)
        }
        KeyframeTrack(\.lift) {
          CubicKeyframe(2, duration: 0.3)
          CubicKeyframe(0, duration: 0.36)
          CubicKeyframe(2, duration: 0.32)
          CubicKeyframe(0, duration: 0.4)
        }
      }
    }
  }
}

enum Appearance: String, CaseIterable {
  static let storageKey = "appearance"
  static let assistantNameKey = "assistantDisplayName"
  case system, light, dark

  var scheme: ColorScheme? {
    switch self {
    case .system: nil
    case .light: .light
    case .dark: .dark
    }
  }

  var title: String {
    switch self {
    case .system: "跟随系统"
    case .light: "浅色"
    case .dark: "深色"
    }
  }

  var symbol: String {
    switch self {
    case .system: "circle.lefthalf.filled"
    case .light: "sun.max.fill"
    case .dark: "moon.stars.fill"
    }
  }
}

extension Color {
  private static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
    Color(
      uiColor: UIColor { traits in
        let rgb = traits.userInterfaceStyle == .dark ? dark : light
        return UIColor(
          red: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
          blue: CGFloat(rgb & 255) / 255, alpha: 1)
      })
  }

  static let canvas = adaptive(0xF3F4F9, 0x101118)
  static let paper = adaptive(0xFFFFFF, 0x1C1E29)
  static let iris = adaptive(0x484BC9, 0xAFB6FF)
  static let multiStage = adaptive(0x006B60, 0x70E2C8)
  static let onIris = adaptive(0xFFFFFF, 0x16183B)
  static let highlight = adaptive(0xEBECFF, 0x303456)
  static let prompt = adaptive(0xE4E7FF, 0x282F51)
  static let warningText = adaptive(0x935000, 0xFFC373)
  static let errorText = adaptive(0xBB2538, 0xFF969D)
  static let overviewStart = adaptive(0x242452, 0x222540)
  static let overviewEnd = adaptive(0x514FC7, 0x383A73)
  static let quotaTrack = adaptive(0xDFE4EA, 0x9DA6B5)
  static let quotaTime = adaptive(0x608BF4, 0x80ABFF)
}

struct AppearancePicker: View {
  @Binding var appearance: Appearance
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("外观").font(.headline)
      HStack(spacing: 4) {
        ForEach(Appearance.allCases, id: \.self) { option in
          let chosen = appearance == option
          Button {
            appearance = option
          } label: {
            VStack(spacing: 6) {
              Image(systemName: option.symbol).font(.title3)
              Text(option.title).font(.subheadline.weight(chosen ? .semibold : .regular))
            }
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .foregroundStyle(chosen ? Color.iris : .secondary)
            .background(chosen ? Color.highlight : .clear, in: .rect(cornerRadius: 12))
            .overlay {
              if chosen { RoundedRectangle(cornerRadius: 12).stroke(Color.iris, lineWidth: 1.5) }
            }
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel(Text(option.title))
          .accessibilityAddTraits(chosen ? .isSelected : [])
        }
      }.padding(5).background(Color.paper, in: .rect(cornerRadius: 17))
    }
  }
}
