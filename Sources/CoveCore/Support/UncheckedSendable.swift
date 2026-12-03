/// Wraps a value that is *known* to be safe to hand across isolation domains
/// even though its type is not annotated `Sendable` (e.g. an immutable
/// `CGImage`, an opaque Carbon/Mach handle, or an `NSEvent` monitor token that
/// is only ever touched on the main thread).
///
/// Every use site in Cove documents why the transfer is safe. This is the
/// single, auditable escape hatch instead of scattering `@unchecked` around.
public struct UncheckedSendable<Value>: @unchecked Sendable {
    public let value: Value

    @inlinable
    public init(_ value: Value) {
        self.value = value
    }
}
