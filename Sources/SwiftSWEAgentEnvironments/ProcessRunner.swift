// Copyright (c) 2025 Kilian A. Lieret and Carlos E. Jimenez
// Copyright (c) 2026 Jeongcheol Kim
// Licensed under the MIT License (SPDX-License-Identifier: MIT).

import Foundation
import SwiftSWEAgent
#if os(Linux)
import Glibc
#else
import Darwin
#endif

public struct ProcessResult: Equatable, Sendable {
    public var output: String
    public var returncode: Int

    public init(output: String, returncode: Int) {
        self.output = output
        self.returncode = returncode
    }
}

public struct ProcessExecutionError: Error, Equatable, CustomStringConvertible {
    public var command: [String]
    public var output: String
    public var timedOut: Bool
    public var message: String

    public var description: String { message }
}

public enum ProcessRunner {
    public static func runShell(_ command: String, cwd: String, environment: [String: String]? = nil, timeout: TimeInterval) throws -> ProcessResult {
        let outputURL = FileManager.default.temporaryDirectory.appendingPathComponent("swiftsweagent-output-\(UUID().uuidString)")
        let shellName = strdup("bash")
        let shellFlag = strdup("-c")
        let commandCopy = strdup(command)
        var argv: [UnsafeMutablePointer<CChar>?] = [shellName, shellFlag, commandCopy, nil]
        let mergedEnvironment = environment ?? ProcessInfo.processInfo.environment
        let environmentCopies = mergedEnvironment.map { strdup("\($0.key)=\($0.value)") }
        var envp: [UnsafeMutablePointer<CChar>?] = environmentCopies + [nil]

        let result = try spawnAndWait(
            executable: "/bin/bash",
            argv: &argv,
            envp: &envp,
            cwd: cwd,
            outputPath: outputURL.path,
            timeout: timeout,
            commandForError: ["/bin/bash", "-c", command],
            newSession: true,
            cleanup: {
                free(shellName)
                free(shellFlag)
                free(commandCopy)
                for pointer in environmentCopies { free(pointer) }
            }
        )
        return result
    }

    public static func run(_ command: [String], cwd: String? = nil, environment: [String: String]? = nil, timeout: TimeInterval, newSession: Bool = false) throws -> ProcessResult {
        guard !command.isEmpty else { throw MiniSWEError.processFailed("empty command") }
        let mergedEnvironment = environment ?? ProcessInfo.processInfo.environment
        let executablePath = try resolveExecutable(command[0], environment: mergedEnvironment)
        let outputURL = FileManager.default.temporaryDirectory.appendingPathComponent("swiftsweagent-output-\(UUID().uuidString)")

        let executableCopy = strdup(executablePath)
        let argumentCopies = command.map { strdup($0) }
        var argv: [UnsafeMutablePointer<CChar>?] = argumentCopies + [nil]
        let environmentCopies = mergedEnvironment.map { strdup("\($0.key)=\($0.value)") }
        var envp: [UnsafeMutablePointer<CChar>?] = environmentCopies + [nil]

        return try spawnAndWait(
            executable: executablePath,
            argv: &argv,
            envp: &envp,
            cwd: cwd ?? "",
            outputPath: outputURL.path,
            timeout: timeout,
            commandForError: command,
            newSession: newSession,
            cleanup: {
                free(executableCopy)
                for pointer in argumentCopies { free(pointer) }
                for pointer in environmentCopies { free(pointer) }
            }
        )
    }

    private static func spawnAndWait(
        executable: String,
        argv: inout [UnsafeMutablePointer<CChar>?],
        envp: inout [UnsafeMutablePointer<CChar>?],
        cwd: String,
        outputPath: String,
        timeout: TimeInterval,
        commandForError: [String],
        newSession: Bool,
        cleanup: () -> Void
    ) throws -> ProcessResult {
        var childPID: pid_t = -1
        #if os(macOS)
        if !cwd.isEmpty {
            var directoryStatus = stat()
            if stat(cwd, &directoryStatus) != 0 || (directoryStatus.st_mode & S_IFMT) != S_IFDIR || access(cwd, X_OK) != 0 {
                let message = "swiftsweagent: failed to change working directory\n"
                cleanup()
                return ProcessResult(output: message, returncode: 126)
            }
        }
        var spawnError: Int32 = 0
        executable.withCString { executablePath in
            outputPath.withCString { output in
                cwd.withCString { workingDirectory in
                    var actions: posix_spawn_file_actions_t?
                    posix_spawn_file_actions_init(&actions)
                    defer { posix_spawn_file_actions_destroy(&actions) }
                    let descriptor = open(output, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
                    if descriptor >= 0 {
                        posix_spawn_file_actions_adddup2(&actions, descriptor, STDOUT_FILENO)
                        posix_spawn_file_actions_adddup2(&actions, descriptor, STDERR_FILENO)
                        posix_spawn_file_actions_addclose(&actions, descriptor)
                    }
                    if !cwd.isEmpty {
                        posix_spawn_file_actions_addchdir_np(&actions, workingDirectory)
                    }
                    var attributes: posix_spawnattr_t?
                    posix_spawnattr_init(&attributes)
                    defer { posix_spawnattr_destroy(&attributes) }
                    var flags: Int16 = 0
                    if newSession { flags |= Int16(POSIX_SPAWN_SETSID) }
                    posix_spawnattr_setflags(&attributes, flags)
                    spawnError = posix_spawn(&childPID, executablePath, &actions, &attributes, &argv, &envp)
                    if descriptor >= 0 { close(descriptor) }
                }
            }
        }
        cleanup()
        guard spawnError == 0, childPID > 0 else {
            try? FileManager.default.removeItem(atPath: outputPath)
            throw MiniSWEError.processFailed("posix_spawn failed: \(String(cString: strerror(spawnError)))")
        }
        #else
        executable.withCString { executablePath in
            outputPath.withCString { output in
                cwd.withCString { workingDirectory in
                    childPID = fork()
                    if childPID == 0 {
                        if newSession { _ = setsid() }
                        let descriptor = open(output, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
                        if descriptor >= 0 {
                            dup2(descriptor, STDOUT_FILENO)
                            dup2(descriptor, STDERR_FILENO)
                            close(descriptor)
                        }
                        if !cwd.isEmpty, chdir(workingDirectory) != 0 {
                            let message = "swiftsweagent: failed to change working directory\n"
                            message.withCString { _ = write(STDERR_FILENO, $0, strlen($0)) }
                            _exit(126)
                        }
                        execve(executablePath, &argv, &envp)
                        _exit(127)
                    }
                }
            }
        }
        cleanup()
        guard childPID > 0 else { throw MiniSWEError.processFailed("fork failed") }
        #endif

        let timeoutMilliseconds = max(1, Int(timeout * 1000))
        var elapsed = 0
        var status: Int32 = 0
        var timedOut = false
        while true {
            let result = waitpid(childPID, &status, WNOHANG)
            if result == childPID { break }
            if result < 0 { break }
            if elapsed >= timeoutMilliseconds {
                kill(newSession ? -childPID : childPID, SIGKILL)
                _ = waitpid(childPID, &status, 0)
                timedOut = true
                break
            }
            usleep(10_000)
            elapsed += 10
        }

        let output = (try? String(contentsOfFile: outputPath, encoding: .utf8)) ?? ""
        try? FileManager.default.removeItem(atPath: outputPath)
        if timedOut {
            throw ProcessExecutionError(command: commandForError, output: output, timedOut: true, message: "Command timed out after \(Int(timeout)) seconds")
        }
        let returncode: Int
        if status & 0x7f == 0 {
            returncode = Int((status >> 8) & 0xff)
        } else {
            returncode = -Int(status & 0x7f)
        }
        return ProcessResult(output: output, returncode: returncode)
    }

    private static func resolveExecutable(_ executable: String, environment: [String: String]) throws -> String {
        if executable.contains("/") { return executable }
        for directory in (environment["PATH"] ?? "/usr/local/bin:/usr/bin:/bin").split(separator: ":") {
            let candidate = String(directory) + "/" + executable
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        throw MiniSWEError.processFailed("Executable not found in PATH: \(executable)")
    }

    public static func outputForError(_ error: Error) -> String {
        if let error = error as? ProcessExecutionError { return error.output }
        return ""
    }
}
