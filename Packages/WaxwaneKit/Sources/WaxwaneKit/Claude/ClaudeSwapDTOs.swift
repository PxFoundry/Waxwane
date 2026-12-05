import Foundation

/// Decodable mirror of `cswap list --json`. Unknown keys are ignored.
struct CswapListDTO: Decodable {
    var schemaVersion: Int
    var accounts: [CswapAccountDTO]?
}

struct CswapAccountDTO: Decodable {
    var number: Int
    var email: String
    var active: Bool
    var usageStatus: String
    var alias: String?
    var disabled: Bool?
    var plan: Plan?
    var usage: Usage?
    var lastGoodUsage: Usage?
    var usageFetchedAt: String?
    var lastGoodFetchedAt: String?
    var usageError: String?

    struct Plan: Decodable {
        var label: String?
    }

    struct Usage: Decodable {
        var fiveHour: Window?
        var sevenDay: Window?
        var scoped: [ScopedWindow]?
        var spend: Spend?
    }

    struct Window: Decodable {
        var pct: Double?
        var resetsAt: String?
    }

    struct ScopedWindow: Decodable {
        var name: String
        var pct: Double?
        var resetsAt: String?
    }

    struct Spend: Decodable {
        var used: Double?
        var limit: Double?
        var pct: Double?
        var currency: String?
        var resetsAt: String?
    }
}

struct CswapErrorDTO: Decodable {
    struct Body: Decodable {
        var type: String?
        var message: String?
    }
    var error: Body?
}
