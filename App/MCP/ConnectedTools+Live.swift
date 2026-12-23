import Darwin
import Foundation
import HaloCore
import HaloModels

extension ConnectedTools {
    /// Connected tools as the app runs them: the login keychain, the browser, HTTPS and programs of this Mac.
    /// - Parameter library: the folder of the open library, which no program may read.
    static func live(egress: ModelEgressPolicy, bundleIdentifier: String, library: URL) -> ConnectedTools {
        ConnectedTools(
            egress: egress,
            reach: .init(
                secrets: MCPKeychain(bundleIdentifier: bundleIdentifier), signIn: MCPSignIn(egress: egress),
                http: { MCPHTTPTransport(address: $0, token: $1, egress: egress) },
                program: { program($0, variables: $1, egress: egress, library: library) }))
    }

    #if HALO_APP_STORE
        /// The store's sandbox starts no programs, and the function that takes Halo's permissions from one is private to
        /// macOS, so none of that code is in the store edition. Settings does not offer programs there either.
        private static func program(
            _ server: MCPServerRecord, variables: [MCPSecret.Variable], egress: ModelEgressPolicy, library: URL
        ) -> any MCPTransport { NoPrograms() }

        private nonisolated struct NoPrograms: MCPTransport {
            func exchange<Value: Sendable>(
                _ message: MCPOutgoing, headers: [String: String],
                read: @escaping @Sendable (MCPAnswer) async throws -> Value
            ) async throws -> Value { throw MCPFailure.notStarted }
            func respond(_ body: Data, headers: [String: String]) async {}
            func close(headers: [String: String]) async {}
        }
    #else
        private static func program(
            _ server: MCPServerRecord, variables: [MCPSecret.Variable], egress: ModelEgressPolicy, library: URL
        ) -> any MCPTransport {
            let environment = MCPProgramPlan.environment(
                owner: Dictionary(variables.map { ($0.name, $0.value) }) { _, last in last },
                inherited: ProcessInfo.processInfo.environment,
                folder: (server.address as NSString).deletingLastPathComponent)
            // Halo's whole folder, with its models and recovery file, and not only the library in it.
            let store = library.lastPathComponent == "HaloData.noindex" ? library.deletingLastPathComponent() : library
            let closed = MCPProgramPlan.closedFolders(
                store: store.path(percentEncoded: false), home: NSHomeDirectory()
            ).map(resolved)
            return MCPProgram(egress: egress) { events in
                guard
                    ConnectedToolsOffer.programs(
                        macOS: ProcessInfo.processInfo.operatingSystemVersion.majorVersion)
                else { throw MCPFailure.notStarted }
                return try MCPChild(
                    program: server.address, arguments: server.arguments, environment: environment,
                    profile: MCPProgramPlan.sandboxProfile(closed: closed), events: events)
            }
        }
    #endif

    /// The path as the kernel sees it: a rule over a link would close nothing. A folder that is not there yet keeps
    /// its name below the part that is.
    nonisolated static func resolved(_ path: String) -> String {
        var path = path
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        if let real = realpath(path, nil) {
            defer { free(real) }
            return String(cString: real)
        }
        let parent = (path as NSString).deletingLastPathComponent
        guard parent != path, !parent.isEmpty else { return path }
        return (resolved(parent) as NSString).appendingPathComponent((path as NSString).lastPathComponent)
    }
}
