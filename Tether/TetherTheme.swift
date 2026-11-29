import SwiftUI

struct TetherTheme {
    static let deepInk = Color(red: 0.015, green: 0.035, blue: 0.085)
    static let midnight = Color(red: 0.025, green: 0.055, blue: 0.145)
    static let navy = Color(red: 0.045, green: 0.090, blue: 0.215)
    static let electricBlue = Color(red: 0.035, green: 0.390, blue: 1.000)
    static let cyan = Color(red: 0.170, green: 0.900, blue: 1.000)
    static let ocean = Color(red: 0.045, green: 0.300, blue: 0.700)
    static let pearl = Color(red: 0.985, green: 0.990, blue: 1.000)
    static let mist = Color(red: 0.925, green: 0.960, blue: 0.985)

    static var darkBrandGradient: LinearGradient {
        LinearGradient(
            colors: [deepInk, midnight, navy],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}

struct TetherScreenBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(
                LinearGradient(
                    colors: [TetherTheme.pearl, TetherTheme.mist, Color.white],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
    }
}

extension View {
    func tetherScreenBackground() -> some View {
        modifier(TetherScreenBackground())
    }
}
