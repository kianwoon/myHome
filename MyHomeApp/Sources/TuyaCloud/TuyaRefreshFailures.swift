/// The failures of one refresh made of several calls, sorted by what each asks for, so that no
/// failure hides another: an expired session needs a sign-in, an unanswered call another try, and
/// a refusal has to be shown.
public struct TuyaRefreshFailures {
    public private(set) var sessionExpired = false
    /// The latest call the cloud never answered.
    public private(set) var unreached: TuyaCloudError?
    /// The latest failure of any other kind.
    public private(set) var refused: Error?

    public init() {}

    public mutating func add(_ error: Error) {
        switch error as? TuyaCloudError {
        case let error? where error.isSession: sessionExpired = true
        case let error? where error.isUnreached: unreached = error
        default: refused = error
        }
    }
}
