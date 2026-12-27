/// Port for telling macOS that chidori is at work.
///
/// macOS slows an app down that nobody can see, unless the app says that it does something the
/// user wants (App Nap, decision 0026). It doesn't say anything else: the Mac still goes to
/// sleep by itself.
public protocol WorkActivity: Sendable {
    /// Says that work goes on, for as long as something holds the object it returns.
    func begin() -> any Sendable
}
