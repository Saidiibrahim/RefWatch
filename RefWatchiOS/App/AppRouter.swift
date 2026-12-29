//
//  AppRouter.swift
//  RefWatchiOS
//
//  Simple router to switch tabs from nested views
//

import SwiftUI
import Combine

final class AppRouter: ObservableObject {
    enum Tab: Int, CaseIterable, Hashable {
        case matches, trends, assistant, settings
    }

    @Published var selectedTab: Tab = .matches

    func coerceToValidTab(_ tab: Tab?) {
        guard let tab else { return }
        selectedTab = tab
    }
}
