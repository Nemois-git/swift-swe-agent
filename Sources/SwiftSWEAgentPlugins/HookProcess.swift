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

public struct HookProcessResult: Equatable, Sendable {
    public var stdout: String
    public var stderr: String
    public var returncode: Int
    public var timedOut: Bool

    public init(stdout: String, stderr: String, returncode: Int, timedOut: Bool = false) {
        self.stdout = stdout
        self.stderr = stderr
        self.returncode = returncode
        self.timedOut = timedOut
    }
}

/// Runs a hook command in its own session so a timeout takes down everything it started.
public enum HookProcess {
    public static func run(command: String, payload: String, cwd: String, environment: [String: String], timeout: TimeInterval) throws -> HookProcessResult {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("swiftsweagent-hook-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let inputPath = directory.appendingPathComponent("stdin").path
        let outputPath = directory.appendingPathComponent("stdout").path
        let errorPath = directory.appendingPathComponent("stderr").path
        try payload.write(toFile: inputPath, atomically: true, encoding: .utf8)

        let childPID = try spawn(inputPath: inputPath, outputPath: outputPath, errorPath: errorPath, command: command, cwd: cwd, environment: ProcessInfo.processInfo.environment.merging(environment) { _, hook in hook })
        let outcome = wait(for: childPID, timeout: timeout)
        let stdout = (try? String(contentsOfFile: outputPath, encoding: .utf8)) ?? ""
        let stderr = (try? String(contentsOfFile: errorPath, encoding: .utf8)) ?? ""
        guard outcome.reaped, !outcome.timedOut else {
            return HookProcessResult(stdout: stdout, stderr: stderr, returncode: -1, timedOut: outcome.timedOut)
        }
        return HookProcessResult(stdout: stdout, stderr: stderr, returncode: exitCode(outcome.status))
    }

    private static func spawn(inputPath: String, outputPath: String, errorPath: String, command: String, cwd: String, environment: [String: String]) throws -> pid_t {
        let shell = strdup("/bin/sh")
        let flag = strdup("-c")
        let argument = strdup(command)
        var argv: [UnsafeMutablePointer<CChar>?] = [shell, flag, argument, nil]
        let entries = environment.map { strdup("\($0.key)=\($0.value)") }
        var envp: [UnsafeMutablePointer<CChar>?] = entries + [nil]
        defer {
            free(shell)
            free(flag)
            free(argument)
            for entry in entries { free(entry) }
        }

        var childPID: pid_t = -1
        #if os(macOS)
        var spawnError: Int32 = 0
        "/bin/sh".withCString { executable in
            inputPath.withCString { input in
                outputPath.withCString { output in
                    errorPath.withCString { error in
                        cwd.withCString { workingDirectory in
                            var actions: posix_spawn_file_actions_t?
                            posix_spawn_file_actions_init(&actions)
                            defer { posix_spawn_file_actions_destroy(&actions) }
                            posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, input, O_RDONLY, 0)
                            posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, output, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
                            posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, error, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
                            if !cwd.isEmpty { posix_spawn_file_actions_addchdir_np(&actions, workingDirectory) }
                            var attributes: posix_spawnattr_t?
                            posix_spawnattr_init(&attributes)
                            defer { posix_spawnattr_destroy(&attributes) }
                            posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID))
                            spawnError = posix_spawn(&childPID, executable, &actions, &attributes, &argv, &envp)
                        }
                    }
                }
            }
        }
        guard spawnError == 0, childPID > 0 else {
            throw MiniSWEError.processFailed("Could not start hook command: \(String(cString: strerror(spawnError)))")
        }
        #else
        "/bin/sh".withCString { executable in
            inputPath.withCString { input in
                outputPath.withCString { output in
                    errorPath.withCString { error in
                        cwd.withCString { workingDirectory in
                            childPID = fork()
                            guard childPID == 0 else { return }
                            _ = setsid()
                            let inputDescriptor = open(input, O_RDONLY)
                            if inputDescriptor >= 0 {
                                dup2(inputDescriptor, STDIN_FILENO)
                                close(inputDescriptor)
                            }
                            let outputDescriptor = open(output, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
                            if outputDescriptor >= 0 {
                                dup2(outputDescriptor, STDOUT_FILENO)
                                close(outputDescriptor)
                            }
                            let errorDescriptor = open(error, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
                            if errorDescriptor >= 0 {
                                dup2(errorDescriptor, STDERR_FILENO)
                                close(errorDescriptor)
                            }
                            if !cwd.isEmpty { _ = chdir(workingDirectory) }
                            execve(executable, &argv, &envp)
                            _exit(127)
                        }
                    }
                }
            }
        }
        guard childPID > 0 else { throw MiniSWEError.processFailed("Could not fork a hook command") }
        #endif
        return childPID
    }

    private static func wait(for childPID: pid_t, timeout: TimeInterval) -> (status: Int32, timedOut: Bool, reaped: Bool) {
        let timeoutMilliseconds = max(1, Int(timeout * 1000))
        var elapsed = 0
        var status: Int32 = 0
        while true {
            let result = waitpid(childPID, &status, WNOHANG)
            if result == childPID { return (status, false, true) }
            if result < 0 {
                if errno == EINTR { continue }
                return (status, false, false)
            }
            if elapsed >= timeoutMilliseconds {
                kill(-childPID, SIGKILL)
                return (status, true, reap(childPID, status: &status))
            }
            usleep(10_000)
            elapsed += 10
        }
    }

    /// Reaps a killed child within a bound, so an unkillable process cannot hang the agent.
    private static func reap(_ childPID: pid_t, status: inout Int32) -> Bool {
        var elapsed = 0
        while elapsed < 2_000 {
            let result = waitpid(childPID, &status, WNOHANG)
            if result == childPID { return true }
            if result < 0, errno != EINTR { return false }
            usleep(10_000)
            elapsed += 10
        }
        return false
    }

    private static func exitCode(_ status: Int32) -> Int {
        if status & 0x7f == 0 { return Int((status >> 8) & 0xff) }
        return -Int(status & 0x7f)
    }
}
