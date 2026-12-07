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
        // StateObject's initialiser is an @autoclosure: building the model inside
        // the call means the .riv is loaded ONCE per view identity, not on every
        // parent re-render (which used to reload the file each time).
        _vm = StateObject(wrappedValue: Self.makeModel(fileName))
        self.size = size
    }

    private static func makeModel(_ fileName: String) -> RiveViewModel {
        let model = RiveViewModel(fileName: fileName)
        model.fit = .contain   // show the whole doctor, uncropped
        return model
    }

    var body: some View {
        vm.view()
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.16, style: .continuous))
    }
}

/// Dr. Vix sitting cross-legged, typing on a laptop (`Doctor_Typing.riv`,
/// artboard 1199×1312, transparent, 8 s loop). Unclipped, so it can sit on top
/// of a tile and spill over its edges (Me ▸ Insights button, Insights header).
/// Pass the height; the width follows the artboard's aspect ratio.
struct DoctorTyping: View {
    var height: CGFloat
    @StateObject private var vm: RiveViewModel = {
        let model = RiveViewModel(fileName: "Doctor_Typing", animationName: "Typing")
        model.fit = .contain
        return model
    }()

    static let aspect: CGFloat = 1199.0 / 1312.0

    var body: some View {
        Group {
            if Bundle.main.url(forResource: "Doctor_Typing", withExtension: "riv") != nil {
                vm.view()
            } else {
                Image("DrVix").resizable().scaledToFit()
            }
        }
        .frame(width: height * Self.aspect, height: height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// One of the full-body 1024×1536 doctor clips (`Doctor_XRay`, `Doctor_Thinking`,
/// …), transparent and UNCLIPPED so it can stand on a panel and spill over its
/// edges (end-of-tour cards). Pass the height; width follows the 2:3 artboard.
struct DoctorFigure: View {
    var height: CGFloat
    private let fileName: String
    @StateObject private var vm: RiveViewModel

    static let aspect: CGFloat = 1024.0 / 1536.0

    init(_ fileName: String, height: CGFloat) {
        self.fileName = fileName
        self.height = height
        _vm = StateObject(wrappedValue: {
            let model = RiveViewModel(fileName: fileName)
            model.fit = .contain
            model.alignment = .bottomCenter
            return model
        }())
    }

    var body: some View {
        Group {
            if Bundle.main.url(forResource: fileName, withExtension: "riv") != nil {
                vm.view()
            } else {
                Image("vix-standing").resizable().scaledToFit()
            }
        }
        .frame(width: height * Self.aspect, height: height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
