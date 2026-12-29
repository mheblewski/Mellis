import Foundation

/// How wide the "Teraz" chips (IOB, COB, basal) are. Only two looks, so a difference never reads as an accident: all
/// equal while each content fits its share with room to spare, otherwise the long one clearly wider, with room inside,
/// and the others equal to each other. No chip ever gets less than its content needs while the row can give it.
public enum DashboardChipWidths {
    /// The room a chip's content should have on top of what it needs, not to look squeezed.
    static let breathingRoom = 16.0
    /// A wider chip takes at least this part of the row: a few points more would look like a mistake.
    static let wideShare = 0.40

    /// The least room the row needs for its look: the wide chips their content, the others each what the longest of them
    /// needs (they stay equal). Less than this and a short chip would be cut ("1,9…"), so the row is not taken.
    public static func minimumTotal(needs: [Double], free: Double) -> Double {
        guard !needs.isEmpty else { return 0 }
        let equal = free / Double(needs.count)
        let isWide = needs.map { $0 + breathingRoom > equal }
        guard isWide.contains(true) else { return needs.reduce(0, +) }
        let wide = zip(needs, isWide).filter(\.1).map(\.0)
        let narrow = zip(needs, isWide).filter { !$0.1 }.map(\.0)
        return wide.reduce(0, +) + (narrow.max() ?? 0) * Double(narrow.count)
    }

    /// The row's ideal width without knowing the room (what ViewThatFits asks for): grown until the look fits itself.
    public static func idealTotal(needs: [Double]) -> Double {
        var total = needs.reduce(0, +)
        for _ in 0..<3 { total = max(total, minimumTotal(needs: needs, free: total)) }
        return total
    }

    public static func widths(needs: [Double], free: Double) -> [Double] {
        guard !needs.isEmpty else { return [] }
        let equal = free / Double(needs.count)
        let isWide = needs.map { $0 + breathingRoom > equal }
        guard isWide.contains(true) else { return needs.map { _ in equal } }

        let wants = needs.map { max($0 + breathingRoom, free * wideShare) }
        let wideNeeds = zip(needs, isWide).filter(\.1).map(\.0).reduce(0, +)
        let wideWants = zip(wants, isWide).filter(\.1).map(\.0).reduce(0, +)
        let narrowNeeds = zip(needs, isWide).filter { !$0.1 }.map(\.0)
        let narrowCount = Double(narrowNeeds.count)
        // The others keep what the longest of them needs; the wide ones get their room from what is left.
        let forWide = free - (narrowNeeds.max() ?? 0) * narrowCount
        let extra = wideWants > wideNeeds ? (forWide - wideNeeds) / (wideWants - wideNeeds) : 0
        let portion = min(max(extra, 0), 1)
        let wide = zip(needs, wants).map { $0 + ($1 - $0) * portion }
        let wideTotal = zip(wide, isWide).filter(\.1).map(\.0).reduce(0, +)
        let narrow = narrowCount > 0 ? (free - wideTotal) / narrowCount : 0
        // Too little room for equal short chips: each gets at least its own content, the wide ones the rest.
        if let longest = narrowNeeds.max(), narrow < longest {
            let rest = free - narrowNeeds.reduce(0, +)
            return needs.indices.map { isWide[$0] ? rest * needs[$0] / wideNeeds : needs[$0] }
        }
        return needs.indices.map { isWide[$0] ? wide[$0] : narrow }
    }
}
