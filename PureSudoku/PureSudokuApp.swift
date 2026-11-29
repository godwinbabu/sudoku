import SwiftUI

@main
struct PureSudokuApp: App {
    @State private var controller = AppController()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(controller)
        }
    }
}

struct RootView: View {
    @Environment(AppController.self) private var controller
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var brightness = ScreenBrightnessController()

    var body: some View {
        ZStack {
            // One column on wide windows (iPad); the palette fills the rest (CODESPEC 0).
            MainMenuView(viewModel: MainMenuViewModel(controller: controller)).psColumn()
            // Custom panels over every screen, never system sheets, so nothing renders light at night.
            if controller.showsNightSheet {
                NightSheetView(viewModel: SettingsViewModel(controller: controller)).transition(.opacity).zIndex(1)
            }
            if controller.showsFirstNight {
                FirstNightView().psColumn().transition(.opacity).zIndex(2)
            }
        }
        // In the strip updateDisplay reserves just below the safe area, so it never covers a control. No fill:
        // the screen's own background shows through.
        .overlay {
            // Hidden on pure-black screens. The strip stays reserved, so the game does not move.
            if controller.settings.showBuildNumber && !controller.showsBlackout && !controller.showsFirstNight {
                // A game's Drift warms and dims its palette; the label follows it, as GameView does.
                let palette = controller.driftSteps > 0
                    ? DriftController.apply(steps: controller.driftSteps, to: controller.settings).palette(isNight: true)
                    : controller.palette
                GeometryReader { geometry in
                    // A fixed size, not Dynamic Type: larger text would outgrow the reserved strip.
                    Text(SettingsViewModel.appVersionLine)
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(palette.ink3)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        // The reader ends at the safe area; the strip is the next buildLabelHeight points.
                        .position(x: geometry.size.width / 2, y: geometry.size.height + Self.buildLabelHeight / 2)
                        .accessibilityIdentifier("buildLabel")
                }
                .allowsHitTesting(false)
            }
        }
        // Pure black beside the column while Hush, Goodnight or the first-night screen shows.
        .background {
            if controller.showsBlackout {
                Color.black.ignoresSafeArea().contentShape(Rectangle()).onTapGesture { controller.endBlackout?() }
            } else {
                (controller.showsFirstNight ? Color.black : controller.palette.bg).ignoresSafeArea()
                    .overlay {
                        if controller.sideDim > 0 {
                            Color.black.opacity(controller.sideDim).ignoresSafeArea().contentShape(Rectangle())
                                .onTapGesture { controller.dismissSideDim?() }
                        }
                    }
            }
        }
        #if DEBUG
        // UI tests have no multi-touch tap at a point, so this gives them an element beside the column.
        .overlay(alignment: .leading) {
            if ProcessInfo.processInfo.arguments.contains("-uiTestSideProbe") {
                Color.clear.frame(width: 44, height: 44)
                    .accessibilityElement()
                    .accessibilityIdentifier("sideProbe")
                    .allowsHitTesting(false) // the window-wide two-finger tap still sees the touch
            }
        }
        #endif
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: controller.showsBlackout) // the sides fade with the column
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: controller.showsNightSheet)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: controller.showsFirstNight)
        .environment(controller)
        .environment(\.psPalette, controller.palette)
        .environment(\.psType, PSType(controller.settings.clarity))
        .preferredColorScheme(controller.preferredColorScheme)
        .persistentSystemOverlays(controller.hidesHomeIndicator || controller.showsFirstNight ? .hidden : .automatic)
        .onChange(of: scenePhase) {
            controller.refreshLook() // Night after dark (and an unadopted system style) may have changed while away
            updateDisplay()
        }
        .onChange(of: controller.settings) { updateDisplay() }
        // Night after dark flips when the scheduler fires (refreshLook); before adoption the system style can change too.
        // The look, not isNight: Day ↔ Dark keeps isNight false but changes the UIKit colours.
        .onChange(of: controller.look) { updateDisplay() }
        .onChange(of: controller.driftSteps) { updateDisplay() }
        .onChange(of: controller.isCalibrating) { updateDisplay() }
        .onChange(of: colorScheme) { controller.refreshLook() }
        .onAppear(perform: updateDisplay)
        // Delivered on the main run loop: this closure is main-actor code (Swift 6 traps off it).
        .onReceive(NotificationCenter.default.publisher(for: UIAccessibility.darkerSystemColorsStatusDidChangeNotification)
            .merge(with: NotificationCenter.default.publisher(for: UIAccessibility.boldTextStatusDidChangeNotification))
            .receive(on: RunLoop.main)) { _ in
            controller.refreshLook() // Increase Contrast or Bold Text raises the Night floor (CODESPEC 9)
            updateDisplay()
        }
    }

    private func updateDisplay() {
        controller.adoptSystemStyleIfNeeded() // the scene exists now, so its traits give the system style
        controller.updateFirstNight()
        let target = ScreenBrightnessController.target(phase: scenePhase, isNight: controller.isNight,
                                                       isCalibrating: controller.isCalibrating,
                                                       nightBacklight: controller.nightBacklight)
        brightness.update(target: target, request: [controller.settings.glow, controller.isCalibrating ? 1 : 0])
        SystemAppearance.apply(controller.palette)
        SystemAppearance.reserveBottom(controller.settings.showBuildNumber ? Self.buildLabelHeight : 0)
    }

    private static let buildLabelHeight: CGFloat = 16
}
