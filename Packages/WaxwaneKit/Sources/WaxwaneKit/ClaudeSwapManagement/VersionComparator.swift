import Foundation

/// Compares PEP 440-style versions such as `1.2.0`, `2.0.0rc1`, `1.3.0b2` and `1.3.0.dev1`.
public enum VersionComparator {
    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        parse(candidate) > parse(current)
    }

    private struct Version: Comparable {
        var release: [Int]
        /// `.dev` 0, `a` 1, `b` 2, `rc` 3, final 4, `.post` 5.
        var stage: Int
        var stageNumber: Int

        static func < (lhs: Version, rhs: Version) -> Bool {
            let count = max(lhs.release.count, rhs.release.count)
            for i in 0..<count {
                let l = i < lhs.release.count ? lhs.release[i] : 0
                let r = i < rhs.release.count ? rhs.release[i] : 0
                if l != r { return l < r }
            }
            if lhs.stage != rhs.stage { return lhs.stage < rhs.stage }
            return lhs.stageNumber < rhs.stageNumber
        }

        static func == (lhs: Version, rhs: Version) -> Bool { !(lhs < rhs) && !(rhs < lhs) }
    }

    private static func parse(_ text: String) -> Version {
        var chars = Substring(text.trimmingCharacters(in: .whitespaces).lowercased())
        if chars.hasPrefix("v") { chars = chars.dropFirst() }

        var release: [Int] = []
        while let number = takeInt(&chars) {
            release.append(number)
            if chars.first == ".", chars.dropFirst().first?.isASCII == true, chars.dropFirst().first?.isNumber == true {
                chars = chars.dropFirst()
            } else {
                break
            }
        }

        while let first = chars.first, [".", "-", "_"].contains(first) { chars = chars.dropFirst() }
        let label = String(chars.prefix { $0.isLetter })
        chars = chars.dropFirst(label.count)
        while let first = chars.first, [".", "-", "_"].contains(first) { chars = chars.dropFirst() }
        let number = takeInt(&chars) ?? 0

        let stage: Int
        switch label {
        case "dev": stage = 0
        case "a", "alpha": stage = 1
        case "b", "beta": stage = 2
        case "rc", "c", "pre", "preview": stage = 3
        case "post", "rev", "r": stage = 5
        default: stage = 4
        }
        return Version(release: release, stage: stage, stageNumber: stage == 4 ? 0 : number)
    }

    private static func takeInt(_ chars: inout Substring) -> Int? {
        let digits = chars.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty else { return nil }
        chars = chars.dropFirst(digits.count)
        return Int(digits)
    }
}
