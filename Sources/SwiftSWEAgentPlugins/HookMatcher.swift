// Copyright (c) 2025 Kilian A. Lieret and Carlos E. Jimenez
// Copyright (c) 2026 Jeongcheol Kim
// Licensed under the MIT License (SPDX-License-Identifier: MIT).

import Foundation

/// Matches hook targets the way Vibe does: a case-insensitive glob, or a full-match regex after `re:`.
public enum HookMatcher {
    public static func matches(pattern: String, name: String) -> Bool {
        if pattern.isEmpty || pattern == "*" { return true }
        if pattern.hasPrefix("re:") {
            let body = String(pattern.dropFirst(3))
            guard let expression = try? NSRegularExpression(pattern: body, options: [.caseInsensitive]) else { return false }
            let range = NSRange(name.startIndex..<name.endIndex, in: name)
            guard let match = expression.firstMatch(in: name, range: range) else { return false }
            return match.range == range
        }
        return glob(pattern, matches: name)
    }

    private static func glob(_ pattern: String, matches name: String) -> Bool {
        let source = pattern.lowercased()
        let target = name.lowercased()
        var patternIndex = source.startIndex
        var targetIndex = target.startIndex
        var backtrackPattern: String.Index?
        var backtrackTarget: String.Index?
        while targetIndex < target.endIndex {
            if patternIndex < source.endIndex, source[patternIndex] == "*" {
                backtrackPattern = patternIndex
                patternIndex = source.index(after: patternIndex)
                backtrackTarget = targetIndex
            } else if patternIndex < source.endIndex, source[patternIndex] == "?" || source[patternIndex] == target[targetIndex] {
                patternIndex = source.index(after: patternIndex)
                targetIndex = target.index(after: targetIndex)
            } else if let star = backtrackPattern, let candidate = backtrackTarget {
                patternIndex = source.index(after: star)
                backtrackTarget = target.index(after: candidate)
                targetIndex = backtrackTarget!
            } else {
                return false
            }
        }
        while patternIndex < source.endIndex, source[patternIndex] == "*" { patternIndex = source.index(after: patternIndex) }
        return patternIndex == source.endIndex
    }
}
