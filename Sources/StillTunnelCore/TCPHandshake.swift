import Foundation

/// A deliberately narrow passive-open handshake for one already allocated flow.
/// It emits intentions only: it neither builds nor sends packets, opens sockets,
/// schedules retries, nor activates a tunnel. The owner must bind addresses and
/// ports, provide an unpredictable local initial sequence number, bound flow
/// allocation, and expire/cancel idle handshakes. This is not a TCP stack.
///
/// Only option-free SYN and final ACK packets without payload are accepted.
/// Unsupported options, early data, resets and unexpected packets are ignored;
/// they cannot establish or tear down this state. No window scaling, ECN,
/// retransmission timer, data transfer or reset validation is implemented.
public struct TCPPassiveHandshake: Sendable {
    public enum State: Equatable, Sendable { case listening, synReceived, established, cancelled }
    public enum Event: Equatable, Sendable {
        case ignore
        case sendSynAck(sequence: UInt32, acknowledgement: UInt32)
        case established(peerNext: UInt32, localNext: UInt32)
    }

    public private(set) var state: State = .listening
    private let peerAddress: IPAddress
    private let localAddress: IPAddress
    private let peerPort: UInt16
    private let localPort: UInt16
    private let localInitialSequence: UInt32
    private var peerInitialSequence: UInt32?

    public init(peerAddress: IPAddress, localAddress: IPAddress, peerPort: UInt16,
                localPort: UInt16, localInitialSequence: UInt32) {
        precondition(peerPort != 0 && localPort != 0)
        self.peerAddress = peerAddress; self.localAddress = localAddress
        self.peerPort = peerPort; self.localPort = localPort
        self.localInitialSequence = localInitialSequence
    }

    /// Packet must have passed TCPPacket.parse, including checksum validation.
    /// Addresses supplied here must be the same addresses used for that parse.
    public mutating func receive(_ packet: TCPPacket, source: IPAddress, destination: IPAddress) -> Event {
        guard source == peerAddress, destination == localAddress,
              packet.sourcePort == peerPort, packet.destinationPort == localPort,
              packet.headerLength == 20, packet.payload.isEmpty else { return .ignore }
        switch state {
        case .listening:
            guard packet.flags == [.syn], packet.windowSize > 0 else { return .ignore }
            peerInitialSequence = packet.sequenceNumber
            state = .synReceived
            return synAck(for: packet.sequenceNumber)
        case .synReceived:
            guard let peerInitialSequence else { return .ignore }
            if packet.flags == [.syn], packet.sequenceNumber == peerInitialSequence, packet.windowSize > 0 {
                return synAck(for: peerInitialSequence)
            }
            guard packet.flags == [.ack], packet.sequenceNumber == peerInitialSequence &+ 1,
                  packet.acknowledgementNumber == localInitialSequence &+ 1 else { return .ignore }
            state = .established
            return .established(peerNext: peerInitialSequence &+ 1, localNext: localInitialSequence &+ 1)
        case .established, .cancelled:
            return .ignore
        }
    }

    public mutating func cancel() { peerInitialSequence = nil; state = .cancelled }

    private func synAck(for sequence: UInt32) -> Event {
        .sendSynAck(sequence: localInitialSequence, acknowledgement: sequence &+ 1)
    }
}
