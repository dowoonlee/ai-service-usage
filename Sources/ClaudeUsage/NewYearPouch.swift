import Foundation

/// January 2027 event rules. The native preview never credits a real wallet.
enum NewYearPouch {
    enum Phase: Equatable { case upcoming, collecting, redeeming, closed }
    static let seasonStart = "2027-01-01"
    static let collectThrough = "2027-01-31"
    static let redeemThrough = "2027-02-07"
    static let milestones = [(1, 1), (3, 1), (5, 2), (7, 3), (14, 4), (21, 5), (31, 7)]
    static let guarantees = [7, 14, 21]

    static func phase(on day: String) -> Phase {
        if day < seasonStart { return .upcoming }
        if day <= collectThrough { return .collecting }
        if day <= redeemThrough { return .redeeming }
        return .closed
    }

    /// Recover both the live streak and the highest reached milestone after a gap.
    /// Only server-accepted activity days belong in the production input.
    static func progress(activityDays: Set<String>, through day: String) -> (current: Int, best: Int, earned: Int) {
        var current = 0
        var best = 0
        for date in 1...31 {
            let key = String(format: "2027-01-%02d", date)
            guard key <= day else { break }
            // Today can still be completed. Only a fully elapsed inactive day breaks the streak.
            if key == day && !activityDays.contains(key) { break }
            current = activityDays.contains(key) ? current + 1 : 0
            best = max(current, best)
        }
        return (current, best, milestones.filter { $0.0 <= best }.reduce(0) { $0 + $1.1 })
    }

    enum Prize: String, CaseIterable, Identifiable {
        case coin2999, coin3001, coin3072, coin3141
        case coin4999, coin5001, coin5007, coin5120
        case vp2970, vp2997, vp3000, vp3003, vp3030
        case vp4960, vp4997, vp5003, vp5040
        case fallback1152, fallback1199, fallback1201, fallback1248
        case petTicket, premiumTicket, hat, sunrise, knot

        static let smallCoins: [Self] = [.coin2999, .coin3001, .coin3072, .coin3141]
        static let largeCoins: [Self] = [.coin4999, .coin5001, .coin5007, .coin5120]
        static let smallVP: [Self] = [.vp2970, .vp2997, .vp3000, .vp3003, .vp3030]
        static let largeVP: [Self] = [.vp4960, .vp4997, .vp5003, .vp5040]
        static let duplicateCompensation: [Self] = [.fallback1152, .fallback1199, .fallback1201, .fallback1248]
        var id: Self { self }
        var weight: Int {
            switch self {
            // Four equally likely outcomes in each bucket. Bucket totals stay at 32% and 22%.
            case .coin2999, .coin3001, .coin3072, .coin3141: 80
            case .coin4999, .coin5001, .coin5007, .coin5120: 55
            case .vp2970, .vp2997, .vp3000, .vp3003, .vp3030: 40
            case .petTicket: 100
            case .vp4960, .vp4997, .vp5003, .vp5040: 20
            case .premiumTicket: 40
            case .hat: 20
            case .sunrise: 15
            case .knot: 5
            case .fallback1152, .fallback1199, .fallback1201, .fallback1248: 0
            }
        }
        var title: String {
            switch self {
            case .coin2999: "코인 2,999"
            case .coin3001: "코인 3,001"
            case .coin3072: "코인 3,072"
            case .coin3141: "코인 3,141"
            case .coin4999: "코인 4,999"
            case .coin5001: "코인 5,001"
            case .coin5007: "코인 5,007"
            case .coin5120: "코인 5,120"
            case .vp2970: "강화용 VP 2,970"
            case .vp2997: "강화용 VP 2,997"
            case .vp3000: "강화용 VP 3,000"
            case .vp3003: "강화용 VP 3,003"
            case .vp3030: "강화용 VP 3,030"
            case .petTicket: "일반 펫 뽑기권 10장"
            case .vp4960: "강화용 VP 4,960"
            case .vp4997: "강화용 VP 4,997"
            case .vp5003: "강화용 VP 5,003"
            case .vp5040: "강화용 VP 5,040"
            case .premiumTicket: "프리미엄 펫 뽑기권 5장"
            case .hat: "복주머니 머리장식"
            case .sunrise: "새해 일출 카드 배경"
            case .knot: "금빛 매듭 펫 이펙트"
            case .fallback1152: "강화용 VP 1,152"
            case .fallback1199: "강화용 VP 1,199"
            case .fallback1201: "강화용 VP 1,201"
            case .fallback1248: "강화용 VP 1,248"
            }
        }
        var limited: Bool { self == .hat || self == .sunrise || self == .knot }
        var flavorText: String {
            switch self {
            case .coin2999: "range(1, 3000)"
            case .coin3001: "0...3000"
            case .coin3072: "3 KiB allocated"
            case .coin3141: "floor(π × 1000)"
            case .coin4999: "range(1, 5000)"
            case .coin5001: "요청 5,000 · 응답 5,001"
            case .coin5007: "retry #7: success"
            case .coin5120: "5 << 10"
            case .vp2970: "3000 × 0.99"
            case .vp2997: "3000 − 3  // failed tests"
            case .vp3000: "Git loves you 3000"
            case .vp3003: "+3 after review"
            case .vp3030: "3000 × 1.01"
            case .petTicket: "queue += 10"
            case .vp4960: "0x1360"
            case .vp4997: "diff: −3"
            case .vp5003: "retry bonus: +3"
            case .vp5040: "7!"
            case .premiumTicket: "premium queue += 5"
            case .hat: "HEAD → 福"
            case .sunrise: "git switch -c new-year"
            case .knot: "golden-knot.enabled = true"
            case .fallback1152: "already installed · 9 × 128 VP"
            case .fallback1199: "1200 − 1  // dedup"
            case .fallback1201: "1200 + 1  // dedup"
            case .fallback1248: "1200 + 48  // patch"
            }
        }
        var symbol: String {
            switch self {
            case .coin2999, .coin3001, .coin3072, .coin3141,
                 .coin4999, .coin5001, .coin5007, .coin5120: "circle.hexagongrid.fill"
            case .vp2970, .vp2997, .vp3000, .vp3003, .vp3030,
                 .vp4960, .vp4997, .vp5003, .vp5040,
                 .fallback1152, .fallback1199, .fallback1201, .fallback1248: "hammer.fill"
            case .petTicket, .premiumTicket: "ticket.fill"
            case .hat: "gift.fill"
            case .sunrise: "sun.horizon.fill"
            case .knot: "sparkles"
            }
        }
    }

    struct Result: Identifiable {
        let id: Int
        let prize: Prize
        let guaranteed: Bool
    }

    static func draw<R: RandomNumberGenerator>(number: Int, owned: Set<Prize>, using rng: inout R) -> Result {
        func pick(_ pool: [Prize], using rng: inout R) -> Prize {
            var roll = Int.random(in: 0..<pool.reduce(0) { $0 + $1.weight }, using: &rng)
            for prize in pool {
                if roll < prize.weight { return prize }
                roll -= prize.weight
            }
            preconditionFailure("Pool weights are inconsistent")
        }
        let guaranteed = guarantees.contains(number)
        let ordinary = guaranteed ? nil : pick(Prize.allCases.filter { $0.weight > 0 }, using: &rng)
        let prize: Prize
        if let ordinary, !ordinary.limited {
            prize = ordinary
        } else {
            let pool = Prize.allCases.filter { $0.limited && !owned.contains($0) }
            if pool.isEmpty {
                let compensation = Prize.duplicateCompensation
                prize = compensation[Int.random(in: compensation.indices, using: &rng)]
            } else {
                prize = pick(pool, using: &rng)
            }
        }
        return Result(id: number, prize: prize, guaranteed: guaranteed)
    }
}
