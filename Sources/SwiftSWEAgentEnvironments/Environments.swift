// Copyright (c) 2025 Kilian A. Lieret and Carlos E. Jimenez
// Copyright (c) 2026 Jeongcheol Kim
// Licensed under the MIT License (SPDX-License-Identifier: MIT).

import Foundation
import SwiftSWEAgent

private func executionOutput(_ result: ProcessResult) -> JSONDict {
    ["output": .string(result.output), "returncode": .int(result.returncode), "exception_info": ""]
}

private func executionErrorOutput(_ error: Error) -> JSONDict {
    [
        "output": .string(ProcessRunner.outputForError(error)),
        "returncode": -1,
        "exception_info": .string("An error occurred while executing the command: \(error)"),
        "extra": .object(["exception_type": .string(String(describing: type(of: error))), "exception": .string(String(describing: error))]),
    ]
}

private func serializeConfig(_ config: JSONDict, type: String) -> JSONDict {
    ["info": .object(["config": .object(["environment": .object(config), "environment_type": .string(type)])])]
}

public struct LocalEnvironmentConfig {
    public var cwd = ""
    public var env: [String: String] = [:]
    public var timeout = 30

    public init(_ dict: JSONDict = [:]) {
        cwd = dict.stringValue("cwd")
        env = dict.dictValue("env").compactMapValues(\.string)
        timeout = dict.intValue("timeout", default: 30)
    }

    public var json: JSONDict {
        ["cwd": .string(cwd), "env": .object(env.mapValues(JSONValue.string)), "timeout": .int(timeout)]
    }
}

public final class LocalEnvironment: ExecutionEnvironment {
    public let config: LocalEnvironmentConfig

    public init(config: JSONDict = [:]) {
        self.config = LocalEnvironmentConfig(config)
    }

    public func execute(action: JSONDict, cwd: String = "", timeout: Int? = nil) throws -> JSONDict {
        let command = action["command"]?.string ?? ""
        let workingDirectory = !cwd.isEmpty ? cwd : (!config.cwd.isEmpty ? config.cwd : FileManager.default.currentDirectoryPath)
        var environment = ProcessInfo.processInfo.environment
        environment.merge(config.env) { _, new in new }
        let output: JSONDict
        do {
            output = executionOutput(try ProcessRunner.runShell(command, cwd: workingDirectory, environment: environment, timeout: TimeInterval(timeout ?? config.timeout)))
        } catch {
            output = executionErrorOutput(error)
        }
        return output
    }

    public func templateVars() -> JSONDict {
        recursiveMerge(config.json, PlatformInfo.values, ProcessInfo.processInfo.environment.mapValues(JSONValue.string))
    }

    public func serialize() -> JSONDict {
        serializeConfig(config.json, type: "swiftsweagent.environments.local.LocalEnvironment")
    }
}

private func shellQuoteForProcess(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

public struct DockerEnvironmentConfig {
    public var image: String
    public var cwd = "/"
    public var env: [String: String] = [:]
    public var forwardEnv: [String] = []
    public var timeout = 30
    public var executable = ProcessInfo.processInfo.environment["MSWEA_DOCKER_EXECUTABLE"] ?? "docker"
    public var runArgs = ["--rm"]
    public var containerTimeout = "2h"
    public var pullTimeout = 120
    public var interpreter = ["bash", "-lc"]

    public init(_ dict: JSONDict) {
        image = dict.stringValue("image")
        cwd = dict.stringValue("cwd", default: "/")
        env = dict.dictValue("env").compactMapValues(\.string)
        forwardEnv = dict.stringArrayValue("forward_env")
        timeout = dict.intValue("timeout", default: 30)
        executable = dict.stringValue("executable", default: ProcessInfo.processInfo.environment["MSWEA_DOCKER_EXECUTABLE"] ?? "docker")
        runArgs = dict.stringArrayValue("run_args")
        if runArgs.isEmpty && dict["run_args"] == nil { runArgs = ["--rm"] }
        containerTimeout = dict.stringValue("container_timeout", default: "2h")
        pullTimeout = dict.intValue("pull_timeout", default: 120)
        interpreter = dict.stringArrayValue("interpreter")
        if interpreter.isEmpty && dict["interpreter"] == nil { interpreter = ["bash", "-lc"] }
    }

    public var json: JSONDict {
        [
            "image": .string(image), "cwd": .string(cwd), "env": .object(env.mapValues(JSONValue.string)),
            "forward_env": .array(forwardEnv.map(JSONValue.string)), "timeout": .int(timeout), "executable": .string(executable),
            "run_args": .array(runArgs.map(JSONValue.string)), "container_timeout": .string(containerTimeout),
            "pull_timeout": .int(pullTimeout), "interpreter": .array(interpreter.map(JSONValue.string)),
        ]
    }
}

public final class DockerEnvironment: ExecutionEnvironment {
    public let config: DockerEnvironmentConfig
    public private(set) var containerID: String?

    public init(config: JSONDict) throws {
        self.config = DockerEnvironmentConfig(config)
        try startContainer()
    }

    private func startContainer() throws {
        let name = "swiftsweagent-\(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8))"
        let command = [config.executable, "run", "-d", "--name", name, "-w", config.cwd] + config.runArgs + [config.image, "sleep", config.containerTimeout]
        let errorURL = FileManager.default.temporaryDirectory.appendingPathComponent("swiftsweagent-docker-error-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: errorURL) }
        let shellCommand = command.map(shellQuoteForProcess).joined(separator: " ") + " 2>" + shellQuoteForProcess(errorURL.path)
        let result = try ProcessRunner.runShell(shellCommand, cwd: FileManager.default.currentDirectoryPath, timeout: TimeInterval(config.pullTimeout))
        let errorOutput = (try? String(contentsOfFile: errorURL.path, encoding: .utf8)) ?? ""
        guard result.returncode == 0 else { throw MiniSWEError.processFailed("Failed to start container: \(result.output + errorOutput)") }
        containerID = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func execute(action: JSONDict, cwd: String = "", timeout: Int? = nil) throws -> JSONDict {
        guard let containerID else { throw MiniSWEError.processFailed("Container not started") }
        let commandText = action["command"]?.string ?? ""
        var command = [config.executable, "exec", "-w", cwd.isEmpty ? config.cwd : cwd]
        for key in config.forwardEnv {
            if let value = ProcessInfo.processInfo.environment[key] { command += ["-e", "\(key)=\(value)"] }
        }
        for (key, value) in config.env { command += ["-e", "\(key)=\(value)"] }
        command += [containerID] + config.interpreter + [commandText]
        let output: JSONDict
        do {
            output = executionOutput(try ProcessRunner.run(command, timeout: TimeInterval(timeout ?? config.timeout)))
        } catch {
            output = executionErrorOutput(error)
        }
        return output
    }

    public func cleanup() {
        guard let containerID else { return }
        let shell = "(timeout 60 \(config.executable) stop \(containerID) || \(config.executable) rm -f \(containerID)) >/dev/null 2>&1 &"
        _ = try? ProcessRunner.runShell(shell, cwd: FileManager.default.currentDirectoryPath, timeout: 2)
    }

    public func templateVars() -> JSONDict {
        recursiveMerge(config.json, PlatformInfo.values)
    }

    public func serialize() -> JSONDict {
        serializeConfig(config.json, type: "swiftsweagent.environments.docker.DockerEnvironment")
    }

    deinit { cleanup() }
}

public struct SingularityEnvironmentConfig {
    public var image: String
    public var cwd = "/"
    public var env: [String: String] = [:]
    public var forwardEnv: [String] = []
    public var timeout = 30
    public var executable = ProcessInfo.processInfo.environment["MSWEA_SINGULARITY_EXECUTABLE"] ?? "singularity"
    public var sandboxBuildRetries = 3
    public var globalArgs = ["--quiet"]
    public var execArgs = ["--contain", "--cleanenv", "--fakeroot"]

    public init(_ dict: JSONDict) {
        image = dict.stringValue("image")
        cwd = dict.stringValue("cwd", default: "/")
        env = dict.dictValue("env").compactMapValues(\.string)
        forwardEnv = dict.stringArrayValue("forward_env")
        timeout = dict.intValue("timeout", default: 30)
        executable = dict.stringValue("executable", default: ProcessInfo.processInfo.environment["MSWEA_SINGULARITY_EXECUTABLE"] ?? "singularity")
        sandboxBuildRetries = dict.intValue("sandbox_build_retries", default: 3)
        globalArgs = dict.stringArrayValue("global_args")
        if globalArgs.isEmpty && dict["global_args"] == nil { globalArgs = ["--quiet"] }
        execArgs = dict.stringArrayValue("exec_args")
        if execArgs.isEmpty && dict["exec_args"] == nil { execArgs = ["--contain", "--cleanenv", "--fakeroot"] }
    }

    public var json: JSONDict {
        [
            "image": .string(image), "cwd": .string(cwd), "env": .object(env.mapValues(JSONValue.string)),
            "forward_env": .array(forwardEnv.map(JSONValue.string)), "timeout": .int(timeout), "executable": .string(executable),
            "sandbox_build_retries": .int(sandboxBuildRetries), "global_args": .array(globalArgs.map(JSONValue.string)),
            "exec_args": .array(execArgs.map(JSONValue.string)),
        ]
    }
}

public final class SingularityEnvironment: ExecutionEnvironment {
    public let config: SingularityEnvironmentConfig
    public let sandboxDirectory: String

    public init(config: JSONDict) throws {
        self.config = SingularityEnvironmentConfig(config)
        sandboxDirectory = NSTemporaryDirectory() + "swiftsweagent-\(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8))"
        try buildSandbox()
    }

    private func buildSandbox() throws {
        var lastError: Error?
        for _ in 0..<max(1, config.sandboxBuildRetries) {
            do {
                let result = try ProcessRunner.run([config.executable, "build", "--sandbox", sandboxDirectory, config.image], timeout: 300)
                if result.returncode == 0 { return }
                lastError = MiniSWEError.processFailed(result.output)
            } catch { lastError = error }
            try? FileManager.default.removeItem(atPath: sandboxDirectory)
        }
        throw lastError ?? MiniSWEError.processFailed("Could not build Singularity sandbox")
    }

    public func execute(action: JSONDict, cwd: String = "", timeout: Int? = nil) throws -> JSONDict {
        var command = [config.executable] + config.globalArgs + ["exec"] + config.execArgs
        let workdir = cwd.isEmpty ? config.cwd : cwd
        if !workdir.isEmpty && workdir != "/" { command += ["--pwd", workdir] }
        for key in config.forwardEnv {
            if let value = ProcessInfo.processInfo.environment[key] { command += ["--env", "\(key)=\(value)"] }
        }
        for (key, value) in config.env { command += ["--env", "\(key)=\(value)"] }
        command += ["--writable", sandboxDirectory, "bash", "-c", action["command"]?.string ?? ""]
        let output: JSONDict
        do { output = executionOutput(try ProcessRunner.run(command, timeout: TimeInterval(timeout ?? config.timeout))) }
        catch { output = executionErrorOutput(error) }
        return output
    }

    public func cleanup() { try? FileManager.default.removeItem(atPath: sandboxDirectory) }
    public func templateVars() -> JSONDict { config.json }
    public func serialize() -> JSONDict { serializeConfig(config.json, type: "swiftsweagent.environments.singularity.SingularityEnvironment") }
    deinit { cleanup() }
}

public struct BubblewrapEnvironmentConfig {
    public var cwd = ""
    public var env: [String: String] = [:]
    public var timeout = 30
    public var executable = ProcessInfo.processInfo.environment["MSWEA_BUBBLEWRAP_EXECUTABLE"] ?? "bwrap"
    public var wrapperArgs: [String] = [
        "--unshare-user-try", "--ro-bind", "/usr", "/usr", "--ro-bind", "/bin", "/bin", "--ro-bind", "/lib", "/lib",
        "--ro-bind", "/lib64", "/lib64", "--ro-bind", "/etc", "/etc", "--tmpfs", "/tmp", "--proc", "/proc", "--dev", "/dev",
        "--new-session", "--setenv", "PATH", "/usr/local/bin:/usr/sbin:/usr/bin:/bin",
    ]

    public init(_ dict: JSONDict) {
        cwd = dict.stringValue("cwd")
        env = dict.dictValue("env").compactMapValues(\.string)
        timeout = dict.intValue("timeout", default: 30)
        executable = dict.stringValue("executable", default: ProcessInfo.processInfo.environment["MSWEA_BUBBLEWRAP_EXECUTABLE"] ?? "bwrap")
        if dict["wrapper_args"] != nil { wrapperArgs = dict.stringArrayValue("wrapper_args") }
    }

    public var json: JSONDict {
        ["cwd": .string(cwd), "env": .object(env.mapValues(JSONValue.string)), "timeout": .int(timeout), "executable": .string(executable), "wrapper_args": .array(wrapperArgs.map(JSONValue.string))]
    }
}

public final class BubblewrapEnvironment: ExecutionEnvironment {
    public let config: BubblewrapEnvironmentConfig
    public let workingDirectory: String

    public init(config: JSONDict = [:]) throws {
        self.config = BubblewrapEnvironmentConfig(config)
        workingDirectory = NSTemporaryDirectory() + "swiftsweagent-\(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8))"
        try FileManager.default.createDirectory(atPath: workingDirectory, withIntermediateDirectories: true)
    }

    public func execute(action: JSONDict, cwd: String = "", timeout: Int? = nil) throws -> JSONDict {
        let workdir = !cwd.isEmpty ? cwd : (!config.cwd.isEmpty ? config.cwd : workingDirectory)
        var command = [config.executable] + config.wrapperArgs + ["--bind", workdir, workdir, "--chdir", workdir]
        for (key, value) in config.env { command += ["--setenv", key, value] }
        command += ["bash", "-c", action["command"]?.string ?? ""]
        let output: JSONDict
        do { output = executionOutput(try ProcessRunner.run(command, timeout: TimeInterval(timeout ?? config.timeout))) }
        catch { output = executionErrorOutput(error) }
        return output
    }

    public func cleanup() { try? FileManager.default.removeItem(atPath: workingDirectory) }
    public func templateVars() -> JSONDict { recursiveMerge(config.json, PlatformInfo.values) }
    public func serialize() -> JSONDict { serializeConfig(config.json, type: "swiftsweagent.environments.extra.bubblewrap.BubblewrapEnvironment") }
    deinit { cleanup() }
}

public struct SeatbeltEnvironmentConfig {
    public var cwd = ""
    public var env: [String: String] = [:]
    public var timeout = 30
    public var executable = ProcessInfo.processInfo.environment["MSWEA_SEATBELT_EXECUTABLE"] ?? "/usr/bin/sandbox-exec"
    public var interpreter = ["/bin/bash", "-c"]
    public var writablePaths: [String] = []
    public var profile = ""

    public init(_ dict: JSONDict) {
        cwd = dict.stringValue("cwd")
        env = dict.dictValue("env").compactMapValues(\.string)
        timeout = dict.intValue("timeout", default: 30)
        executable = dict.stringValue("executable", default: ProcessInfo.processInfo.environment["MSWEA_SEATBELT_EXECUTABLE"] ?? "/usr/bin/sandbox-exec")
        interpreter = dict.stringArrayValue("interpreter")
        if interpreter.isEmpty && dict["interpreter"] == nil { interpreter = ["/bin/bash", "-c"] }
        writablePaths = dict.stringArrayValue("writable_paths")
        profile = dict.stringValue("profile")
    }

    public var json: JSONDict {
        ["cwd": .string(cwd), "env": .object(env.mapValues(JSONValue.string)), "timeout": .int(timeout), "executable": .string(executable), "interpreter": .array(interpreter.map(JSONValue.string)), "writable_paths": .array(writablePaths.map(JSONValue.string)), "profile": .string(profile)]
    }
}

public final class SeatbeltEnvironment: ExecutionEnvironment {
    public let config: SeatbeltEnvironmentConfig
    public let workingDirectory: String
    public let tempDirectory: String
    private let baseProfile = """
    (version 1)
    (deny default)
    (allow file-read*)
    (allow process-exec)
    (allow process-fork)
    (allow signal (target same-sandbox))
    (allow process-info* (target same-sandbox))
    (allow sysctl-read)
    (allow network*)
    (allow mach-lookup
      (global-name "com.apple.system.opendirectoryd.libinfo"))
    (allow ipc-posix-sem)
    (allow file-write-data
      (require-all
        (path "/dev/null")
        (vnode-type CHARACTER-DEVICE)))
    """

    public init(config: JSONDict = [:]) throws {
        self.config = SeatbeltEnvironmentConfig(config)
        workingDirectory = NSTemporaryDirectory() + "swiftsweagent-\(UUID().uuidString)"
        tempDirectory = NSTemporaryDirectory() + "swiftsweagent-tmp-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: workingDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: tempDirectory, withIntermediateDirectories: true)
    }

    public func execute(action: JSONDict, cwd: String = "", timeout: Int? = nil) throws -> JSONDict {
        #if !os(macOS)
        throw MiniSWEError.unsupported("SeatbeltEnvironment is only supported on macOS")
        #else
        let logical = NSString(string: !cwd.isEmpty ? cwd : (!config.cwd.isEmpty ? config.cwd : workingDirectory)).expandingTildeInPath
        let resolved = URL(fileURLWithPath: logical).resolvingSymlinksInPath().path
        let roots = writableRoots(cwd: resolved)
        let profile = config.profile.isEmpty ? generatedProfile(roots: roots) : config.profile
        var command = [config.executable, "-p", profile]
        if config.profile.isEmpty {
            for (index, path) in roots.enumerated() { command += ["-D", "WRITABLE_ROOT_\(index)=\(path)"] }
        }
        command += ["--"] + config.interpreter + [action["command"]?.string ?? ""]
        var environment = ProcessInfo.processInfo.environment
        environment["TMPDIR"] = tempDirectory; environment["TMP"] = tempDirectory; environment["TEMP"] = tempDirectory
        environment.merge(config.env) { _, new in new }
        let output: JSONDict
        do { output = executionOutput(try ProcessRunner.run(command, cwd: resolved, environment: environment, timeout: TimeInterval(timeout ?? config.timeout), newSession: true)) }
        catch { output = executionErrorOutput(error) }
        return output
        #endif
    }

    private func generatedProfile(roots: [String]) -> String {
        let rules = roots.enumerated().map { "  (subpath (param \"WRITABLE_ROOT_\($0.offset)\"))" }.joined(separator: "\n")
        return baseProfile + "(allow file-write*\n\(rules)\n)\n"
    }

    private func writableRoots(cwd: String) -> [String] {
        var result: [String] = []
        for path in [cwd, tempDirectory] + config.writablePaths {
            let expanded = NSString(string: path).expandingTildeInPath
            let absolute = expanded.hasPrefix("/") ? expanded : cwd + "/" + expanded
            for candidate in [absolute, URL(fileURLWithPath: absolute).resolvingSymlinksInPath().path] where !result.contains(candidate) {
                result.append(candidate)
            }
        }
        return result
    }

    public func cleanup() {
        try? FileManager.default.removeItem(atPath: workingDirectory)
        try? FileManager.default.removeItem(atPath: tempDirectory)
    }

    public func templateVars() -> JSONDict { recursiveMerge(config.json, PlatformInfo.values) }
    public func serialize() -> JSONDict { serializeConfig(config.json, type: "swiftsweagent.environments.extra.seatbelt.SeatbeltEnvironment") }
    deinit { cleanup() }
}

public final class SwerexDockerEnvironment: ExecutionEnvironment {
    private let docker: DockerEnvironment

    public init(config: JSONDict) throws {
        docker = try DockerEnvironment(config: config)
    }

    public func execute(action: JSONDict, cwd: String = "", timeout: Int? = nil) throws -> JSONDict {
        try docker.execute(action: action, cwd: cwd, timeout: timeout)
    }
    public func templateVars() -> JSONDict { docker.templateVars() }
    public func serialize() -> JSONDict {
        serializeConfig(docker.config.json, type: "swiftsweagent.environments.extra.swerex_docker.SwerexDockerEnvironment")
    }
    public func cleanup() { docker.cleanup() }
}

public final class UnsupportedRemoteEnvironment: ExecutionEnvironment {
    private let typeName: String
    private let config: JSONDict

    public init(typeName: String, config: JSONDict) throws {
        self.typeName = typeName
        self.config = config
        throw MiniSWEError.unsupported("\(typeName) requires a service-specific API adapter that is not available in the Swift port")
    }

    public func execute(action: JSONDict, cwd: String = "", timeout: Int? = nil) throws -> JSONDict {
        throw MiniSWEError.unsupported(typeName)
    }
    public func templateVars() -> JSONDict { recursiveMerge(config, PlatformInfo.values) }
    public func serialize() -> JSONDict { serializeConfig(config, type: typeName) }
}

public enum EnvironmentFactory {
    public static func environment(config input: JSONDict, defaultType: String = "") throws -> ExecutionEnvironment {
        var config = input
        let type = config.removeValue(forKey: "environment_class")?.string ?? defaultType
        switch canonicalName(type) {
        case "local": return LocalEnvironment(config: config)
        case "docker": return try DockerEnvironment(config: config)
        case "singularity": return try SingularityEnvironment(config: config)
        case "bubblewrap": return try BubblewrapEnvironment(config: config)
        case "seatbelt": return try SeatbeltEnvironment(config: config)
        case "swerex_docker": return try SwerexDockerEnvironment(config: config)
        case "swerex_modal": return try UnsupportedRemoteEnvironment(typeName: "swiftsweagent.environments.extra.swerex_modal.SwerexModalEnvironment", config: config)
        case "contree": return try UnsupportedRemoteEnvironment(typeName: "swiftsweagent.environments.extra.contree.ContreeEnvironment", config: config)
        default: throw MiniSWEError.unknownEnvironmentClass(type)
        }
    }

    private static func canonicalName(_ spec: String) -> String {
        if spec.isEmpty { return "local" }
        if spec.contains(".") {
            for name in ["swerex_docker", "swerex_modal", "bubblewrap", "singularity", "seatbelt", "contree", "docker", "local"] where spec.lowercased().contains(name) { return name }
        }
        return spec
    }
}

