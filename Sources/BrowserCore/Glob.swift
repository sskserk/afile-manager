import Foundation

/// The `*` / `?` matcher shared by 006's Select files pattern and 029's file masks, so the two never
/// drift: `*` any run of characters (none included), `?` exactly one, anything else literal. The whole
/// name must match. Callers lowercase (and normalize) both sides first.
public enum Glob {
    /// Iterative with backtracking to the last `*`: linear in practice, no recursion.
    public static func match(name n: [Character], pattern p: [Character]) -> Bool {
        var i = 0, j = 0
        var star = -1, mark = 0
        while i < n.count {
            if j < p.count, p[j] == "?" || (p[j] != "*" && p[j] == n[i]) {
                i += 1
                j += 1
            } else if j < p.count, p[j] == "*" {
                star = j
                mark = i
                j += 1
            } else if star >= 0 {
                j = star + 1
                mark += 1
                i = mark
            } else {
                return false
            }
        }
        while j < p.count, p[j] == "*" { j += 1 }
        return j == p.count
    }
}
