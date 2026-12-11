import Foundation

if CommandLine.arguments.dropFirst().first == NuvioWorker.command {
    exit(NuvioWorker.serve() ? 0 : 1)
}

try await runWorkflow(CommandLine.arguments, settings: Settings(ProcessInfo.processInfo.environment), system: .macOS)
