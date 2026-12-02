import Foundation
import MCP

@main
enum SamplerServer {
    @MainActor
    static func main() async throws {
        let session = SamplerSession()
        let server = Server(
            name: "video-frame-sampler", version: "1.6",
            instructions: "Use open_video with an absolute path, then set_segment, sample_frames and preview. " +
                "This process owns one local editing session. Frame indices start at zero. " +
                "Use export_composite for selected frames; export_frames and export_contact_sheet use the entire segment.",
            capabilities: .init(tools: .init())
        )
        await server.withMethodHandler(ListTools.self) { _ in .init(tools: SamplerTool.allCases.map(\.definition)) }
        await server.withMethodHandler(CallTool.self) { request in
            guard let tool = SamplerTool(rawValue: request.name) else {
                throw MCPError.invalidParams("Unknown tool: \(request.name)")
            }
            return await session.call(tool, arguments: request.arguments ?? [:])
        }
        try await server.start(transport: StdioTransport())
        await server.waitUntilCompleted()
    }
}
