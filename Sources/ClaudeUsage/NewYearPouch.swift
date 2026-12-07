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
        case vp3000, petTicket, vp5000, premiumTicket, hat, sunrise, knot, duplicateVP

        static let smallCoins: [Self] = [.coin2999, .coin3001, .coin3072, .coin3141]
        static let largeCoins: [Self] = [.coin4999, .coin5001, .coin5007, .coin5120]
        var id: Self { self }
        var weight: Int {
            switch self {
            // Four equally likely outcomes in each bucket. Bucket totals stay at 32% and 22%.
            case .coin2999, .coin3001, .coin3072, .coin3141: 80
            case .coin4999, .coin5001, .coin5007, .coin5120: 55
            case .vp3000: 200
            case .petTicket: 100
            case .vp5000: 80
            case .premiumTicket: 40
            case .hat: 20
            case .sunrise: 15
            case .knot: 5
            case .duplicateVP: 0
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
            case .vp3000: "강화용 VP 3,000"
            case .petTicket: "일반 펫 뽑기권 10장"
            case .vp5000: "강화용 VP 5,000"
            case .premiumTicket: "프리미엄 펫 뽑기권 5장"
            case .hat: "복주머니 머리장식"
            case .sunrise: "새해 일출 카드 배경"
            case .knot: "금빛 매듭 펫 이펙트"
            case .duplicateVP: "강화용 VP 1,200"
            }
        }
        var limited: Bool { self == .hat || self == .sunrise || self == .knot }
        var flavorText: String {
            switch self {
            case .coin2999: "range(1, 3000). 마지막 숫자는 언제나 범위 밖입니다."
            case .coin3001: "0부터 3000까지 셌더니 하나 더 들어갔습니다."
            case .coin3072: "3 KiB만큼 할당했습니다. 오늘의 단위는 바이트 대신 코인입니다."
            case .coin3141: "π에서 소수점을 뺐습니다. 나머지 자릿수는 무한이라 생략합니다."
            case .coin4999: "range(1, 5000)으로 지급했습니다. 마지막 숫자는 미포함입니다."
            case .coin5001: "5,000개를 요청했더니 AI가 하나 더 줬습니다. 잔액까지 검증했습니다."
            case .coin5007: "재시도마다 1코인. 일곱 번 만에 빌드가 통과했습니다."
            case .coin5120: "5 KiB로 잡았습니다. 지갑에도 1 KiB는 1,024입니다."
            case .vp3000: "강화용 VP를 배포했습니다. 랭킹 환경에는 반영되지 않습니다."
            case .petTicket: "뽑기 요청 10건을 큐에 넣었습니다. 이제 실행만 누르세요."
            case .vp5000: "VP는 빌드에 성공했습니다. 펫 강화까지 보장하진 않습니다."
            case .premiumTicket: "프리미엄 빌드 5회분. 어떤 펫이 나올지는 실행해봐야 압니다."
            case .hat: "복을 머리에 올렸습니다. 포춘 캐시 적중."
            case .sunrise: "새해 일출이 배포됐습니다. 이번 변경은 화면에 바로 반영됩니다."
            case .knot: "금빛 매듭을 펫에 연결했습니다. 의존성은 필요 없습니다."
            case .duplicateVP: "한정 아이템 3종이 이미 설치돼 있어, 중복 대신 VP로 지급했습니다."
            }
        }
        var symbol: String {
            switch self {
            case .coin2999, .coin3001, .coin3072, .coin3141,
                 .coin4999, .coin5001, .coin5007, .coin5120: "circle.hexagongrid.fill"
            case .vp3000, .vp5000, .duplicateVP: "hammer.fill"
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
            prize = pool.isEmpty ? .duplicateVP : pick(pool, using: &rng)
        }
        return Result(id: number, prize: prize, guaranteed: guaranteed)
    }
}
