/// Port for telling macOS that chidori is at work.
///
/// macOS slows an app down that nobody can see, unless the app says that it does something the
/// user wants (App Nap, decision 0026). The Mac still goes to sleep by itself. macOS also doesn't end
/// an app without asking meanwhile, but chidori never allows that anyway.
public protocol WorkActivity: Sendable {
    /// Says that work goes on, for as long as something holds the object it returns.
    func begin() -> any Sendable
}
