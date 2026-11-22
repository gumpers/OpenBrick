import StillPacketTunnel

/// The extension's principal class. All behaviour is in `StillPacketTunnel`,
/// where it is tested; this subclass exists so the class is linked into the
/// extension and NetworkExtension can find it by name.
final class MediaTunnelProvider: StillPacketTunnelProvider, @unchecked Sendable {}
