import Foundation
@preconcurrency import NIOCore
@preconcurrency import NIOPosix
@preconcurrency import NIOHTTP1
@preconcurrency import NIOWebSocket

/// A NIO-backed WebSocket server that runs on `127.0.0.1:<random ephemeral
/// port>` for the lifetime of a test. Performs the HTTP/1.1 → WebSocket
/// upgrade and then echoes every binary frame back to the client. Used to
/// give `WebSocketMOOSocketTests` a real WebSocket peer to round-trip
/// against without needing a Roon Core on the LAN.
///
/// Lifecycle:
/// ```swift
/// let server = try LocalWebSocketEchoServer.start()
/// defer { try? server.shutdown() }
/// let url = URL(string: "ws://127.0.0.1:\(server.port)/api")!
/// // ... use WebSocketMOOSocket(url: url) here ...
/// ```
final class LocalWebSocketEchoServer: @unchecked Sendable {
    let port: Int
    private let group: MultiThreadedEventLoopGroup
    private let channel: Channel

    private init(group: MultiThreadedEventLoopGroup, channel: Channel, port: Int) {
        self.group = group
        self.channel = channel
        self.port = port
    }

    static func start() throws -> LocalWebSocketEchoServer {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)

        // Upgrader replies to the WebSocket handshake and installs a frame
        // handler on the upgraded channel that echoes every binary frame.
        let upgrader = NIOWebSocketServerUpgrader(
            shouldUpgrade: { (channel: Channel, _: HTTPRequestHead) in
                channel.eventLoop.makeSucceededFuture(HTTPHeaders())
            },
            upgradePipelineHandler: { (channel: Channel, _: HTTPRequestHead) in
                channel.pipeline.addHandler(EchoFrameHandler())
            }
        )

        let bootstrap = ServerBootstrap(group: group)
            .serverChannelOption(ChannelOptions.socket(SocketOptionLevel(SOL_SOCKET), SO_REUSEADDR), value: 1)
            .childChannelInitializer { channel in
                let config: NIOHTTPServerUpgradeConfiguration = (
                    upgraders: [upgrader],
                    completionHandler: { _ in }
                )
                return channel.pipeline.configureHTTPServerPipeline(withServerUpgrade: config)
            }
            .childChannelOption(ChannelOptions.socket(IPPROTO_TCP, TCP_NODELAY), value: 1)

        let channel = try bootstrap.bind(host: "127.0.0.1", port: 0).wait()
        guard let port = channel.localAddress?.port else {
            try? channel.close().wait()
            try? group.syncShutdownGracefully()
            throw NSError(domain: "LocalWebSocketEchoServer", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "couldn't read bound port from server channel"
            ])
        }
        return LocalWebSocketEchoServer(group: group, channel: channel, port: port)
    }

    func shutdown() throws {
        try? channel.close().wait()
        try group.syncShutdownGracefully()
    }
}

/// Echoes every incoming WebSocket binary frame back unchanged. Honors close
/// frames (sends back a close + closes the channel). Drops ping/pong/text
/// frames since the MOO protocol only uses binary.
private final class EchoFrameHandler: ChannelInboundHandler {
    typealias InboundIn = WebSocketFrame
    typealias OutboundOut = WebSocketFrame

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let frame = unwrapInboundIn(data)
        switch frame.opcode {
        case .binary:
            // Strip mask: client→server frames are masked per RFC 6455. The
            // unmaskedData accessor handles that for us.
            var payload = frame.unmaskedData
            let echoFrame = WebSocketFrame(fin: true, opcode: .binary, data: payload.readSlice(length: payload.readableBytes) ?? frame.unmaskedData)
            context.writeAndFlush(wrapOutboundOut(echoFrame), promise: nil)
        case .ping:
            let pong = WebSocketFrame(fin: true, opcode: .pong, data: frame.unmaskedData)
            context.writeAndFlush(wrapOutboundOut(pong), promise: nil)
        case .connectionClose:
            let close = WebSocketFrame(fin: true, opcode: .connectionClose, data: frame.unmaskedData)
            _ = context.writeAndFlush(wrapOutboundOut(close)).flatMap {
                context.close()
            }
        default:
            break
        }
    }
}
