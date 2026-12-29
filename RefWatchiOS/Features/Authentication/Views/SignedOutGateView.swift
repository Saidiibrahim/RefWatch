import RefWatchCore
import SwiftUI

/// One entry point for first launch, browser cancellation and reauthentication.
struct SignedOutGateView: View {
  @EnvironmentObject private var auth: WorkOSAuthController
  @Environment(\.theme) private var theme
  @Environment(\.colorScheme) private var scheme
  @Environment(\.dynamicTypeSize) private var typeSize
  private enum FocusTarget: Hashable { case signIn, error }
  @AccessibilityFocusState private var focus: FocusTarget?

  var requiresSignInAgain = false

  private var supportingText: Color {
    self.scheme == .dark ? self.theme.colors.textSecondary : self.theme.colors.textInverted.opacity(0.74)
  }

  var body: some View {
    GeometryReader { viewport in
      ScrollView {
        VStack(spacing: 0) {
          self.wordmark
          Spacer(minLength: 24)
          if !self.typeSize.isAccessibilitySize {
            MatchPreview()
              .frame(maxWidth: 440)
              .accessibilityHidden(true)
          }
          Spacer(minLength: 28)
          Text(self.requiresSignInAgain ? "Sign in again" : "Ready for kick-off?")
            .font(.largeTitle.bold())
            .fontDesign(.rounded)
            .accessibilityAddTraits(.isHeader)
          Text("Plan fixtures on iPhone. Track time, goals and cards on Apple Watch, even offline.")
            .font(.body)
            .foregroundStyle(self.supportingText)
            .padding(.top, 12)
            .frame(maxWidth: 350)
          Spacer(minLength: 32)
          self.signIn
          Text("Use the email address on your invitation. Pair your Watch and sign in before kick-off to sync results.")
            .font(.footnote)
            .foregroundStyle(self.supportingText)
            .padding(.top, 16)
            .frame(maxWidth: 330)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 460, minHeight: max(0, viewport.size.height - 56))
        .padding(.horizontal, 28)
        .padding(.vertical, 28)
        .frame(maxWidth: .infinity)
      }
      .scrollBounceBehavior(.basedOnSize)
    }
    .background(Color(uiColor: .systemBackground))
  }

  private var wordmark: some View {
    HStack(spacing: 10) {
      ZStack {
        RoundedRectangle(cornerRadius: 3).fill(self.theme.colors.matchCritical)
          .rotationEffect(.degrees(14)).offset(x: 4, y: -2)
        RoundedRectangle(cornerRadius: 3).fill(self.theme.colors.matchNeutral)
          .rotationEffect(.degrees(-12)).offset(x: -4, y: 2)
      }
      .frame(width: 17, height: 24)
      .padding(.horizontal, 5)
      .accessibilityHidden(true)
      Text("RefWatch")
        .font(.title2.bold())
        .fontDesign(.rounded)
    }
  }

  private var signIn: some View {
    VStack(spacing: 14) {
      if let error = auth.lastError {
        Text(error.localizedDescription)
          .font(.callout)
          .foregroundStyle(.primary)
          .accessibilityIdentifier("signInError")
          .accessibilityFocused(self.$focus, equals: .error)
      }
      Button {
        Task {
          await self.auth.signIn()
          if !self.auth.isSignedIn {
            self.focus = self.auth.lastError == nil ? .signIn : .error
          }
        }
      } label: {
        HStack(spacing: 10) {
          if self.auth.isPerformingAction {
            ProgressView()
          }
          Text(self.auth.isPerformingAction ? "Opening sign-in…" : "Sign In")
            .font(.headline)
        }
        .foregroundStyle(self.scheme == .dark ? self.theme.colors.textInverted : .white)
        .frame(maxWidth: .infinity, minHeight: 36)
      }
      .controlSize(.large)
      .buttonStyle(.borderedProminent)
      .tint(self.scheme == .dark ? self.theme.colors.accentSecondary : self.theme.colors.accentPrimary)
      .disabled(self.auth.isPerformingAction)
      .accessibilityHint("Opens secure sign-in in your browser.")
      .accessibilityFocused(self.$focus, equals: .signIn)
    }
  }
}

#Preview {
  SignedOutGateView()
    .environmentObject(WorkOSAuthController.previewSignedOut())
}
