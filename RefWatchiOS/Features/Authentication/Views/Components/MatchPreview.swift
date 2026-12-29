import RefWatchCore
import SwiftUI

/// Decorative match illustration drawn at the current display scale.
struct MatchPreview: View {
  @Environment(\.theme) private var theme

  var body: some View {
    GeometryReader { bounds in
      ZStack {
        self.pitch
        self.watch
          .frame(width: 154, height: 184)
          .rotationEffect(.degrees(-9))
          .scaleEffect(bounds.size.width / 350)
      }
      .clipShape(RoundedRectangle(cornerRadius: 32, style: .continuous))
    }
    .aspectRatio(1.25, contentMode: .fit)
  }

  private var pitch: some View {
    Canvas { context, size in
      let field = CGRect(origin: .zero, size: size).insetBy(dx: size.width * 0.055, dy: size.height * 0.072)
      let stripe = size.width / 10
      for index in stride(from: 0, to: 10, by: 2) {
        let rect = CGRect(x: CGFloat(index) * stripe, y: 0, width: stripe, height: size.height)
        context.fill(Path(rect), with: .color(.white.opacity(0.035)))
      }
      var lines = Path(field)
      lines.move(to: CGPoint(x: field.midX, y: field.minY))
      lines.addLine(to: CGPoint(x: field.midX, y: field.maxY))
      let radius = field.width * 0.11
      lines.addEllipse(in: CGRect(
        x: field.midX - radius,
        y: field.midY - radius,
        width: radius * 2,
        height: radius * 2))
      for side in [field.minX, field.maxX] {
        let direction: CGFloat = side == field.minX ? 1 : -1
        for (width, height) in [(0.16, 0.57), (0.06, 0.26)] {
          lines.addRect(CGRect(
            x: side,
            y: field.midY - field.height * height / 2,
            width: field.width * width * direction,
            height: field.height * height))
        }
      }
      context.stroke(lines, with: .color(.white.opacity(0.29)), lineWidth: 1.4)
    }
    .background(LinearGradient(
      colors: [self.theme.colors.accentPrimary, self.theme.colors.accentSecondary],
      startPoint: .bottomLeading,
      endPoint: .topTrailing))
  }

  private var watch: some View {
    let body = RoundedRectangle(cornerRadius: 40, style: .continuous)
    return ZStack {
      Capsule()
        .fill(.gray.gradient)
        .frame(width: 13, height: 36)
        .offset(x: 78, y: -28)
      body.fill(.black)
        .overlay(body.strokeBorder(.gray.gradient, lineWidth: 4))
        .frame(width: 154, height: 184)
      VStack(spacing: 8) {
        Text("1ST HALF")
          .font(.system(size: 12, weight: .bold))
          .tracking(1)
          .foregroundStyle(self.theme.colors.matchNeutral)
        Text(verbatim: "32:18")
          .font(.system(size: 39, weight: .semibold, design: .rounded))
          .monospacedDigit()
        Capsule().fill(.white.opacity(0.2))
          .overlay(alignment: .leading) {
            Capsule().fill(self.theme.colors.matchPositive).frame(width: 80)
          }
          .frame(width: 112, height: 5)
        HStack(spacing: 12) {
          Circle().fill(self.theme.colors.accentSecondary).frame(width: 9)
          Text(verbatim: "1 – 0").font(.system(size: 23, weight: .bold, design: .rounded))
          Circle().fill(self.theme.colors.matchCritical).frame(width: 9)
        }
      }
      .foregroundStyle(.white)
      .fixedSize()
    }
    .frame(width: 154, height: 184)
    .background {
      Rectangle()
        .fill(self.theme.colors.backgroundElevated.gradient)
        .frame(width: 110, height: 460)
    }
    .shadow(color: .black.opacity(0.26), radius: 8, x: 2, y: 6)
  }
}
