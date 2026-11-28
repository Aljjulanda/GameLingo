import Foundation

struct VerifiedGameAlias: Codable, Equatable {
    var alias: String, canonical: String, evidence: String
    static func validatedMap(_ entries: [Self]) throws -> [String:String] {
        guard entries.count <= 64, Set(entries.map(\.alias)).count == entries.count else { throw PackFailure.invalid }
        let aliases = Set(entries.map(\.alias))
        guard entries.allSatisfy({ UserDataFile.validGame($0.alias) && UserDataFile.validGame($0.canonical) && $0.alias != "general" && $0.canonical != "general" && $0.alias != $0.canonical && !aliases.contains($0.canonical) && !$0.evidence.isEmpty && $0.evidence.count <= 200 }) else { throw PackFailure.invalid }
        return Dictionary(uniqueKeysWithValues:entries.map { ($0.alias,$0.canonical) })
    }
}
