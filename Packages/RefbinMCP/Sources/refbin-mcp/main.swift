import Foundation
import RefbinMCPKit

// refbin-mcp: MCP server for Refbin (stdio). Diagnostics go to stderr only.
let arguments = CommandLine.arguments.dropFirst()

func standardError(_ text: String) {
    FileHandle.standardError.write(Data((text + "\n").utf8))
}

if arguments.contains("--version") {
    standardError("refbin-mcp \(RefbinMCPServer.version)")
    exit(0)
}
if arguments.contains("--help") || arguments.contains("-h") {
    standardError("""
        refbin-mcp \(RefbinMCPServer.version): lets AI assistants search and organise the library open in Refbin.

        Add it to an MCP client as a stdio server. It talks to Refbin's Local REST API, so Refbin must be
        running with Settings › Local REST API turned on.

        Environment:
          REFBIN_API_URL     API address, e.g. http://127.0.0.1:42800 (default: read from Refbin)
          REFBIN_API_TOKEN   API token (default: read from Refbin)
          REFBIN_MCP_LOG     stderr log level: trace, debug, info, warning (default), error

        Options:
          --check            Check the connection to Refbin and exit
          --version          Print the version
        """)
    exit(0)
}
if arguments.contains("--check") {
    do {
        let endpoint = try Endpoint.resolve()
        let info = try await RefbinAPIClient(endpoint: endpoint).get("library/info")
        let library = info.objectValue?["library"]?.objectValue?["name"]?.stringValue ?? "?"
        standardError("OK: \(endpoint.baseURL.absoluteString) (\(endpoint.source)), library “\(library)”.")
        exit(0)
    } catch {
        standardError("refbin-mcp: \((error as? LocalizedError)?.errorDescription ?? "\(error)")")
        exit(1)
    }
}

do {
    try await RefbinMCPServer.runStdio()
} catch {
    standardError("refbin-mcp: \((error as? LocalizedError)?.errorDescription ?? "\(error)")")
    exit(1)
}
