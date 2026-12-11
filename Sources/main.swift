import Foundation

try await runWorkflow(CommandLine.arguments, settings: Settings(ProcessInfo.processInfo.environment), system: .macOS)
