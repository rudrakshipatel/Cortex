import SwiftUI
import RiveRuntime

/// The bundled Dr. Vix mascot animations (Rive `.riv`). The mascot is a doctor;
/// each state maps to one of the five doctor artboards.
enum VixAnim {
    case happy1    // great answer (≥ 80 XP)
    case happy2    // decent answer, room to improve (40–79 XP)
    case sad       // low score (< 40 XP)
    case confetti  // level / skill / leaderboard rank up
    case wave      // greeting
    case tail      // happy reward (coins)
    case writing   // working / performing tests
    case idea      // eureka / hint
    case thinking  // reasoning / reviewing
    case xray      // examining investigations

    /// The reaction clip for a case scored out of 100.
    static func forXP(_ xp: Int) -> VixAnim {
        if xp >= 80 { return .happy1 }
        if xp >= 40 { return .happy2 }
        return .sad
    }

    /// Bundle resource name of the doctor `.riv` that plays for this state.
    /// Only five doctor animations exist, so several states share a clip.
    var rivName: String {
        switch self {
        case .happy1, .happy2, .tail, .idea: return "Doctor_Idea"
        case .confetti, .wave:               return "Doctor_Wave"
        case .sad, .thinking:                return "Doctor_Thinking"
        case .writing:                       return "Doctor_Writing"
        case .xray:                          return "Doctor_XRay"
        }
    }
}

/// A looping Dr. Vix animation on a rounded "stage". Falls back to the static
/// vector mascot if the `.riv` can't be found in the bundle.
struct VixClip: View {
    let anim: VixAnim
    var size: CGFloat = 150
    var fallback: DrVix.Pose = .cheer

    var body: some View {
        let name = anim.rivName
        if Bundle.main.url(forResource: name, withExtension: "riv") != nil {
            RiveStage(fileName: name, size: size)
        } else {
            DrVix(pose: fallback, size: size)
        }
    }
}

/// Holds one `RiveViewModel` for the clip's lifetime (so it isn't rebuilt on
/// every redraw) and renders it on a rounded, aspect-filled stage.
private struct RiveStage: View {
    @StateObject private var vm: RiveViewModel
    let size: CGFloat

    init(fileName: String, size: CGFloat) {
        // No state-machine / animation name is passed, so Rive auto-plays the
        // artboard's default — nothing to keep in sync with the .riv internals.
        let model = RiveViewModel(fileName: fileName)
        model.fit = .contain   // show the whole doctor, uncropped
        _vm = StateObject(wrappedValue: model)
        self.size = size
    }

    var body: some View {
        vm.view()
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.16, style: .continuous))
    }
}
