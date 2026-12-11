/**
 * [INPUT]: depends on command-line arguments, Foundation, RootImageBuilder, and RootImageInspector
 * [OUTPUT]: provides the rootimage-tool executable entry point and command-line parsing
 * [POS]: the sole CLI dispatcher of tools/rootimage-tool. It writes only under caller-selected input, work, out, and result-adjacent paths.
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */

import Darwin
import Foundation

@main
enum RootImageTool {
    static func main() async {
        do {
            let arguments = Array(CommandLine.arguments.dropFirst())
            guard let command = arguments.first, command != "--help", command != "-h" else {
                print(Self.usage)
                return
            }
            switch command {
            case "build":
                var configuration = BuildConfiguration.defaults()
                try parseBuild(arguments.dropFirst(), into: &configuration)
                try await RootImageBuilder.build(configuration)
            case "inspect":
                var configuration = InspectConfiguration.defaults()
                try parseInspect(arguments.dropFirst(), into: &configuration)
                try await RootImageInspector.inspect(configuration)
            default:
                throw ToolError.usage("unknown command '\(command)'")
            }
        } catch {
            fputs("error: \(error.localizedDescription)\n", stderr)
            if error is ToolError {
                fputs(Self.usage + "\n", stderr)
            }
            exit(1)
        }
    }

    private static func parseBuild(_ arguments: ArraySlice<String>, into configuration: inout BuildConfiguration) throws {
        var index = arguments.startIndex
        while index < arguments.endIndex {
            let argument = arguments[index]
            switch argument {
            case "--force":
                configuration.force = true
            case "--no-download":
                configuration.downloadInput = false
            case "--input":
                configuration.input = try pathValue(arguments, after: &index, option: argument, base: configuration.base)
            case "--output":
                configuration.output = try pathValue(arguments, after: &index, option: argument, base: configuration.base)
            case "--work":
                configuration.work = try pathValue(arguments, after: &index, option: argument, base: configuration.base)
            case "--helper":
                configuration.helper = try pathValue(arguments, after: &index, option: argument, base: configuration.base)
            case "--overlay":
                configuration.overlay = try pathValue(arguments, after: &index, option: argument, base: configuration.base)
            default:
                throw ToolError.usage("unknown build option '\(argument)'")
            }
            index = arguments.index(after: index)
        }
    }

    private static func parseInspect(_ arguments: ArraySlice<String>, into configuration: inout InspectConfiguration) throws {
        var index = arguments.startIndex
        while index < arguments.endIndex {
            let argument = arguments[index]
            switch argument {
            case "--root":
                configuration.root = try pathValue(arguments, after: &index, option: argument, base: configuration.base)
            case "--work":
                configuration.work = try pathValue(arguments, after: &index, option: argument, base: configuration.base)
            case "--helper":
                configuration.helper = try pathValue(arguments, after: &index, option: argument, base: configuration.base)
            default:
                throw ToolError.usage("unknown inspect option '\(argument)'")
            }
            index = arguments.index(after: index)
        }
    }

    private static func pathValue(
        _ arguments: ArraySlice<String>,
        after index: inout ArraySlice<String>.Index,
        option: String,
        base: URL
    ) throws -> URL {
        let valueIndex = arguments.index(after: index)
        guard valueIndex < arguments.endIndex else {
            throw ToolError.usage("\(option) requires a path")
        }
        let value = arguments[valueIndex]
        index = valueIndex
        if value.hasPrefix("/") {
            return URL(fileURLWithPath: value).standardizedFileURL
        }
        return base.appendingPathComponent(value).standardizedFileURL
    }

    private static let usage = """
    usage:
      rootimage-tool build [--force] [--no-download] [--input PATH] [--output PATH] [--work PATH] [--helper PATH] [--overlay PATH]
      rootimage-tool inspect [--root PATH] [--work PATH] [--helper PATH]
    """
}

enum ToolError: LocalizedError {
    case usage(String)

    var errorDescription: String? {
        switch self {
        case let .usage(message):
            message
        }
    }
}
