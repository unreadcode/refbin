import Foundation
import Logging
import MCP
import System

/// Builds and runs the refbin-mcp server over stdio.
public enum RefbinMCPServer {
    public static let name = "refbin"
    public static let version = "1.1.1"

    public static func make(client: RefbinAPIClient) async -> Server {
        let server = Server(
            name: name,
            version: version,
            capabilities: .init(tools: .init(listChanged: false)),
            // Not `.strict`: the SDK runs each request in its own task, so in strict mode a
            // `tools/list` sent right behind `initialize` can be checked before initialisation
            // finishes, and that error is dropped, leaving the client waiting for ever.
            configuration: .default)
        await server.withMethodHandler(ListTools.self) { _ in
            .init(tools: RefbinTools.all)
        }
        await server.withMethodHandler(CallTool.self) { params in
            await RefbinTools.call(params.name, arguments: params.arguments ?? [:], client: client)
        }
        return server
    }

    /// Serves until the client closes stdin.
    ///
    /// stdout belongs to the protocol: before anything else, the protocol stream is moved to a
    /// private descriptor and file descriptor 1 is pointed at stderr, so a stray `print` from
    /// any library can never corrupt a JSON-RPC message.
    public static func runStdio(environment: [String: String] = ProcessInfo.processInfo.environment) async throws {
        let protocolOutput = dup(STDOUT_FILENO)
        guard protocolOutput >= 0, dup2(STDERR_FILENO, STDOUT_FILENO) >= 0 else {
            throw RefbinMCPError.configuration("Could not set up stdio.")
        }
        setvbuf(stdout, nil, _IONBF, 0)

        let level = Logger.Level(rawValue: environment["REFBIN_MCP_LOG"]?.lowercased() ?? "") ?? .warning
        LoggingSystem.bootstrap { label in
            var handler = StreamLogHandler.standardError(label: label)
            handler.logLevel = level
            return handler
        }
        let logger = Logger(label: "refbin-mcp")

        let endpoint = try Endpoint.resolve(environment: environment)
        logger.info("Using \(endpoint.baseURL.absoluteString) (from \(endpoint.source))")
        let client = RefbinAPIClient(endpoint: endpoint)
        let server = await make(client: client)
        let transport = StdioTransport(
            input: FileDescriptor.standardInput,
            output: FileDescriptor(rawValue: protocolOutput),
            logger: logger)
        try await server.start(transport: transport) { info, _ in
            client.identity.clientName = info.title ?? info.name
        }
        await server.waitUntilCompleted()
        await server.stop()
    }
}
