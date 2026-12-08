import Foundation

/// Where a widget tap lands in the app. Only existing screens:
///
///     curion://home                       Home tab
///     curion://simulator                  Simulator tab
///     curion://practice                   Practice tab
///     curion://me                         Me tab
///     curion://case?id=<sim case id>      Home's featured Simulator case
///     curion://simulator?specialty=<name> Simulator → a case from that specialty
///
/// Separate from the cortexcases.com Universal Links (`CortexLink`), which are
/// left untouched.
enum WidgetRoute: Equatable {
    case home, simulator, practice, me
    case simCase(id: String)
    case simSpecialty(String)

    static let scheme = "curion"

    var url: URL {
        var c = URLComponents()
        c.scheme = Self.scheme
        switch self {
        case .home:      c.host = "home"
        case .simulator: c.host = "simulator"
        case .practice:  c.host = "practice"
        case .me:        c.host = "me"
        case .simCase(let id):
            c.host = "case"
            c.queryItems = [URLQueryItem(name: "id", value: id)]
        case .simSpecialty(let name):
            c.host = "simulator"
            c.queryItems = [URLQueryItem(name: "specialty", value: name)]
        }
        return c.url ?? URL(string: "curion://home")!
    }

    init?(url: URL) {
        guard url.scheme?.lowercased() == Self.scheme,
              let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = c.host?.lowercased() else { return nil }
        func q(_ name: String) -> String? {
            c.queryItems?.first(where: { $0.name == name })?.value.flatMap { $0.isEmpty ? nil : $0 }
        }
        switch host {
        case "home":      self = .home
        case "simulator":
            if let s = q("specialty") { self = .simSpecialty(s) } else { self = .simulator }
        case "me":        self = .me
        case "practice":  self = .practice
        case "case":
            guard let id = q("id") else { return nil }
            self = .simCase(id: id)
        default: return nil
        }
    }
}
