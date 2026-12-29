import SwiftUI
import RefWatchCore

// MARK: - StartMatchOptionsView
/// A reusable menu presenting the two entry points to start a match.
///
/// - Renders two large action cards:
///   - "Select Match" navigates to a list of previously saved matches.
///   - "Create Match" navigates to a configurable settings list.
/// - Exposes callbacks for the caller to drive navigation when an option is tapped.

struct StartMatchOptionsView: View {
  @Environment(\.theme) private var theme

  let onSelectMatch: () -> Void
  let onCreateMatch: () -> Void

  var body: some View {
    ScrollView {
      VStack(spacing: theme.components.listVerticalSpacing) {
        // Match the visual style and sizing used in settings rows for consistency.
        optionRow(title: "Select Match", icon: "folder") {
          onSelectMatch()
        }
        .accessibilityIdentifier("selectMatchRow")

        optionRow(title: "Create Match", icon: "plus.circle.fill") {
          onCreateMatch()
        }
        .accessibilityIdentifier("createMatchRow")
      }
      .padding(.horizontal, theme.components.cardHorizontalPadding)
      .padding(.vertical, theme.components.listRowVerticalInset * 2)
    }
  }
}

private extension StartMatchOptionsView {
  /// Builds a tappable option row styled like `SettingsNavigationRow`.
  /// - Parameters:
  ///   - title: Display title for the row.
  ///   - icon: System image name shown leading the title.
  ///   - action: Callback for the selected start flow.
  func optionRow(title: String, icon: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      ThemeCardContainer(role: .secondary, minHeight: 72) {
        HStack(spacing: theme.spacing.m) {
          Image(systemName: icon)
            .font(.title2)
            .foregroundStyle(theme.colors.accentSecondary)

          VStack(alignment: .leading, spacing: theme.spacing.xs) {
            Text(title)
              .font(theme.typography.cardHeadline)
              .foregroundStyle(theme.colors.textPrimary)
              .frame(maxWidth: .infinity, alignment: .leading)
          }

          Spacer()
        }
      }
    }
    .buttonStyle(.plain)
  }
}

#Preview("Start Match Options") {
  StartMatchOptionsView(onSelectMatch: {}, onCreateMatch: {})
  .theme(DefaultTheme())
}
