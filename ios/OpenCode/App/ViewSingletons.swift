import ComposableArchitecture
import SwiftUI

extension EnvironmentValues {
#if !APP_STORE
  @Entry var tuningOverlay: TuningOverlay = MainActor.assumeIsolated { TuningOverlay.shared }
#endif
  @Entry var floatingCallCenter: FloatingCallCenter = MainActor.assumeIsolated { FloatingCallCenter.shared }
  @Entry var tuningStore: TuningStore = MainActor.assumeIsolated { TuningStore.shared }
  @Entry var raiseToEar: RaiseToEarClient = DependencyValues._current.raiseToEar
#if DEBUG
  @Entry var motionXRay: MotionXRay = MainActor.assumeIsolated { MotionXRay.shared }
#endif
}
