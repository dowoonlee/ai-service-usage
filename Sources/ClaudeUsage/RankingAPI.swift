import Foundation
import CryptoKit

/// 글로벌 랭킹 보드용 Supabase 클라이언트.
///
/// 인증 모델은 `UsageAPI`/`CursorAPI`와 다름 — Supabase anon key + per-install HMAC 키
/// 조합. 옵트인 시점에 서버 register → recovery code + HMAC 키 발급, 이후 모든 submit은
/// payload를 HMAC-SHA256으로 서명. 어뷰징의 1차 방어선이지만 클라이언트 patch에는 무력 —
/// 서버측 시간 비례 하드캡(elapsed × max_natural_rate × margin)이 실제 방어선.
///
/// Info.plist 키:
///   - `SupabaseURL`        — 프로젝트 URL (e.g. https://xxx.supabase.co)
///   - `SupabaseAnonKey`    — anon 공개 키 (브라우저 노출 OK, Row Level Security가 권한 통제)
///   - `PrivacyPolicyURL`   — 옵트인 동의 화면에서 노출할 처리방침 URL
///
/// 위 3개가 모두 비어 있으면 `isConfigured == false` → UI는 "이 빌드는 랭킹 미지원" 안내만.
actor RankingAPI {
    static let shared = RankingAPI()

    static var baseURL: URL? {
        guard var s = Bundle.main.object(forInfoDictionaryKey: "SupabaseURL") as? String,
              !s.isEmpty else { return nil }
        // Data API URL을 통째로 박은 경우(끝에 `/rest/v1/` 붙음) 자동 정규화 —
        // sanity_check_ranking.sh와 동일 로직. 사용자 실수 방어.
        if s.hasSuffix("/") { s.removeLast() }
        if s.hasSuffix("/rest/v1") { s.removeLast("/rest/v1".count) }
        if s.hasSuffix("/") { s.removeLast() }
        return URL(string: s)
    }
    static var anonKey: String? {
        let s = Bundle.main.object(forInfoDictionaryKey: "SupabaseAnonKey") as? String
        return (s?.isEmpty == false) ? s : nil
    }
    static var privacyPolicyURL: URL? {
        guard let s = Bundle.main.object(forInfoDictionaryKey: "PrivacyPolicyURL") as? String,
              !s.isEmpty else { return nil }
        return URL(string: s)
    }
    static var isConfigured: Bool { baseURL != nil && anonKey != nil }

    /// 버전 텔레메트리 — submit 시 서버로 전송. dev 실행(번들 없음)은 nil.
    static var appVersion: String? {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }
    /// macOS major.minor.patch (예: "14.4.1"). build 번호는 분포 over-fragment 방지 위해 제외.
    static var osVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    // MARK: - Models

    struct RegisterRequest: Encodable {
        let deviceId: String
        let nickname: String
        let githubLogin: String?
        let githubUserId: Int?
        // initialCoins 폐기 — 신규 등록은 항상 서버 total_coins=0부터. 과거 누적값 한방 인정이
        // submit cap을 우회하는 farming 통로였음. 옵트인 이후 사용량만 submitDelta로 누적.
        let profileJson: ProfileState?
    }
    struct RegisterResponse: Decodable {
        let hmacKey: String
        let recoveryCode: String
        let nickname: String
    }

    struct SubmitPayload: Encodable {
        let deviceId: String
        let delta: Int
        let prevTotal: Int
        let ts: Int64
    }
    struct SubmitRequest: Encodable {
        let payload: SubmitPayload
        let signature: String
        /// payload 외부 — HMAC 서명 대상 아님. 변조 위험 작아 display data로 수용.
        let profileJson: ProfileState?
        /// 클라이언트 버전 텔레메트리 (서명 대상 밖). 서버가 users.app_version/os_version에 저장.
        /// dev 실행(번들 없음)·delete 경로는 nil.
        let appVersion: String?
        let osVersion: String?
    }
    struct SubmitResponse: Decodable {
        let accepted: Bool
        let totalCoins: Int
        let rejectReason: String?
    }

    struct LeaderboardEntry: Decodable, Identifiable, Sendable {
        let rank: Int
        let nickname: String
        let totalCoins: Int
        let githubLogin: String?
        /// 트레이너 카드 + stats — 보드 행/팝오버 렌더링 입력. 미옵트인/구버전 사용자는 nil.
        let profileJson: ProfileState?
        /// 누적 금/은/동 메달 — 서버 `monthly_winners` 집계. 구버전 서버는 미반환 → nil.
        let medals: MedalTally?
        var id: Int { rank }
    }
    struct LeaderboardResponse: Decodable {
        let entries: [LeaderboardEntry]
        let myRank: Int?
        let myTotalCoins: Int?
        /// 본인 누적 메달 — 보드에 없어도(이번 달 0 VP) deviceId로 집계해 내려준다. 구버전 서버 nil.
        let myMedals: MedalTally?
        let total: Int
        /// "monthly" — 현재 운영 중인 보드 종류. 추후 weekly/all-time 추가 시 확장.
        let period: String?
        /// 다음 리셋 시각 (UTC ISO 8601). 보드 헤더의 "리셋까지" 카운트다운 표시용.
        let periodResetAt: Date?
        /// 직전 달 명예의 전당 — Top 3 동결 기록.
        let previousMonth: PreviousMonth?
        /// 본인의 미수령 보상 — 옵트인 + 이전 달 Top 3 진입 시 1개 row.
        let pendingReward: PendingReward?
        /// 본인의 미수령 RP 보상 — 랭킹 순위 정산(월간/주간). coins와 별도 원장. 구버전 서버 nil.
        let pendingRpReward: PendingRpReward?
        /// 본인의 미수령 통합 보상(ops grant) — RP·코인 공용. currency로 원장 분기. 구버전 서버 nil.
        let pendingGrant: PendingGrant?
        /// 호출자의 현재 테넌트 slug — 배지 표시용. 익명/미등록·구버전 서버는 nil("public" 취급).
        let tenant: String?
        /// 소속 재인증 기한. nil이면 요구 없음. sync에만 실었을 때 랭킹 창을 열어도 최대 10분간
        /// 배너가 안 뜨는 문제가 있어 leaderboard에도 싣는다.
        let reverifyDueAt: Date?
    }

    struct PreviousMonth: Decodable, Sendable {
        let period: String                  // "YYYY-MM"
        /// 요청자가 이 시상대 우승자면 그 rank(1/2/3), 아니면 nil. "내 칸 한마디 등록" 판정용.
        /// 구버전 서버는 미반환 → nil.
        let myRank: Int?
        let entries: [PreviousMonthEntry]
    }

    struct PreviousMonthEntry: Decodable, Identifiable, Sendable {
        let rank: Int
        let nickname: String
        let totalCoins: Int                 // 직전 달 최종 VP
        let githubLogin: String?
        let profileJson: ProfileState?
        let rewardCoins: Int
        /// 월간 순위 RP 보상 (rp_rewards 원장 금액). RP 정산 전 period/구버전 서버는 nil.
        let rewardRp: Int?
        /// 우승자가 등록한 시상대 한마디. 미등록/구버전 서버는 nil.
        let message: String?
        var id: Int { rank }
    }

    struct PendingReward: Decodable, Sendable {
        let period: String                  // "YYYY-MM"
        let rank: Int                       // 1/2/3
        let coins: Int                      // 보상 코인
        /// dedup key — "YYYY-MM.rank" 형식. Settings.claimedPodiumPeriods에 매칭.
        var dedupKey: String { "\(period).\(rank)" }
    }

    struct PendingRpReward: Decodable, Sendable {
        let period: String                  // 월간 "YYYY-MM" / 주간 "IYYY-Www"
        let periodType: String              // "monthly" | "weekly"
        let rank: Int                       // 전체 순위 (1~)
        let rp: Int                         // 보상 RP
        /// dedup key — "type.period.rank" 형식. Settings.claimedRpRewards에 매칭.
        var dedupKey: String { "\(periodType).\(period).\(rank)" }
    }

    /// 통합 ops 보상 — 운영이 RP·코인을 임의 인원에게 지급하는 per-device 원장(reward_grants).
    /// podium/정산/메달과 무관 — 부작용 없이 currency로 원장만 골라 적립.
    struct PendingGrant: Decodable, Sendable {
        let currency: String                // "rp" | "coin"
        let amount: Int                     // 지급액
        let grantKey: String                // dedup 키 = claim 서명의 period 슬롯
        /// dedup key — grant_key 자체(캠페인/사유 슬러그, device당 UNIQUE). Settings.claimedGrants에 매칭.
        var dedupKey: String { grantKey }
    }

    /// claim 응답 유실 복구용 재시도 디스크립터 (#191) — claim 호출 "전에"
    /// `Settings.pendingClaimRetries`에 기록하고 수령 확정 후 제거한다. 서버가 claimed_at을
    /// 기록했는데 응답이 유실되면(타임아웃 등) leaderboard의 pending 목록에서 빠져 재시도 근거가
    /// 사라지므로, 이 디스크립터가 유일한 복구 경로다. 서버 claim은 이미 수령된 row에
    /// alreadyClaimed=true로 idempotent 응답하므로 같은 파라미터 재-claim은 언제나 안전하다.
    /// (coins podium은 credit-먼저 + 로컬 dedup 패턴이라 유실돼도 다음 cycle 재시도됨 — 대상 아님.)
    struct PendingClaimRetry: Codable, Equatable, Sendable {
        let rewardType: String      // "rp" | "grant"
        let period: String          // rp: 정산 period / grant: grantKey (claim 서명의 period 슬롯)
        let rank: Int               // rp: 순위 / grant: 1 (서명 채움용 더미)
        let periodType: String?     // rp 전용 — "monthly" | "weekly" | "guild-monthly"
        let currency: String        // 적립 원장 선택 — "rp" | "coin"
        let amount: Int             // 적립액 (leaderboard pending 응답 시점 금액)
        let dedupKey: String        // claimedRpRewards/claimedGrants 매칭 키
        /// 응답은 받았으나 실패(5xx·디코딩 등)한 횟수 — 캡 초과 시 폐기. 전송 실패(.network)는
        /// 서버 도달 여부 불명이라 세지 않고 무기한 재시도 (오프라인 중 복구 기회 보존).
        var attempts: Int = 0
    }

    struct ClaimRewardPayload: Encodable {
        let deviceId: String
        let period: String
        let rank: Int
        let ts: Int64
    }
    struct ClaimRewardRequest: Encodable {
        let payload: ClaimRewardPayload
        let signature: String
        /// "coins"(기본) | "rp" — 서명 페이로드 밖 라우팅 필드 (서버가 어느 원장에서 수령할지 결정).
        let rewardType: String?
        /// rp 원장 내 트랙 — "monthly" | "weekly" | "guild-monthly" (P2a). 같은 (period, rank)에
        /// 개인·길드 보상이 공존할 수 있어 서버가 정확한 row를 고르도록 전달. 서명 밖 평문.
        let periodType: String?
    }
    struct ClaimRewardResponse: Decodable {
        let alreadyClaimed: Bool
        let rewardType: String?      // "coins" | "rp" (구버전 서버 nil)
        let rewardCoins: Int?        // coins claim 시
        let rp: Int?                 // rp claim 시
        /// 수령 시각 — 동시 claim race에서 진 쪽의 duplicate 응답(!won 분기)에는 서버가 싣지
        /// 않으므로 optional. non-optional이면 그 응답이 디코딩 실패로 throw돼 재시도를 유발한다.
        let claimedAt: String?
    }

    struct SetPodiumMessagePayload: Encodable {
        let deviceId: String
        let message: String
        let period: String
        let rank: Int
        let ts: Int64
    }
    struct RenameNicknamePayload: Encodable {
        let deviceId: String
        let nickname: String
        let ts: Int64
    }
    struct RenameNicknameRequest: Encodable {
        let payload: RenameNicknamePayload
        let signature: String
    }
    struct RenameNicknameResponse: Decodable {
        let nickname: String
    }
    /// link-github 서명 대상. 토큰까지 서명에 넣어 요청 가로채기 후 토큰 바꿔치기를 막는다.
    struct LinkGitHubPayload: Encodable {
        let deviceId: String
        let githubToken: String
        let ts: Int64
    }
    struct LinkGitHubRequest: Encodable {
        let payload: LinkGitHubPayload
        let signature: String
    }
    struct LinkGitHubResponse: Decodable, Sendable {
        let githubLogin: String
        let githubUserId: Int
    }
    struct SetPodiumMessageRequest: Encodable {
        let payload: SetPodiumMessagePayload
        let signature: String
    }
    struct SetPodiumMessageResponse: Decodable {
        /// 이미 등록돼 변경 불가였는지(immutable). true면 서버의 기존 값이 `message`로 옴.
        let alreadySet: Bool
        let message: String
    }

    // MARK: - Board models

    struct BoardLiker: Decodable, Sendable, Hashable {
        let nickname: String
        let createdAt: Date
    }

    /// 게시글 댓글 (flat, 대댓글 없음). 좋아요는 게시글과 동일 방식.
    struct BoardComment: Decodable, Identifiable, Sendable, Hashable {
        let id: Int
        let nickname: String
        let content: String
        let createdAt: Date
        let isMine: Bool
        let likeCount: Int
        let likedByMe: Bool
    }

    struct BoardPost: Decodable, Identifiable, Sendable {
        let id: Int
        let nickname: String
        let content: String
        let createdAt: Date
        let isMine: Bool
        let likeCount: Int
        let likedByMe: Bool
        /// 호버 popover에서 누른 사람 표시. 시간순(오래된 것 → 최근).
        let likers: [BoardLiker]
        /// 이 글의 댓글 (시간순). 구버전 서버는 미반환 → 디코딩 기본 빈 배열.
        let comments: [BoardComment]

        enum CodingKeys: String, CodingKey {
            case id, nickname, content, createdAt, isMine, likeCount, likedByMe, likers, comments
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(Int.self, forKey: .id)
            nickname = try c.decode(String.self, forKey: .nickname)
            content = try c.decode(String.self, forKey: .content)
            createdAt = try c.decode(Date.self, forKey: .createdAt)
            isMine = try c.decode(Bool.self, forKey: .isMine)
            likeCount = try c.decode(Int.self, forKey: .likeCount)
            likedByMe = try c.decode(Bool.self, forKey: .likedByMe)
            likers = try c.decodeIfPresent([BoardLiker].self, forKey: .likers) ?? []
            comments = try c.decodeIfPresent([BoardComment].self, forKey: .comments) ?? []
        }
        /// optimistic 업데이트용 수동 생성자.
        init(id: Int, nickname: String, content: String, createdAt: Date, isMine: Bool,
             likeCount: Int, likedByMe: Bool, likers: [BoardLiker], comments: [BoardComment]) {
            self.id = id; self.nickname = nickname; self.content = content
            self.createdAt = createdAt; self.isMine = isMine; self.likeCount = likeCount
            self.likedByMe = likedByMe; self.likers = likers; self.comments = comments
        }
    }

    struct BoardResponse: Decodable, Sendable {
        let posts: [BoardPost]
        /// 본인의 다음 글 작성까지 남은 초. 0이면 즉시 작성 가능. 미등록 사용자는 0.
        let cooldownRemainingSec: Int
        /// 게시판 표시 윈도우(시간 단위). 서버가 권위 — UI 문구를 이 값으로 동적 생성.
        /// optional은 구버전 서버 호환용 — nil이면 BoardView가 기본 라벨(24h) 사용.
        let displayWindowHours: Int?
        /// 글 작성 후 다음 글까지 cooldown 정책값(초). 작성 직후 클라이언트 카운트다운
        /// 초기치로 사용. nil이면 BoardView fallback(600s).
        let postCooldownSec: Int?
        /// 본인 글 작성 후 삭제 가능한 윈도우(초). BoardRow 삭제 버튼 노출 여부 판정.
        /// nil이면 BoardView fallback(60s).
        let deletePostWindowSec: Int?
        /// 댓글 최대 길이. nil이면 BoardView fallback(200).
        let commentMaxLen: Int?
        /// 본인 댓글 삭제 윈도우(초). nil이면 BoardView fallback(60s).
        let deleteCommentWindowSec: Int?
        /// 이 계정이 글/댓글/좋아요를 쓸 수 있는지. GitHub 미연동이면 false → 읽기 전용.
        /// nil은 구버전 서버(필드 없음) — 게이트 이전 동작대로 쓰기 허용으로 간주한다.
        /// 실제 차단은 서버 403 `github_required`가 하고, 이 값은 UI 비활성화용.
        let canInteract: Bool?
        /// 서버가 GitHub 연동을 요구하는 정책인지. 안내 문구 노출 여부 판정용.
        let requiresGitHub: Bool?
    }

    struct PostBoardPayload: Encodable {
        let content: String
        let deviceId: String
        let ts: Int64
    }
    struct PostBoardRequest: Encodable {
        let payload: PostBoardPayload
        let signature: String
    }
    struct PostBoardResponse: Decodable {
        let accepted: Bool
        let postId: Int?
        let createdAt: Date?
    }

    struct LikePayload: Encodable {
        let deviceId: String
        let postId: Int
        let ts: Int64
    }
    struct LikeRequest: Encodable {
        let payload: LikePayload
        let signature: String
    }
    struct LikeResponse: Decodable {
        let liked: Bool
        let count: Int
    }

    struct DeletePostPayload: Encodable {
        let deviceId: String
        let postId: Int
        let ts: Int64
    }
    struct DeletePostRequest: Encodable {
        let payload: DeletePostPayload
        let signature: String
    }
    struct DeletePostResponse: Decodable {
        let deleted: Bool
    }

    // MARK: 댓글 payload/request/response
    struct CommentPayload: Encodable {
        let deviceId: String
        let postId: Int
        let content: String
        let ts: Int64
    }
    struct CommentRequest: Encodable {
        let payload: CommentPayload
        let signature: String
    }
    struct CommentResponse: Decodable {
        let accepted: Bool
        let commentId: Int?
        let createdAt: Date?
    }
    struct CommentLikePayload: Encodable {
        let deviceId: String
        let commentId: Int
        let ts: Int64
    }
    struct CommentLikeRequest: Encodable {
        let payload: CommentLikePayload
        let signature: String
    }
    struct DeleteCommentPayload: Encodable {
        let deviceId: String
        let commentId: Int
        let ts: Int64
    }
    struct DeleteCommentRequest: Encodable {
        let payload: DeleteCommentPayload
        let signature: String
    }
    struct DeleteCommentResponse: Decodable {
        let deleted: Bool
    }

    struct RecoverByCodeRequest: Encodable {
        let recoveryCode: String
        let newDeviceId: String
    }
    struct RecoverByGitHubRequest: Encodable {
        let githubToken: String
        let newDeviceId: String
    }
    struct PeekByGitHubRequest: Encodable {
        let githubToken: String
    }
    /// peek-by-github 응답 — 복원 전 컨펌 다이얼로그에 표시할 메타데이터.
    /// 서버는 이 호출에서 변경을 만들지 않는다. 실제 hmac_key rotation은 별도 recover 호출에서.
    struct GitHubAccountPeek: Decodable, Sendable, Equatable {
        let nickname: String
        let totalCoins: Int
        /// 마지막 백업 시점 (last_submitted_at, 없으면 registered_at).
        let backupAt: Date
        let githubLogin: String
    }
    struct RecoverResponse: Decodable {
        /// 서버측 권위 있는 device_id. 클라이언트가 보낸 newDeviceId는 무시되고 기존 값이
        /// 반환됨 → 클라이언트는 이걸 받아 로컬 `rankingDeviceID`에 저장해야 함. 서버측
        /// submissions FK 변경 없이 hmac_key만 rotate하는 설계.
        let deviceId: String
        let hmacKey: String
        let nickname: String
        let totalCoins: Int
        /// 백업 복원용 — `ProfileState.backup`에 펫 인벤토리·코인 잔액·설정이 들어있음.
        /// 옛 서버 또는 등록 시점에 아직 profileJson을 안 보낸 사용자는 nil.
        let profileJson: ProfileState?
        /// 계정의 랭킹 점수 모드. true면 zeroBaseline 계정(서버 total_coins = baseline 이후 증가분)
        /// → 클라가 현재 VP를 새 baseline으로 잡아야 over-credit 안 남. 구버전 서버는 nil → 레거시
        /// 절대 모드로 처리(안전). 자세한 분기는 SettingsView recover 흐름 참조.
        let usesZeroBaseline: Bool?

        enum CodingKeys: String, CodingKey {
            case deviceId, hmacKey, nickname, totalCoins, profileJson, usesZeroBaseline
        }

        // 복구는 hmacKey/deviceId 재확보가 본질이다. profileJson(백업)이 미래/이종 스키마라
        // 디코딩 실패해도 계정·키 복구 자체는 성공해야 하므로 backup 파싱을 필수 경로와 분리한다
        // — 실패 시 백업 복원만 건너뛰고(nil) 복구는 진행. (근본 원인인 date 비대칭은 위 execute의
        // date 전략에서 이미 처리하지만, 여기서 미지의 백업 비호환에 대한 방어를 한 겹 더 둔다.)
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            deviceId = try c.decode(String.self, forKey: .deviceId)
            hmacKey = try c.decode(String.self, forKey: .hmacKey)
            nickname = try c.decode(String.self, forKey: .nickname)
            totalCoins = try c.decode(Int.self, forKey: .totalCoins)
            profileJson = try? c.decodeIfPresent(ProfileState.self, forKey: .profileJson)
            usesZeroBaseline = try c.decodeIfPresent(Bool.self, forKey: .usesZeroBaseline)
        }
    }

    // MARK: - Guild models

    /// guild-manage 액션. rawValue가 서버 payload의 `action` 필드 (snake_case).
    enum GuildManageAction: String {
        case kick
        case rotateCode = "rotate_code"
        case disband
        case setFurniture = "set_furniture"
        case invite
        case cancelInvite = "cancel_invite"
        case rename
        case setLogo = "set_logo"
        case setLogoPos = "set_logo_pos"
        case approveRequest = "approve_request"
        case rejectRequest = "reject_request"
    }

    struct GuildCreatePayload: Encodable {
        let deviceId: String
        let name: String
        let ts: Int64
    }
    struct GuildCreateRequest: Encodable {
        let payload: GuildCreatePayload
        let signature: String
    }
    struct GuildCreateResponse: Decodable, Sendable {
        let guildId: String
        let name: String
        let inviteCode: String
    }

    struct GuildJoinPayload: Encodable {
        let deviceId: String
        let inviteCode: String
        let ts: Int64
    }
    struct GuildJoinRequest: Encodable {
        let payload: GuildJoinPayload
        let signature: String
    }
    struct GuildJoinResponse: Decodable, Sendable {
        let guildId: String
        let name: String
        let memberCount: Int
    }

    struct GuildLeavePayload: Encodable {
        let deviceId: String
        let ts: Int64
    }
    struct GuildLeaveRequest: Encodable {
        let payload: GuildLeavePayload
        let signature: String
    }
    struct GuildLeaveResponse: Decodable, Sendable {
        let ok: Bool
        let cooldownUntil: Date?
    }

    /// targetDeviceId는 kick 외에는 "" — canonical 직렬화 형태를 액션과 무관하게 고정
    /// (서버 verify 객체와 정확히 일치해야 서명 통과). layout은 set_furniture에서만 존재
    /// ("setId:x:lane;…" 가구 좌표 직렬화) — nil이면 키 자체가 직렬화에서 빠지고, 서버도
    /// 같은 조건으로 canonical을 재현한다.
    struct GuildManagePayload: Encodable {
        let action: String
        let deviceId: String
        let targetDeviceId: String
        let layout: String?
        /// set_furniture 전용 — 60개·빈 사무실 지원 버전과 비교 후 갱신할 기존 원문.
        let layoutVersion: Int?
        let expectedLayout: String?
        var studio: String? = nil
        var expectedRevision: Int? = nil
        var furnitureOperation: String? = nil
        var purchaseKind: Int? = nil
        /// invite 전용 — 초대할 닉네임. nil이면 키 자체가 직렬화에서 빠진다(서버 present-only).
        let targetNickname: String?
        /// cancel_invite 전용 — 취소할 초대 id.
        let inviteId: String?
        /// approve_request/reject_request 전용 — 처리할 가입신청 id. nil이면 키 제외(present-only).
        let requestId: String?
        /// rename 전용 — 새 길드명. nil이면 키 자체가 직렬화에서 빠진다(서버 present-only).
        let newName: String?
        /// set_logo 전용 — `GuildLogo` 저장 형식("s:<0..9>" 또는 "p:<base64 PNG>").
        let logo: String?
        /// set_logo_pos 전용 — 사무실 벽에서의 로고 중심(씬 논리 좌표).
        let logoX: Int?
        let logoY: Int?
        let ts: Int64
    }
    struct GuildManageRequest: Encodable {
        let payload: GuildManagePayload
        let signature: String
    }
    struct GuildManageResponse: Decodable, Sendable {
        let ok: Bool
        /// rotate_code 응답에만 — 새 초대 코드.
        let inviteCode: String?
        /// set_furniture 응답에만 — 반영된 가구 배치 직렬화.
        let officeFurniture: String?
        let officeStudio: OfficeStudioState?
        let officeRevision: Int?
        /// rename 응답에만 — 반영된 새 길드명.
        let name: String?
        /// set_logo 응답에만 — 반영된 로고 저장 문자열.
        let logo: String?
        /// set_logo_pos 응답에만 — 반영된 로고 좌표.
        let logoX: Int?
        let logoY: Int?
    }

    /// 사무실 액션 payload — 액션 무관 고정 형태 {action, deviceId, item, slot, ts}.
    /// place_decor: slot 0..9, item=kind. remove_decor: slot 0..9, item "".
    /// set_theme: item "floor"|"wall", slot=테마 index.
    /// (set_spot은 자동 배치 전환으로 클라이언트에서 폐기 — 서버 액션은 하위 호환용으로 잔존.)
    struct GuildOfficePayload: Encodable {
        let action: String
        let deviceId: String
        let item: String
        let slot: Int
        let ts: Int64
    }
    struct GuildOfficeRequest: Encodable {
        let payload: GuildOfficePayload
        let signature: String
    }
    struct GuildOfficeResponse: Decodable, Sendable {
        let ok: Bool
        let slot: Int?
        var position: GuildDecorPosition? = nil
    }
    struct GuildDecorPosition: Codable, Sendable {
        let x: Int
        let y: Int
        let version: String
    }

    struct GuildInfoPayload: Encodable {
        let deviceId: String
        let ts: Int64
    }
    struct GuildInfoRequest: Encodable {
        let payload: GuildInfoPayload
        let signature: String
    }

    struct GuildMember: Decodable, Identifiable, Sendable {
        let nickname: String
        let monthlyVP: Int
        /// 이번 달 길드 점수(상위 5명 합산)에 반영 중인 멤버 — 리스트 ★ 표시.
        let isTopContributor: Bool
        let officeSlot: Int?
        let isLeader: Bool
        let isMe: Bool
        let joinedAt: Date
        let githubLogin: String?
        let profileJson: ProfileState?
        /// 길드장 요청 응답에만 포함 — kick 타겟팅용. 일반 멤버에게는 서버가 내려주지 않는다.
        let deviceId: String?
        /// 방문(guild-visit) 응답 전용 — profileJson 없이 사무실 렌더에 필요한 대표 펫만.
        /// guild-info는 보내지 않으므로 nil. 렌더는 `profileJson?.card.avatar`를 우선하고 이 값으로 폴백.
        let petKind: String?
        let petVariant: Int?
        let equippedEffects: [String]?
        var id: String { nickname }

        /// 사무실 씬이 그릴 대표 펫 — 정식 프로필이 있으면 그것, 없으면(방문 응답) 축약 필드.
        var officeAvatar: (kind: PetKind, variant: Int, effects: Set<EffectKind>) {
            if let avatar = profileJson?.card.avatar {
                return (avatar.kind, avatar.variant,
                        Set((profileJson?.equippedEffects ?? []).compactMap { EffectKind(rawValue: $0) }))
            }
            return (petKind.flatMap(PetKind.init(rawValue:)) ?? .fox,
                    petVariant ?? 0,
                    Set((equippedEffects ?? []).compactMap { EffectKind(rawValue: $0) }))
        }
    }
    struct GuildInfo: Decodable, Sendable {
        let id: String
        let name: String
        /// 멤버 전원 공개 (공유용). 재발급은 길드장만.
        let inviteCode: String
        let isLeader: Bool
        let floorTheme: Int
        let wallTheme: Int
        /// 가구 자유 배치 직렬화("setId:x:lane;…"). 빈 문자열/nil → 기본 배치.
        /// 렌더 전 `OfficeLayout.sanitizedPlacements`로 검증.
        var officeFurniture: String?
        var officeStudio: OfficeStudioState? = nil
        var officeRevision: Int? = nil
        /// 길드 로고 (`GuildLogo` 저장 형식). 구버전 서버는 nil → id 해시로 샘플 폴백.
        let logo: String?
        /// 사무실 벽에서의 로고 중심(씬 논리 좌표). nil이면 클라 기본 위치.
        let logoX: Int?
        let logoY: Int?
        let createdAt: Date
        let score: Int
        let rank: Int?
        let memberCount: Int
    }
    /// P2b 데코 — P1 서버는 항상 빈 배열이지만 응답 형태를 미리 고정.
    struct GuildFurnitureItem: Decodable, Sendable, Equatable {
        let slotId: Int
        let itemKind: String
        /// 기부자 명판 — 탈퇴(FK SET NULL)·구버전 서버는 nil.
        let donorNickname: String?
        var x: Int? = nil
        var y: Int? = nil
        var positionVersion: String? = nil

        var placement: OfficeLayout.DecorPlacement {
            .init(slotId: slotId, kind: itemKind,
                  position: x.flatMap { x in y.map { CGPoint(x: x, y: $0) } })
        }
    }
    /// 길드장이 보낸 대기중 초대 (guild-info sentInvites — 길드장에게만 채워짐).
    struct GuildSentInvite: Decodable, Sendable, Identifiable {
        let inviteId: String
        let nickname: String?
        let expiresAt: Date
        var id: String { inviteId }
    }
    /// 피초대자가 받은 초대 (guild-invite list).
    struct GuildReceivedInvite: Decodable, Sendable, Identifiable {
        let inviteId: String
        let guildId: String
        let guildName: String
        let inviterNickname: String?
        let memberCount: Int
        let expiresAt: Date
        var id: String { inviteId }
    }
    /// 내가 보낸 대기중 가입신청 (guild-request list) — 온보딩 "내 신청" 목록.
    struct GuildOutgoingRequest: Decodable, Sendable, Identifiable {
        let requestId: String
        let guildId: String
        let guildName: String
        let memberCount: Int
        let expiresAt: Date
        var id: String { requestId }
    }
    /// 길드장이 받은 대기중 가입신청 (guild-info joinRequests — 길드장에게만 채워짐).
    struct GuildIncomingRequest: Decodable, Sendable, Identifiable {
        let requestId: String
        let nickname: String?
        let githubLogin: String?
        let profileJson: ProfileState?
        let requestedAt: Date
        let expiresAt: Date
        var id: String { requestId }
    }
    struct GuildInfoResponse: Decodable, Sendable {
        var guild: GuildInfo
        let members: [GuildMember]
        var furniture: [GuildFurnitureItem]
        /// 길드장이 보낸 대기중 초대. 구버전 서버는 키가 없어 nil → 빈 배열로 취급.
        let sentInvites: [GuildSentInvite]?
        /// 길드장이 받은 대기중 가입신청. 구버전 서버는 키가 없어 nil → 빈 배열로 취급.
        let joinRequests: [GuildIncomingRequest]?
        /// 받은 방명록 최근 N개 (M2). 구버전 서버는 nil.
        let guestbook: [GuildGuestbookEntry]?
        /// 작성자 본인 삭제 윈도우(초) — 구버전 서버는 nil.
        let guestbookDeleteWindowSec: Int?
        /// 집주인 답글 작성 가능(GitHub 게이트). 구버전 서버는 nil → true로 취급.
        let guestbookCanInteract: Bool?
        /// 내가 현재 길드에 가입한 뒤 쌓은 누적 VP — 도장 기여 지표 소급용. 구버전 서버·조회 실패는 nil.
        /// 기본값을 둬서 방문/프리뷰용 조립 지점이 인자를 넘기지 않아도 된다.
        var myContributionTotal: Int? = nil
    }

    /// 방명록 답글 한 줄 (M3) — 1단, 작성 시점 스냅샷.
    struct GuildGuestbookReply: Decodable, Identifiable, Sendable, Equatable {
        let id: Int
        let nickname: String
        let petKind: String?
        let petVariant: Int?
        let content: String
        let createdAt: Date
        let isMine: Bool

        var kind: PetKind? { petKind.flatMap(PetKind.init(rawValue:)) }
        var variant: Int { petVariant ?? 0 }
    }

    /// 방명록 한 줄 (guild-visit / guild-info / guild-guestbook 공용). 작성 시점 스냅샷이라
    /// 작성자가 닉변·탈퇴·이적해도 그대로 남는다.
    struct GuildGuestbookEntry: Decodable, Identifiable, Sendable, Equatable {
        let id: Int
        let nickname: String
        /// 작성 시점 소속 길드명. 무소속이면 nil.
        let guildName: String?
        let petKind: String?
        let petVariant: Int?
        let content: String
        let createdAt: Date
        let isMine: Bool
        /// 최근 3개(시간순). 전체는 `listGuestbookReplies`. 구버전 서버는 nil.
        /// 답글 작성/삭제 후 로컬 갱신을 위해 var.
        var replies: [GuildGuestbookReply]?
        var replyCount: Int?

        var kind: PetKind? { petKind.flatMap(PetKind.init(rawValue:)) }
        var variant: Int { petVariant ?? 0 }
    }
    /// 방문 화면의 방명록 작성 정책 — 서버 SSOT(`_shared/guild_policy.ts`).
    struct GuildGuestbookPolicy: Decodable, Sendable {
        /// 타 길드 + GitHub 연동일 때만 true. 자기 길드는 열람·삭제만.
        let canWrite: Bool
        let maxLen: Int
        let cooldownRemainingSec: Int
        let deleteWindowSec: Int
        let requiresGitHub: Bool
        let canInteract: Bool
        /// 이 길드의 길드장 — 방명록을 언제나 지울 수 있다.
        let isLeader: Bool
    }
    struct GuildGuestbookPayload: Encodable {
        let action: String
        let deviceId: String
        let guildId: String
        /// write 전용 — nil이면 키 제외(서버 present-only).
        let content: String?
        /// delete / reply / list_replies 전용.
        let entryId: Int?
        /// delete_reply 전용.
        let replyId: Int?
        let ts: Int64
    }
    struct GuildGuestbookReplyResponse: Decodable, Sendable {
        let ok: Bool
        let reply: GuildGuestbookReply
    }
    struct GuildGuestbookRepliesResponse: Decodable, Sendable {
        let ok: Bool
        let replies: [GuildGuestbookReply]
    }
    struct GuildGuestbookRequest: Encodable {
        let payload: GuildGuestbookPayload
        let signature: String
    }
    struct GuildGuestbookWriteResponse: Decodable, Sendable {
        let ok: Bool
        let entry: GuildGuestbookEntry
    }

    // 길드 방문 (guild-visit) — docs/plans/guild-visit.md M1

    struct GuildVisitPayload: Encodable {
        let deviceId: String
        let guildId: String
        let ts: Int64
    }
    struct GuildVisitRequest: Encodable {
        let payload: GuildVisitPayload
        let signature: String
    }
    /// 남의 길드 공개 프로젝션 — 초대 코드·리더 여부 등 멤버 전용 필드가 없다.
    struct GuildVisitGuild: Decodable, Sendable {
        let id: String
        let name: String
        let floorTheme: Int
        let wallTheme: Int
        let officeFurniture: String?
        let logo: String?
        let logoX: Int?
        let logoY: Int?
        let createdAt: Date
        let score: Int
        let rank: Int?
        let memberCount: Int
        /// 요청자가 이 길드 멤버 — 랭킹 탭에서 내 길드를 눌렀을 때.
        let isMine: Bool
    }
    struct GuildVisitResponse: Decodable, Sendable {
        let guild: GuildVisitGuild
        /// profileJson 없이 `petKind`/`petVariant`/`equippedEffects`만 채워진 멤버.
        let members: [GuildMember]
        let furniture: [GuildFurnitureItem]
        /// 방명록 최근 N개 (M2). 구버전 서버는 nil.
        let guestbook: [GuildGuestbookEntry]?
        let guestbookPolicy: GuildGuestbookPolicy?

        /// 사무실 뷰(`GuildOfficeView`)는 `GuildInfoResponse`를 받으므로 그 모양으로 조립한다.
        /// 방문자에게 리더 권한은 없다 — `isLeader: false`, 초대 코드는 빈 문자열.
        var asInfoResponse: GuildInfoResponse {
            GuildInfoResponse(
                guild: GuildInfo(id: guild.id, name: guild.name, inviteCode: "", isLeader: false,
                                 floorTheme: guild.floorTheme, wallTheme: guild.wallTheme,
                                 officeFurniture: guild.officeFurniture, logo: guild.logo,
                                 logoX: guild.logoX, logoY: guild.logoY, createdAt: guild.createdAt,
                                 score: guild.score, rank: guild.rank, memberCount: guild.memberCount),
                members: members, furniture: furniture, sentInvites: nil, joinRequests: nil,
                guestbook: nil, guestbookDeleteWindowSec: nil, guestbookCanInteract: nil)
        }
    }

    /// 길드 점수에 반영되는 상위 기여자 1명 (guild-leaderboard `topMembers`).
    /// 서버가 profile_json 전체 대신 렌더에 필요한 필드만 뽑아 보낸다 — 50길드×5명이면
    /// 프로필 통째로는 응답이 수백 KB가 된다.
    struct GuildTopMember: Decodable, Identifiable, Sendable {
        let nickname: String
        /// `PetKind.rawValue`. 미등록·구버전 프로필이면 nil → 발자국 아이콘으로 대체.
        let petKind: String?
        let petVariant: Int?
        let vp: Int
        var id: String { nickname }

        var kind: PetKind? { petKind.flatMap(PetKind.init(rawValue:)) }
        var variant: Int { petVariant ?? 0 }
    }

    struct GuildLeaderboardEntry: Decodable, Identifiable, Sendable {
        let rank: Int
        let guildId: String
        let name: String
        let score: Int
        let memberCount: Int
        /// 길드 로고 (`GuildLogo` 저장 형식). 구버전 서버는 nil → guildId 해시로 샘플 폴백.
        let logo: String?
        /// 점수에 반영되는 상위 기여자(최대 5명). 구버전 서버는 nil.
        let topMembers: [GuildTopMember]?
        var id: String { guildId }
    }
    struct MyGuildSummary: Decodable, Sendable {
        let guildId: String
        let name: String
        let score: Int
        let memberCount: Int
        let rank: Int
        let logo: String?
    }
    /// 직전 달 길드 시상대 (P2a) — guild_monthly_winners 동결 스냅샷.
    struct GuildPreviousMonthEntry: Decodable, Identifiable, Sendable {
        let rank: Int
        let name: String
        let score: Int
        let memberCount: Int
        /// 정산 시점 길드장 — 시상대 아바타용 스냅샷.
        let leaderNickname: String?
        let leaderProfileJson: ProfileState?
        var id: Int { rank }
    }
    struct GuildPreviousMonth: Decodable, Sendable {
        let period: String                  // "YYYY-MM"
        /// 내 길드가 시상대에 있으면 그 rank — 하이라이트용.
        let myGuildRank: Int?
        let entries: [GuildPreviousMonthEntry]
    }

    struct GuildLeaderboardResponse: Decodable, Sendable {
        let entries: [GuildLeaderboardEntry]
        let myGuild: MyGuildSummary?
        let total: Int
        let periodResetAt: Date?
        /// 직전 달 길드 시상대 — P1 서버/정산 전 period는 nil.
        let previousMonth: GuildPreviousMonth?
    }

    // MARK: - Errors

    enum RankingError: LocalizedError {
        case notConfigured
        case notRegistered
        case nicknameTaken
        case invalidRecoveryCode
        case banned
        case privacyNotAccepted
        /// 게시판 cooldown 위반 (10분 / post). retryAfterSec은 서버가 응답 body에 포함.
        case rateLimited(retryAfterSec: Int)
        /// 게시판 쓰기 게이트 — GitHub 미연동 계정의 작성/좋아요/댓글 시도(403 `github_required`).
        case githubRequired
        /// link-github 409 — 이 GitHub 계정이 이미 다른 랭킹 계정에 연결돼 있음.
        case githubLinkedElsewhere
        /// link-github 401 — 서버가 GitHub 토큰을 검증하지 못함(만료·폐기).
        case githubTokenRejected
        /// 길드 관련 서버 거부 — 서버 error 코드 그대로 (already_in_guild / name_taken /
        /// slot_taken / not_in_guild / invalid_code / not_leader / …). 호출 측이 코드로 분기.
        case guildConflict(String)
        /// 길드 재가입 쿨다운 (탈퇴/추방 후 7일). until은 서버가 body에 포함.
        case guildCooldown(until: Date?)
        /// 테넌트(skax 등) 편입 관련 서버 거부 — 서버 error 코드 그대로 (domain_not_allowed /
        /// already_gated / bad_code / code_expired / …). 호출 측이 코드로 분기.
        case tenantError(String)
        /// 펫 강화(pet-enhance) 서버 거부 — 서버 error 코드 그대로 (insufficient_vp / max_level /
        /// concurrent_modification / invalid_kind). 호출 측이 코드로 분기.
        case enhanceError(String)
        /// 아레나 랭크전(pvp-*) 서버 거부 — daily_limit / no_team / no_opponent / invalid_team 등.
        case pvpError(String)
        case http(Int, String?)
        case decoding(String)
        case network(String)

        var errorDescription: String? {
            switch self {
            case .notConfigured:       return "랭킹 기능이 이 빌드에 포함되지 않았습니다."
            case .notRegistered:       return "랭킹 등록이 필요합니다."
            case .nicknameTaken:       return "이미 사용 중인 닉네임입니다."
            case .invalidRecoveryCode: return "복구 코드가 올바르지 않습니다."
            case .banned:              return "이 계정은 운영 정책 위반으로 차단되었습니다."
            case .privacyNotAccepted:  return "처리방침 동의가 필요합니다."
            case .rateLimited(let s):
                let m = s / 60, r = s % 60
                if m > 0 { return "다음 글 작성까지 \(m)분 \(r)초 남았습니다." }
                return "다음 글 작성까지 \(r)초 남았습니다."
            case .githubRequired:
                return "게시판 작성·좋아요는 GitHub 인증 후 가능합니다. 설정에서 GitHub 계정을 연결하세요."
            case .githubLinkedElsewhere:
                return "이 GitHub 계정은 이미 다른 랭킹 계정에 연결돼 있습니다. 그 계정을 쓰려면 ‘GitHub으로 계정 복구’를 이용하세요."
            case .githubTokenRejected:
                return "GitHub 인증이 만료됐습니다. 연결 해제 후 다시 연결해 주세요."
            case .guildConflict(let code):
                switch code {
                case "already_in_guild":    return "이미 길드에 소속되어 있습니다."
                case "name_taken":          return "이미 사용 중인 길드 이름입니다."
                case "invalid_guild_name":  return "길드 이름 형식이 올바르지 않습니다 (2~24자)."
                case "furniture_busy": return "가구 저장 중입니다. 잠시 후 다시 시도해 주세요."
                case "insufficient_coins": return "코인이 부족합니다."
                case "invalid_layout": return "가구 배치 또는 문구를 저장할 수 없습니다. 문구 길이와 특수 문자를 확인해 주세요."
                case "furniture_inventory_conflict": return "보유 가구가 변경되었습니다. 최신 사무실을 확인한 뒤 다시 시도해 주세요."
                case "furniture_conflict": return "다른 멤버나 기기에서 가구 배치가 변경되었습니다. 최신 배치를 확인한 뒤 다시 시도해 주세요."
                case "slot_taken":          return "방금 다른 멤버가 그 자리에 앉았습니다."
                case "decor_changed", "decor_not_found": return "다른 멤버가 장식을 변경했습니다. 새로고침 후 다시 이동해 주세요."
                case "invalid_decor_position", "invalid_decor_kind": return "장식을 놓을 수 없는 위치입니다."
                case "not_in_guild":        return "길드에 소속되어 있지 않습니다."
                case "invalid_code":        return "초대 코드가 올바르지 않습니다."
                case "not_leader":          return "길드장만 할 수 있는 작업입니다."
                case "target_not_in_guild": return "대상이 이미 길드에 없습니다."
                case "cannot_kick_self":    return "자기 자신은 추방할 수 없습니다."
                case "guild_not_found":     return "길드를 찾을 수 없습니다."
                case "already_requested":   return "이미 이 길드에 가입신청을 보냈습니다."
                case "too_many_requests":   return "보낼 수 있는 가입신청 수를 초과했습니다. 기존 신청을 취소하세요."
                case "too_many_pending":    return "이 길드의 대기중 신청이 가득 찼습니다. 잠시 후 다시 시도하세요."
                case "redecline_cooldown":  return "최근 거절된 길드입니다. 24시간 후 다시 신청할 수 있어요."
                case "request_not_found":   return "이미 처리되었거나 만료된 신청입니다."
                case "request_expired":     return "만료된 신청입니다."
                case "own_guild":           return "내 길드 방명록에는 쓸 수 없어요. 다른 길드에 놀러가서 남겨보세요."
                case "guestbook_cooldown":  return "이 길드에는 하루에 한 번만 남길 수 있어요."
                case "entry_not_found":     return "이미 지워진 방명록이에요."
                case "reply_not_found":     return "이미 지워진 답글이에요."
                case "cannot_reply":        return "답글은 그 길드 멤버와 원글 작성자만 달 수 있어요."
                case "not_entry_owner":     return "본인이 쓴 방명록만 지울 수 있어요."
                case "delete_window_expired": return "삭제 가능 시간이 지났어요."
                case "content_too_long":    return "방명록이 너무 길어요."
                case "empty_content":       return "내용을 입력하세요."
                default:                    return "길드 요청이 거부되었습니다 (\(code))."
                }
            case .guildCooldown(let until):
                if let until {
                    let days = max(0, Int(ceil(until.timeIntervalSinceNow / 86_400)))
                    if days >= 1 { return "탈퇴/추방 후 재가입 쿨다운 중입니다 — 약 \(days)일 남음." }
                    let hours = max(1, Int(ceil(until.timeIntervalSinceNow / 3_600)))
                    return "탈퇴/추방 후 재가입 쿨다운 중입니다 — 약 \(hours)시간 남음."
                }
                return "탈퇴/추방 후 재가입 쿨다운 중입니다."
            case .tenantError(let code):
                switch code {
                case "domain_not_allowed":  return "허용된 도메인의 이메일만 인증할 수 있습니다."
                case "invalid_email":       return "이메일 형식이 올바르지 않습니다."
                case "already_gated":       return "이미 인증된 소속이라 다시 바꿀 수 없습니다."
                case "bad_code":            return "인증 코드가 올바르지 않습니다."
                case "code_expired":        return "인증 코드가 만료되었습니다. 다시 요청하세요."
                case "no_pending_code":     return "먼저 인증 코드를 요청하세요."
                case "too_many_attempts":   return "시도 횟수를 초과했습니다. 다시 요청하세요."
                case "mail_failed", "mail_not_configured":
                    return "인증 메일 발송에 실패했습니다. 잠시 후 다시 시도하세요."
                case "cross_tenant":        return "다른 소속의 콘텐츠에는 접근할 수 없습니다."
                default:                    return "인증 요청이 거부되었습니다 (\(code))."
                }
            case .enhanceError(let code):
                switch code {
                case "insufficient_vp":         return "VP가 부족합니다."
                case "max_level":               return "이미 만렙(+15)입니다."
                case "concurrent_modification": return "강화 상태가 방금 바뀌었습니다. 다시 시도해 주세요."
                case "invalid_kind":            return "알 수 없는 펫입니다."
                case "safe_unavailable":        return "이 레벨에선 안전 강화를 쓸 수 없습니다 (+12 이후)."
                default:                        return "강화 처리에 실패했습니다 (\(code))."
                }
            case .pvpError(let code):
                switch code {
                case "daily_limit":       return "오늘 랭크전 횟수를 모두 사용했습니다 (10판)."
                case "match_settlement_failed": return "랭크전 정산에 문제가 생겼습니다. 전적을 확인한 뒤 다시 시도해 주세요."
                case "no_team":           return "먼저 배틀 팀을 등록하세요."
                case "no_opponent":       return "지금은 맞붙을 상대가 없습니다. 잠시 후 다시 시도하세요."
                case "duplicate_kind":    return "같은 펫을 중복 편성할 수 없습니다."
                case "invalid_team_size": return "배틀 팀은 1~3마리여야 합니다."
                case "invalid_team", "invalid_kind": return "배틀 팀 구성이 올바르지 않습니다."
                default:                  return "랭크전 처리에 실패했습니다 (\(code))."
                }
            case .http(let code, let msg):
                return "서버 오류 \(code)\(msg.map { ": \($0)" } ?? "")"
            case .decoding(let s):     return "응답 디코딩 오류(랭킹): \(s)"
            case .network(let s):      return "네트워크 오류: \(s)"
            }
        }
    }

    // MARK: - Public API

    /// 첫 옵트인 시 호출. 서버가 hmacKey + recoveryCode 발급. 성공 시 Keychain/Settings 갱신.
    /// 닉네임 중복 시 `.nicknameTaken` throw — 호출 측이 다른 닉네임으로 재시도.
    func register(deviceId: String, nickname: String,
                  githubLogin: String?, githubUserId: Int?,
                  profileJson: ProfileState?) async throws -> RegisterResponse {
        let req = RegisterRequest(deviceId: deviceId, nickname: nickname,
                                  githubLogin: githubLogin, githubUserId: githubUserId,
                                  profileJson: profileJson)
        return try await post(path: "register", body: req)
    }

    /// 폴링 cycle 직후 호출 (fire-and-forget). delta = 현재 coinsTotalEarned - lastSubmittedTotal.
    /// delta <= 0이면 호출 측에서 skip — 여기까지 와도 서버가 0을 거부할 수도 있어서.
    /// profileJson은 매 호출마다 최신 ProfileState 전달 (display 갱신).
    func submitDelta(deviceId: String, delta: Int, prevTotal: Int,
                     hmacKeyBase64: String, profileJson: ProfileState?) async throws -> SubmitResponse {
        let payload = SubmitPayload(deviceId: deviceId, delta: delta, prevTotal: prevTotal,
                                    ts: Int64(Date().timeIntervalSince1970))
        let sig = try Self.sign(payload: payload, keyBase64: hmacKeyBase64)
        let req = SubmitRequest(payload: payload, signature: sig, profileJson: profileJson,
                                appVersion: Self.appVersion, osVersion: Self.osVersion)
        return try await post(path: "submit", body: req)
    }

    /// 진단 샘플 제출 (이슈 #36 + 버그리포트 통합). codex_voluntary·bug_report 공용.
    /// 보상이 없어 HMAC 서명 없이 anon key POST. fire-and-forget 성격이지만 호출 측이
    /// 성공/실패를 표시할 수 있게 throw는 전파한다.
    func submitDiagnostic(_ sample: DiagnosticSample) async throws {
        try await postVoid(path: "codex-sample", body: sample)
    }

    /// Top N + 내 순위. 페이지네이션 없이 한 번에 받음 (50명 규모라 부담 없음).
    func fetchLeaderboard(deviceId: String?) async throws -> LeaderboardResponse {
        let q = deviceId.map { [URLQueryItem(name: "deviceId", value: $0)] }
        return try await get(path: "leaderboard", queryItems: q)
    }

    /// 새 device에서 복구 코드 입력 → 서버가 새 device_id로 hmacKey 재발급. 기존 hmacKey 무효화.
    func recoverWithRecoveryCode(_ code: String, newDeviceId: String) async throws -> RecoverResponse {
        let req = RecoverByCodeRequest(recoveryCode: code, newDeviceId: newDeviceId)
        do {
            return try await post(path: "recover-by-code", body: req)
        } catch RankingError.http(404, _) {
            throw RankingError.invalidRecoveryCode
        }
    }

    /// 새 device에서 GitHub OAuth 토큰 → 서버가 GitHub API로 user 확인 → 매칭 user에 재발급.
    func recoverWithGitHub(token: String, newDeviceId: String) async throws -> RecoverResponse {
        let req = RecoverByGitHubRequest(githubToken: token, newDeviceId: newDeviceId)
        do {
            return try await post(path: "recover-by-github", body: req)
        } catch RankingError.http(404, _) {
            throw RankingError.invalidRecoveryCode
        }
    }

    /// 복원 전 컨펌용 — 토큰으로 매칭되는 계정 메타(닉네임·코인·마지막 백업 시점) 조회만. 변경 없음.
    /// 호출 후 사용자에게 "X 시점으로 복원하시겠습니까?" 다이얼로그를 띄우고, OK 클릭 시
    /// `recoverWithGitHub`로 진행한다.
    func peekGitHubAccount(token: String) async throws -> GitHubAccountPeek {
        let req = PeekByGitHubRequest(githubToken: token)
        do {
            return try await post(path: "peek-by-github", body: req)
        } catch RankingError.http(404, _) {
            throw RankingError.invalidRecoveryCode
        }
    }

    /// 명예의 전당 보상 수령. 클라이언트가 reward 알림 + credit 후 호출.
    /// 이미 claim된 경우 서버가 `alreadyClaimed=true`로 idempotent 응답 — 클라이언트는 무시 가능.
    func claimReward(deviceId: String, period: String, rank: Int,
                     rewardType: String = "coins",
                     periodType: String? = nil,
                     hmacKeyBase64: String) async throws -> ClaimRewardResponse {
        // 서명 페이로드는 {deviceId, period, rank, ts}로 불변 — rewardType/periodType은 서명에
        // 넣지 않는다 (서버 verifyHmac과 일치 + 기존 coins claim 호환). request 레벨 라우팅 필드.
        let payload = ClaimRewardPayload(deviceId: deviceId, period: period, rank: rank,
                                         ts: Int64(Date().timeIntervalSince1970))
        let sig = try Self.signClaim(payload: payload, keyBase64: hmacKeyBase64)
        let req = ClaimRewardRequest(payload: payload, signature: sig,
                                     rewardType: rewardType, periodType: periodType)
        return try await post(path: "claim-reward", body: req)
    }

    /// 등록 후 닉네임 변경. 서버 `users.nickname`이 유일한 진실이라 로컬 `Settings.rankingNickname`은
    /// 이 호출이 성공한 뒤에만 갱신한다(과거엔 로컬만 바뀌어 보드와 어긋났음).
    /// 중복 시 전역 409 매핑으로 `.nicknameTaken` throw — 호출 측이 다른 닉네임으로 재시도.
    func renameNickname(deviceId: String, nickname: String,
                        hmacKeyBase64: String) async throws -> RenameNicknameResponse {
        let payload = RenameNicknamePayload(deviceId: deviceId, nickname: nickname,
                                            ts: Int64(Date().timeIntervalSince1970))
        let sig = try Self.signRename(payload: payload, keyBase64: hmacKeyBase64)
        let req = RenameNicknameRequest(payload: payload, signature: sig)
        return try await post(path: "rename-nickname", body: req)
    }

    /// 시상대 한마디 1회 등록. 본인이 그 (period, rank) 우승자일 때만 서버가 수락.
    /// 이미 등록된 경우 `alreadySet=true`로 기존 값 반환(immutable). `message`는 trim된 상태로 전달.
    func setPodiumMessage(deviceId: String, period: String, rank: Int, message: String,
                          hmacKeyBase64: String) async throws -> SetPodiumMessageResponse {
        let payload = SetPodiumMessagePayload(deviceId: deviceId, message: message, period: period,
                                              rank: rank, ts: Int64(Date().timeIntervalSince1970))
        let sig = try Self.signPodium(payload: payload, keyBase64: hmacKeyBase64)
        let req = SetPodiumMessageRequest(payload: payload, signature: sig)
        return try await post(path: "set-podium-message", body: req)
    }

    // MARK: - Board

    /// 최근 N개 글 + 좋아요 정보. deviceId가 있으면 isMine/likedByMe/cooldownRemainingSec 채워짐.
    func fetchBoard(deviceId: String?) async throws -> BoardResponse {
        let q = deviceId.map { [URLQueryItem(name: "deviceId", value: $0)] }
        return try await get(path: "board", queryItems: q)
    }

    // MARK: - 펫 메타데이터 (실험: 서버 override)

    struct PetMetadataRow: Decodable, Sendable {
        let kind: String
        let displayName: String
        let description: String
        let quotes: [String]
    }
    struct PetMetadataResponse: Decodable, Sendable {
        let pets: [PetMetadataRow]
    }

    /// 전 사용자 공통 펫 메타데이터(이름/대사/설명). 읽기 전용 public — HMAC 불필요.
    func fetchPetMetadata() async throws -> PetMetadataResponse {
        try await get(path: "pet-metadata")
    }

    // MARK: - 패치 공지 (announcements)

    struct AnnouncementRow: Decodable, Sendable {
        let version: String
        let title: String
        let body: String
        let publishedAt: Date
    }
    struct AnnouncementsResponse: Decodable, Sendable {
        /// 새 공지 — (since, current] 미열람 구간(최신 버전 먼저). 창 표시 여부는 이게 비어있는지로 판단.
        let announcements: [AnnouncementRow]
        /// 이전(이미 본) 공지 — since 이하 최근 N개. 구버전 서버는 미반환 → nil.
        let previous: [AnnouncementRow]?
    }

    /// 패치 공지. 새 공지(since, current] + 이전 공지(since 이하 최근 `previousCount`개)를 함께 받는다.
    /// 읽기 전용 public — HMAC 불필요. 서버가 semver 필터링하므로 새 공지가 빈 배열일 수 있음.
    func fetchAnnouncements(currentVersion: String, sinceVersion: String,
                            previousCount: Int) async throws -> AnnouncementsResponse {
        let q = [
            URLQueryItem(name: "current", value: currentVersion),
            URLQueryItem(name: "since", value: sinceVersion),
            URLQueryItem(name: "previous", value: String(previousCount)),
        ]
        return try await get(path: "announcements", queryItems: q)
    }

    /// 확성기 브라우즈용 — 전체 활성 공지(최신순). `since` 없이 호출하므로 모두 `announcements`로 온다.
    /// currentVersion이 있으면 그 버전 이하만(아직 못 받은 상위 버전 노트는 숨김), 없으면(dev) 전체.
    func fetchRecentAnnouncements(currentVersion: String?) async throws -> [AnnouncementRow] {
        var q: [URLQueryItem] = []
        if let v = currentVersion, !v.isEmpty { q.append(URLQueryItem(name: "current", value: v)) }
        let resp: AnnouncementsResponse = try await get(path: "announcements", queryItems: q.isEmpty ? nil : q)
        return resp.announcements
    }

    // MARK: - 외부 PR 기여자 (contributors)

    /// 서버가 GitHub Search API로 긁어 DB에 캐시해 둔 외부 기여자 목록.
    /// 클라가 직접 GitHub을 치던 경로를 대체한다 — 비인증 API는 IP 단위 60req/h라
    /// 사내망 NAT에서 소진되고, `/pulls` 100개 창 밖으로 옛 PR이 밀려 목록이 비었다.
    struct ContributorsResponse: Decodable, Sendable {
        struct Row: Decodable, Sendable {
            let login: String
            let avatarURL: String?
            let prs: [PullRequest]
        }
        let contributors: [Row]
        /// 서버가 GitHub에서 마지막으로 성공적으로 긁어온 시각.
        let syncedAt: Date?
    }

    /// 기여자 목록 조회. 인증 불필요(공개) — 서버가 TTL 만료 시 알아서 갱신한다.
    func fetchContributors() async throws -> ContributorsResponse {
        try await get(path: "contributors")
    }

    // MARK: - 테넌트 (완전 격리형 멀티테넌시) — docs/plans/tenant.md

    /// 인증 폼 도메인 드롭다운 소스. `[로컬파트] @ [도메인 ▼]` 채우기용. 인증 불필요(공개 목록).
    struct TenantDomain: Decodable, Sendable, Identifiable {
        let domain: String        // 예: "sk.com"
        let label: String         // 표시용(없으면 domain)
        let tenant: String        // 편입될 테넌트 slug (예: "skax")
        let tenantName: String    // 테넌트 표시명 (예: "SKAX")
        var id: String { domain }
    }
    struct TenantDomainsResponse: Decodable, Sendable { let domains: [TenantDomain] }

    struct TenantVerifyRequestResponse: Decodable, Sendable {
        let ok: Bool
        let tenant: String
        let expiresInSec: Int
    }
    struct TenantVerifyConfirmResponse: Decodable, Sendable {
        let ok: Bool
        let tenant: String
    }

    struct TenantAnnouncementRow: Decodable, Sendable, Identifiable {
        let id: Int
        let title: String
        let body: String
        let publishedAt: Date
    }
    struct TenantAnnouncementsResponse: Decodable, Sendable {
        let tenant: String
        let announcements: [TenantAnnouncementRow]
    }

    // HMAC 서명 페이로드 — 서버 verifyHmac 대상과 필드 일치(키는 encoder가 정렬).
    private struct TenantVerifyRequestPayload: Encodable {
        let deviceId: String
        let email: String
        let ts: Int64
    }
    private struct TenantVerifyRequestBody: Encodable {
        let payload: TenantVerifyRequestPayload
        let signature: String
    }
    private struct TenantVerifyConfirmPayload: Encodable {
        let code: String
        let deviceId: String
        let ts: Int64
    }
    private struct TenantVerifyConfirmBody: Encodable {
        let payload: TenantVerifyConfirmPayload
        let signature: String
    }

    /// 선택 가능한 이메일 도메인 목록 (드롭다운).
    func fetchTenantDomains() async throws -> TenantDomainsResponse {
        try await get(path: "tenant-domains")
    }

    /// 게이트 테넌트 편입용 이메일 OTP 발송. 성공 시 6자리 코드가 해당 이메일로 전송된다.
    /// 도메인 불일치/이미 편입/레이트리밋은 `.tenantError(code)`로 던진다.
    func requestTenantVerification(deviceId: String, email: String,
                                   hmacKeyBase64: String) async throws -> TenantVerifyRequestResponse {
        let payload = TenantVerifyRequestPayload(deviceId: deviceId, email: email,
                                                 ts: Int64(Date().timeIntervalSince1970))
        let sig = try Self.signEncodable(payload, keyBase64: hmacKeyBase64)
        let body = TenantVerifyRequestBody(payload: payload, signature: sig)
        return try await post(path: "tenant-verify-request", body: body)
    }

    /// OTP 코드 확인 → 게이트 테넌트로 편입(one-way). 성공 시 서버가 tenant_id 갱신 + 타 테넌트 길드 자동탈퇴.
    /// 코드 불일치/만료는 `.tenantError(code)`.
    func confirmTenantVerification(deviceId: String, code: String,
                                   hmacKeyBase64: String) async throws -> TenantVerifyConfirmResponse {
        let payload = TenantVerifyConfirmPayload(code: code, deviceId: deviceId,
                                                 ts: Int64(Date().timeIntervalSince1970))
        let sig = try Self.signEncodable(payload, keyBase64: hmacKeyBase64)
        let body = TenantVerifyConfirmBody(payload: payload, signature: sig)
        return try await post(path: "tenant-verify-confirm", body: body)
    }

    /// 호출자 테넌트의 전용 공지(전역 패치공지와 별개). 읽기 전용 — HMAC 불필요.
    func fetchTenantAnnouncements(deviceId: String?) async throws -> TenantAnnouncementsResponse {
        let q = deviceId.map { [URLQueryItem(name: "deviceId", value: $0)] }
        return try await get(path: "tenant-announcements", queryItems: q)
    }

    /// 게시글 작성. content는 trim 전 그대로 전송 — 서버가 trim + 검증.
    /// rate limit 위반 시 `.rateLimited(retryAfterSec:)` throw.
    func submitBoardPost(deviceId: String, content: String,
                         hmacKeyBase64: String) async throws -> PostBoardResponse {
        let payload = PostBoardPayload(content: content, deviceId: deviceId,
                                       ts: Int64(Date().timeIntervalSince1970))
        let sig = try Self.signEncodable(payload, keyBase64: hmacKeyBase64)
        let req = PostBoardRequest(payload: payload, signature: sig)
        return try await post(path: "post", body: req)
    }

    /// 좋아요 toggle. 서버가 INSERT/DELETE 결정. 응답의 (liked, count)로 UI 동기화.
    func likeBoardPost(deviceId: String, postId: Int,
                       hmacKeyBase64: String) async throws -> LikeResponse {
        let payload = LikePayload(deviceId: deviceId, postId: postId,
                                  ts: Int64(Date().timeIntervalSince1970))
        let sig = try Self.signEncodable(payload, keyBase64: hmacKeyBase64)
        let req = LikeRequest(payload: payload, signature: sig)
        return try await post(path: "like", body: req)
    }

    /// 본인 글 1분 이내 삭제. 윈도우 만료/타인 글이면 서버가 403 → `.http(403, _)` throw.
    /// 좋아요는 FK CASCADE로 자동 정리.
    func deleteBoardPost(deviceId: String, postId: Int,
                         hmacKeyBase64: String) async throws -> DeletePostResponse {
        let payload = DeletePostPayload(deviceId: deviceId, postId: postId,
                                        ts: Int64(Date().timeIntervalSince1970))
        let sig = try Self.signEncodable(payload, keyBase64: hmacKeyBase64)
        let req = DeletePostRequest(payload: payload, signature: sig)
        return try await post(path: "delete-post", body: req)
    }

    /// 댓글 작성. content는 trim 전 그대로 전송 — 서버가 trim + 검증. rate limit 위반 시 429.
    func submitComment(deviceId: String, postId: Int, content: String,
                       hmacKeyBase64: String) async throws -> CommentResponse {
        let payload = CommentPayload(deviceId: deviceId, postId: postId, content: content,
                                     ts: Int64(Date().timeIntervalSince1970))
        let sig = try Self.signEncodable(payload, keyBase64: hmacKeyBase64)
        let req = CommentRequest(payload: payload, signature: sig)
        return try await post(path: "comment", body: req)
    }

    /// 댓글 좋아요 toggle. 응답의 (liked, count)로 UI 동기화.
    func likeComment(deviceId: String, commentId: Int,
                     hmacKeyBase64: String) async throws -> LikeResponse {
        let payload = CommentLikePayload(deviceId: deviceId, commentId: commentId,
                                         ts: Int64(Date().timeIntervalSince1970))
        let sig = try Self.signEncodable(payload, keyBase64: hmacKeyBase64)
        let req = CommentLikeRequest(payload: payload, signature: sig)
        return try await post(path: "comment-like", body: req)
    }

    /// 본인 댓글 60초 이내 삭제. 윈도우 만료/타인 댓글이면 서버 403.
    func deleteComment(deviceId: String, commentId: Int,
                       hmacKeyBase64: String) async throws -> DeleteCommentResponse {
        let payload = DeleteCommentPayload(deviceId: deviceId, commentId: commentId,
                                           ts: Int64(Date().timeIntervalSince1970))
        let sig = try Self.signEncodable(payload, keyBase64: hmacKeyBase64)
        let req = DeleteCommentRequest(payload: payload, signature: sig)
        return try await post(path: "delete-comment", body: req)
    }

    // MARK: - Guild

    /// 길드 창설. 생성권 차감은 호출 측(GuildView)이 성공 응답 후 수행.
    /// 이름 충돌 `.guildConflict("name_taken")`, 쿨다운 `.guildCooldown` throw.
    func createGuild(deviceId: String, name: String,
                     hmacKeyBase64: String) async throws -> GuildCreateResponse {
        let payload = GuildCreatePayload(deviceId: deviceId, name: name,
                                         ts: Int64(Date().timeIntervalSince1970))
        let sig = try Self.signEncodable(payload, keyBase64: hmacKeyBase64)
        return try await post(path: "guild-create",
                              body: GuildCreateRequest(payload: payload, signature: sig))
    }

    /// 초대 코드로 가입. 잘못된 코드 `.guildConflict("invalid_code")`, 쿨다운 `.guildCooldown`.
    func joinGuild(deviceId: String, inviteCode: String,
                   hmacKeyBase64: String) async throws -> GuildJoinResponse {
        let payload = GuildJoinPayload(deviceId: deviceId, inviteCode: inviteCode,
                                       ts: Int64(Date().timeIntervalSince1970))
        let sig = try Self.signEncodable(payload, keyBase64: hmacKeyBase64)
        return try await post(path: "guild-join",
                              body: GuildJoinRequest(payload: payload, signature: sig))
    }

    /// 탈퇴. 길드장이면 서버 트리거가 최고참 승계, 마지막 멤버면 길드 자동 해체.
    func leaveGuild(deviceId: String, hmacKeyBase64: String) async throws -> GuildLeaveResponse {
        let payload = GuildLeavePayload(deviceId: deviceId,
                                        ts: Int64(Date().timeIntervalSince1970))
        let sig = try Self.signEncodable(payload, keyBase64: hmacKeyBase64)
        return try await post(path: "guild-leave",
                              body: GuildLeaveRequest(payload: payload, signature: sig))
    }

    /// 길드장 액션 (kick / 코드 재발급 / 해체 / 가구 재배치 / 초대 발송·취소 / 길드명·로고 변경).
    /// kick 외에는 targetDeviceId 생략, furniture는 setFurniture에서만, targetNickname은 invite에서만,
    /// inviteId는 cancelInvite에서만, newName은 rename에서만, logo는 setLogo에서만
    /// (나머지는 nil → canonical에서 키 제외, 서버 present-only와 일치).
    func manageGuild(deviceId: String, action: GuildManageAction, targetDeviceId: String? = nil,
                     furniture: String? = nil, expectedFurniture: String? = nil,
                     studio: OfficeStudioState? = nil, expectedRevision: Int? = nil,
                     furnitureOperation: OfficeStudioState.Operation? = nil, purchaseKind: Int? = nil,
                     targetNickname: String? = nil, inviteId: String? = nil,
                     requestId: String? = nil, newName: String? = nil, logo: String? = nil,
                     logoX: Int? = nil, logoY: Int? = nil,
                     hmacKeyBase64: String) async throws -> GuildManageResponse {
        let payload = GuildManagePayload(action: action.rawValue, deviceId: deviceId,
                                         targetDeviceId: targetDeviceId ?? "",
                                         layout: furniture,
                                         layoutVersion: action == .setFurniture ? 3 : nil,
                                         expectedLayout: action == .setFurniture ? expectedFurniture : nil,
                                         studio: try studio?.encoded(),
                                         expectedRevision: expectedRevision,
                                         furnitureOperation: furnitureOperation?.rawValue,
                                         purchaseKind: purchaseKind,
                                         targetNickname: targetNickname,
                                         inviteId: inviteId,
                                         requestId: requestId,
                                         newName: newName,
                                         logo: logo,
                                         logoX: logoX, logoY: logoY,
                                         ts: Int64(Date().timeIntervalSince1970))
        let sig = try Self.signEncodable(payload, keyBase64: hmacKeyBase64)
        return try await post(path: "guild-manage",
                              body: GuildManageRequest(payload: payload, signature: sig))
    }

    // MARK: - 길드 초대 (피초대자 액션 — guild-invite)

    struct GuildInvitePayload: Encodable {
        let action: String
        let deviceId: String
        /// accept/decline 전용 — nil이면 키 제외 (list). 서버 present-only와 일치.
        let inviteId: String?
        let ts: Int64
    }
    struct GuildInviteRequest: Encodable {
        let payload: GuildInvitePayload
        let signature: String
    }
    struct GuildInviteListResponse: Decodable, Sendable {
        let invites: [GuildReceivedInvite]
    }

    private func inviteAction<R: Decodable>(action: String, inviteId: String?,
                                            deviceId: String, hmacKeyBase64: String) async throws -> R {
        let payload = GuildInvitePayload(action: action, deviceId: deviceId, inviteId: inviteId,
                                         ts: Int64(Date().timeIntervalSince1970))
        let sig = try Self.signEncodable(payload, keyBase64: hmacKeyBase64)
        return try await post(path: "guild-invite",
                              body: GuildInviteRequest(payload: payload, signature: sig))
    }

    /// 내가 받은 대기중 초대 목록. 무소속이든 소속이든 조회 가능(빈 배열 폴백).
    func listGuildInvites(deviceId: String,
                          hmacKeyBase64: String) async throws -> [GuildReceivedInvite] {
        let resp: GuildInviteListResponse = try await inviteAction(
            action: "list", inviteId: nil, deviceId: deviceId, hmacKeyBase64: hmacKeyBase64)
        return resp.invites
    }

    /// 초대 수락 → 해당 길드 가입. 자격 재검사 실패 시 guildConflict/guildCooldown.
    func acceptGuildInvite(deviceId: String, inviteId: String,
                           hmacKeyBase64: String) async throws -> GuildJoinResponse {
        try await inviteAction(action: "accept", inviteId: inviteId,
                               deviceId: deviceId, hmacKeyBase64: hmacKeyBase64)
    }

    /// 초대 거절 (거절 후 그 길드는 24h 재초대 쿨다운).
    @discardableResult
    func declineGuildInvite(deviceId: String, inviteId: String,
                            hmacKeyBase64: String) async throws -> GuildManageResponse {
        try await inviteAction(action: "decline", inviteId: inviteId,
                               deviceId: deviceId, hmacKeyBase64: hmacKeyBase64)
    }

    // MARK: - 길드 가입신청 (신청자 액션 — guild-request)

    struct GuildRequestPayload: Encodable {
        let action: String
        let deviceId: String
        /// create 전용 — 신청 대상 길드 id. nil이면 키 제외 (서버 present-only).
        let guildId: String?
        /// cancel 전용 — 취소할 신청 id. nil이면 키 제외.
        let requestId: String?
        let ts: Int64
    }
    struct GuildRequestBody: Encodable {
        let payload: GuildRequestPayload
        let signature: String
    }
    struct GuildRequestListResponse: Decodable, Sendable {
        let requests: [GuildOutgoingRequest]
    }

    private func requestAction<R: Decodable>(action: String, guildId: String?, requestId: String?,
                                             deviceId: String, hmacKeyBase64: String) async throws -> R {
        let payload = GuildRequestPayload(action: action, deviceId: deviceId, guildId: guildId,
                                          requestId: requestId,
                                          ts: Int64(Date().timeIntervalSince1970))
        let sig = try Self.signEncodable(payload, keyBase64: hmacKeyBase64)
        return try await post(path: "guild-request",
                              body: GuildRequestBody(payload: payload, signature: sig))
    }

    /// 가입신청 발송 — 리스트에서 고른 길드에 신청. 이미 소속 `.guildConflict("already_in_guild")`,
    /// 중복 신청 `.guildConflict("already_requested")`, 쿨다운 `.guildCooldown`.
    @discardableResult
    func sendJoinRequest(deviceId: String, guildId: String,
                         hmacKeyBase64: String) async throws -> GuildManageResponse {
        try await requestAction(action: "create", guildId: guildId, requestId: nil,
                                deviceId: deviceId, hmacKeyBase64: hmacKeyBase64)
    }

    /// 내가 보낸 신청 취소.
    @discardableResult
    func cancelJoinRequest(deviceId: String, requestId: String,
                           hmacKeyBase64: String) async throws -> GuildManageResponse {
        try await requestAction(action: "cancel", guildId: nil, requestId: requestId,
                                deviceId: deviceId, hmacKeyBase64: hmacKeyBase64)
    }

    /// 내가 보낸 대기중 신청 목록 (온보딩 "내 신청" 표시·취소용).
    func listMyJoinRequests(deviceId: String,
                            hmacKeyBase64: String) async throws -> [GuildOutgoingRequest] {
        let resp: GuildRequestListResponse = try await requestAction(
            action: "list", guildId: nil, requestId: nil,
            deviceId: deviceId, hmacKeyBase64: hmacKeyBase64)
        return resp.requests
    }

    /// 길드장 — 받은 가입신청 수락 → 신청자 편입. 자격 재검사 실패 시 guildConflict/guildCooldown.
    @discardableResult
    func approveJoinRequest(deviceId: String, requestId: String,
                            hmacKeyBase64: String) async throws -> GuildManageResponse {
        try await manageGuild(deviceId: deviceId, action: .approveRequest, requestId: requestId,
                              hmacKeyBase64: hmacKeyBase64)
    }

    /// 길드장 — 받은 가입신청 거절 (거절 후 그 신청자는 이 길드에 24h 재신청 쿨다운).
    @discardableResult
    func rejectJoinRequest(deviceId: String, requestId: String,
                           hmacKeyBase64: String) async throws -> GuildManageResponse {
        try await manageGuild(deviceId: deviceId, action: .rejectRequest, requestId: requestId,
                              hmacKeyBase64: hmacKeyBase64)
    }

    /// guild-office 공통 호출 — 액션별 래퍼가 아래에.
    private func officeAction(deviceId: String, action: String, item: String, slot: Int,
                              hmacKeyBase64: String) async throws -> GuildOfficeResponse {
        let payload = GuildOfficePayload(action: action, deviceId: deviceId, item: item,
                                         slot: slot, ts: Int64(Date().timeIntervalSince1970))
        let sig = try Self.signEncodable(payload, keyBase64: hmacKeyBase64)
        return try await post(path: "guild-office",
                              body: GuildOfficeRequest(payload: payload, signature: sig))
    }

    /// 데코 배치/교체 구매 (P2b, 멤버 누구나 — 기부 모델). 코인 차감은 호출 측이 성공 후 수행.
    func placeDecor(deviceId: String, slot: Int, itemKind: String,
                    hmacKeyBase64: String) async throws -> GuildOfficeResponse {
        try await officeAction(deviceId: deviceId, action: "place_decor", item: itemKind,
                               slot: slot, hmacKeyBase64: hmacKeyBase64)
    }

    /// 데코 제거 (멤버 누구나 — 꾸미기 권한을 멤버 전체로 열면서 기부자/길드장 제한을 해제).
    func removeDecor(deviceId: String, slot: Int,
                     hmacKeyBase64: String) async throws -> GuildOfficeResponse {
        try await officeAction(deviceId: deviceId, action: "remove_decor", item: "", slot: slot,
                               hmacKeyBase64: hmacKeyBase64)
    }

    func moveDecor(deviceId: String, slot: Int, position: GuildDecorPosition,
                   hmacKeyBase64: String) async throws -> GuildDecorPosition {
        let data = try JSONEncoder().encode(position)
        let response = try await officeAction(deviceId: deviceId, action: "move_decor",
            item: String(decoding: data, as: UTF8.self), slot: slot, hmacKeyBase64: hmacKeyBase64)
        guard let saved = response.position else { throw RankingError.decoding("Missing decor position") }
        return saved
    }

    /// 인테리어 테마 변경 (길드장 전용). kind = "floor"(0..8) | "wall"(0..3).
    func setOfficeTheme(deviceId: String, kind: String, themeIndex: Int,
                        hmacKeyBase64: String) async throws -> GuildOfficeResponse {
        try await officeAction(deviceId: deviceId, action: "set_theme", item: kind,
                               slot: themeIndex, hmacKeyBase64: hmacKeyBase64)
    }

    /// 내 길드 상세. 무길드면 `.guildConflict("not_in_guild")` throw — 호출 측이 온보딩 분기.
    func fetchGuildInfo(deviceId: String, hmacKeyBase64: String) async throws -> GuildInfoResponse {
        let payload = GuildInfoPayload(deviceId: deviceId,
                                       ts: Int64(Date().timeIntervalSince1970))
        let sig = try Self.signEncodable(payload, keyBase64: hmacKeyBase64)
        return try await post(path: "guild-info",
                              body: GuildInfoRequest(payload: payload, signature: sig))
    }

    /// 다른 길드 사무실 방문 — 같은 테넌트의 임의 길드 공개 프로젝션. 멤버십 불필요.
    /// 없는 길드는 `.guildConflict("guild_not_found")`, 다른 테넌트는 `.tenantError("cross_tenant")`.
    func visitGuild(deviceId: String, guildId: String, hmacKeyBase64: String) async throws -> GuildVisitResponse {
        let payload = GuildVisitPayload(deviceId: deviceId, guildId: guildId,
                                        ts: Int64(Date().timeIntervalSince1970))
        let sig = try Self.signEncodable(payload, keyBase64: hmacKeyBase64)
        return try await post(path: "guild-visit",
                              body: GuildVisitRequest(payload: payload, signature: sig))
    }

    /// 방명록 작성 — 타 길드에만. 쿨다운은 429 `rateLimited`(전체 10분) / `guildConflict("guestbook_cooldown")`(같은 길드 24h).
    func writeGuestbook(deviceId: String, guildId: String, content: String,
                        hmacKeyBase64: String) async throws -> GuildGuestbookWriteResponse {
        let payload = GuildGuestbookPayload(action: "write", deviceId: deviceId, guildId: guildId,
                                            content: content, entryId: nil, replyId: nil,
                                            ts: Int64(Date().timeIntervalSince1970))
        let sig = try Self.signEncodable(payload, keyBase64: hmacKeyBase64)
        return try await post(path: "guild-guestbook",
                              body: GuildGuestbookRequest(payload: payload, signature: sig))
    }

    /// 방명록 삭제 — 작성자(윈도우 내) 또는 해당 길드 길드장.
    func deleteGuestbook(deviceId: String, guildId: String, entryId: Int,
                         hmacKeyBase64: String) async throws {
        let payload = GuildGuestbookPayload(action: "delete", deviceId: deviceId, guildId: guildId,
                                            content: nil, entryId: entryId, replyId: nil,
                                            ts: Int64(Date().timeIntervalSince1970))
        let sig = try Self.signEncodable(payload, keyBase64: hmacKeyBase64)
        let _: GuildOfficeResponse = try await post(path: "guild-guestbook",
                                                    body: GuildGuestbookRequest(payload: payload, signature: sig))
    }

    /// 방명록 답글 — 그 길드 멤버 또는 원글 작성자. 30초 쿨다운은 429 `rateLimited`.
    func replyGuestbook(deviceId: String, guildId: String, entryId: Int, content: String,
                        hmacKeyBase64: String) async throws -> GuildGuestbookReplyResponse {
        let payload = GuildGuestbookPayload(action: "reply", deviceId: deviceId, guildId: guildId,
                                            content: content, entryId: entryId, replyId: nil,
                                            ts: Int64(Date().timeIntervalSince1970))
        let sig = try Self.signEncodable(payload, keyBase64: hmacKeyBase64)
        return try await post(path: "guild-guestbook",
                              body: GuildGuestbookRequest(payload: payload, signature: sig))
    }

    func deleteGuestbookReply(deviceId: String, guildId: String, replyId: Int,
                              hmacKeyBase64: String) async throws {
        let payload = GuildGuestbookPayload(action: "delete_reply", deviceId: deviceId, guildId: guildId,
                                            content: nil, entryId: nil, replyId: replyId,
                                            ts: Int64(Date().timeIntervalSince1970))
        let sig = try Self.signEncodable(payload, keyBase64: hmacKeyBase64)
        let _: GuildOfficeResponse = try await post(path: "guild-guestbook",
                                                    body: GuildGuestbookRequest(payload: payload, signature: sig))
    }

    /// 원글 하나의 답글 전체 — 응답에는 최근 3개만 실리므로 "더 보기"가 부른다.
    func listGuestbookReplies(deviceId: String, guildId: String, entryId: Int,
                              hmacKeyBase64: String) async throws -> [GuildGuestbookReply] {
        let payload = GuildGuestbookPayload(action: "list_replies", deviceId: deviceId, guildId: guildId,
                                            content: nil, entryId: entryId, replyId: nil,
                                            ts: Int64(Date().timeIntervalSince1970))
        let sig = try Self.signEncodable(payload, keyBase64: hmacKeyBase64)
        let resp: GuildGuestbookRepliesResponse = try await post(
            path: "guild-guestbook", body: GuildGuestbookRequest(payload: payload, signature: sig))
        return resp.replies
    }

    /// 길드 월간 랭킹 — 미등록/미가입도 조회 가능 (온보딩 "구경" 리스트).
    func fetchGuildLeaderboard(deviceId: String?) async throws -> GuildLeaderboardResponse {
        var items: [URLQueryItem] = []
        if let deviceId, !deviceId.isEmpty {
            items.append(URLQueryItem(name: "deviceId", value: deviceId))
        }
        return try await get(path: "guild-leaderboard", queryItems: items.isEmpty ? nil : items)
    }

    // MARK: - DM (쪽지, E2EE)

    /// 스레드 요약 (dm-inbox). 본문은 ciphertext — 클라가 복호(수신분)/로컬 echo(발신분)로 미리보기.
    struct DMThread: Decodable, Sendable, Identifiable {
        let peerDevice: String
        let peerNickname: String?
        let peerIdPub: String?
        let lastId: String
        let lastCiphertext: String
        let lastSenderIdPub: String
        let lastFromMe: Bool
        let lastAt: Date
        let unreadCount: Int
        var id: String { peerDevice }
    }
    /// dm-inbox 응답. `invites`는 통합 인박스용 길드 초대 — 서버가 이 필드를 내려주기
    /// 전(v0.17.10 이하) 빌드와 섞일 수 있어 optional이다. nil이면 호출부가
    /// `listGuildInvites`로 폴백한다.
    struct DMInboxResponse: Decodable, Sendable {
        let threads: [DMThread]
        let invites: [GuildReceivedInvite]?
    }

    /// 스레드 한 메시지 (dm-thread). fromMe면 로컬 echo, 아니면 HPKE 복호.
    struct DMMessage: Decodable, Sendable, Identifiable {
        let id: String
        let fromMe: Bool
        let ciphertext: String
        let senderIdPub: String
        let createdAt: Date
        let readAt: Date?
    }
    struct DMThreadResponse: Decodable, Sendable {
        let peerNickname: String?
        let messages: [DMMessage]
    }
    struct DMKeyResponse: Decodable, Sendable { let deviceId: String; let x25519Pub: String }
    struct DMSendResponse: Decodable, Sendable { let id: String; let createdAt: Date }

    struct DMKeysPayload: Encodable {
        let action: String
        let deviceId: String
        let x25519Pub: String?
        let targetNickname: String?
        let ts: Int64
    }
    struct DMKeysRequest: Encodable { let payload: DMKeysPayload; let signature: String }
    struct DMSendPayload: Encodable {
        let deviceId: String
        let targetNickname: String
        let ciphertext: String
        let senderIdPub: String
        let ts: Int64
    }
    struct DMSendRequest: Encodable { let payload: DMSendPayload; let signature: String }
    struct DMInboxPayload: Encodable { let deviceId: String; let ts: Int64 }
    struct DMInboxRequest: Encodable { let payload: DMInboxPayload; let signature: String }

    // MARK: - sync (주기 폴링 통합)

    /// `want`는 배열이 아니라 CSV 문자열이다 — 서버 `_shared/hmac.ts`의 canonicalize()가 flat
    /// object만 지원해서(배열/중첩은 미지원) 배열을 넣으면 서명이 항상 어긋난다.
    struct SyncPayload: Encodable {
        let boardSeenAt: Int64
        let deviceId: String
        let ts: Int64
        let want: String
    }
    struct SyncRequest: Encodable { let payload: SyncPayload; let signature: String }

    struct SyncBadges: Decodable, Sendable {
        let dmUnread: Int
        let boardUnread: Int
        /// 내 길드 방명록의 최신 작성 시각 — 클라 `guildGuestbookSeenAt`과 비교해 새 글 점을 찍는다.
        /// 무소속·방명록 없음·구버전 서버는 nil.
        let guestbookLatestAt: Date?
        /// 내가 남긴 방명록에 답글이 달린 길드별 최신 시각 (M3). 구버전 서버는 nil.
        let guestbookReplies: [GuestbookReplyBadge]?
    }
    struct GuestbookReplyBadge: Decodable, Sendable {
        let guildId: String
        let latestAt: Date
    }
    struct SyncInboxSection: Decodable, Sendable { let threads: [DMThread] }

    /// 요청한 섹션만 채워져 온다(`want`에 없으면 nil). 배지·초대는 항상 포함.
    struct SyncResponse: Decodable, Sendable {
        let badges: SyncBadges
        let invites: [GuildReceivedInvite]
        let inbox: SyncInboxSection?
        let board: BoardResponse?
        let leaderboard: LeaderboardResponse?
        let tenantAnnouncements: [TenantAnnouncementRow]?
        let tenant: String?
        /// 소속 재인증 기한. nil이면 재인증 요구 없음(서버가 필드 자체를 안 내려보냄).
        /// 기한이 지나면 서버가 이미 기본 테넌트로 강등해 응답하므로, 클라는 이 값으로
        /// "왜 강등됐는지"를 안내하고 재인증 진입점을 띄우는 역할만 한다.
        let reverifyDueAt: Date?
        /// 운영 킬스위치 — 끌 시즌의 `Season.Kind` rawValue 목록. 구버전 서버는 필드가 없어 nil.
        let disabledSeasons: [String]?
    }

    /// 열려 있는 화면(`want`)의 데이터 + 배지를 한 번에. 화면별 폴링을 이 호출 하나로 대체한다.
    func sync(deviceId: String, want: String, boardSeenAt: Date?,
              hmacKeyBase64: String) async throws -> SyncResponse {
        let payload = SyncPayload(
            boardSeenAt: boardSeenAt.map { Int64($0.timeIntervalSince1970) } ?? 0,
            deviceId: deviceId,
            ts: nowTs(),
            want: want)
        let sig = try Self.signEncodable(payload, keyBase64: hmacKeyBase64)
        return try await post(path: "sync", body: SyncRequest(payload: payload, signature: sig))
    }
    struct DMThreadPayload: Encodable { let deviceId: String; let peerDevice: String; let ts: Int64 }
    struct DMThreadRequest: Encodable { let payload: DMThreadPayload; let signature: String }
    struct DMReadPayload: Encodable {
        let deviceId: String; let peerDevice: String; let upToTs: Int64; let ts: Int64
    }
    struct DMReadRequest: Encodable { let payload: DMReadPayload; let signature: String }
    struct DMDeletePayload: Encodable { let deviceId: String; let peerDevice: String; let ts: Int64 }
    struct DMDeleteRequest: Encodable { let payload: DMDeletePayload; let signature: String }
    struct DMOkResponse: Decodable, Sendable { let ok: Bool }

    /// 수신 정책 + 차단 (dm-settings). 모든 액션이 갱신 후 현재 상태를 돌려준다.
    struct DMBlockedPeer: Decodable, Sendable, Identifiable {
        let device: String
        let nickname: String?
        var id: String { device }
    }
    struct DMSettingsResponse: Decodable, Sendable {
        let allowFrom: String            // anyone | guild | none
        let blocked: [DMBlockedPeer]
    }
    struct DMSettingsPayload: Encodable {
        let action: String
        let deviceId: String
        let allowFrom: String?
        let targetNickname: String?
        let targetDevice: String?
        let ts: Int64
    }
    struct DMSettingsRequest: Encodable { let payload: DMSettingsPayload; let signature: String }

    private func nowTs() -> Int64 { Int64(Date().timeIntervalSince1970) }

    /// 내 신원 공개키 게시(신규/rotate).
    func dmPublishKey(deviceId: String, x25519Pub: String, hmacKeyBase64: String) async throws {
        let payload = DMKeysPayload(action: "publish", deviceId: deviceId, x25519Pub: x25519Pub,
                                    targetNickname: nil, ts: nowTs())
        let sig = try Self.signEncodable(payload, keyBase64: hmacKeyBase64)
        let _: DMOkResponse = try await post(path: "dm-keys",
                                             body: DMKeysRequest(payload: payload, signature: sig))
    }

    /// 상대 공개키 조회 (닉네임). 미게시면 `.guildConflict("no_key")` throw.
    func dmFetchKey(deviceId: String, targetNickname: String,
                    hmacKeyBase64: String) async throws -> DMKeyResponse {
        let payload = DMKeysPayload(action: "fetch", deviceId: deviceId, x25519Pub: nil,
                                    targetNickname: targetNickname, ts: nowTs())
        let sig = try Self.signEncodable(payload, keyBase64: hmacKeyBase64)
        return try await post(path: "dm-keys", body: DMKeysRequest(payload: payload, signature: sig))
    }

    /// 암호문 발신. 반려는 `.guildConflict("cannot_send")` 등.
    @discardableResult
    func dmSend(deviceId: String, targetNickname: String, ciphertext: String, senderIdPub: String,
                hmacKeyBase64: String) async throws -> DMSendResponse {
        let payload = DMSendPayload(deviceId: deviceId, targetNickname: targetNickname,
                                    ciphertext: ciphertext, senderIdPub: senderIdPub, ts: nowTs())
        let sig = try Self.signEncodable(payload, keyBase64: hmacKeyBase64)
        return try await post(path: "dm-send", body: DMSendRequest(payload: payload, signature: sig))
    }

    /// 쪽지 스레드 요약 + (서버가 지원하면) 받은 길드 초대를 한 번에.
    func dmInbox(deviceId: String, hmacKeyBase64: String) async throws -> DMInboxResponse {
        let payload = DMInboxPayload(deviceId: deviceId, ts: nowTs())
        let sig = try Self.signEncodable(payload, keyBase64: hmacKeyBase64)
        return try await post(path: "dm-inbox",
                              body: DMInboxRequest(payload: payload, signature: sig))
    }

    func dmThread(deviceId: String, peerDevice: String,
                  hmacKeyBase64: String) async throws -> DMThreadResponse {
        let payload = DMThreadPayload(deviceId: deviceId, peerDevice: peerDevice, ts: nowTs())
        let sig = try Self.signEncodable(payload, keyBase64: hmacKeyBase64)
        return try await post(path: "dm-thread", body: DMThreadRequest(payload: payload, signature: sig))
    }

    func dmRead(deviceId: String, peerDevice: String, upToTs: Int64,
                hmacKeyBase64: String) async throws {
        let payload = DMReadPayload(deviceId: deviceId, peerDevice: peerDevice, upToTs: upToTs, ts: nowTs())
        let sig = try Self.signEncodable(payload, keyBase64: hmacKeyBase64)
        let _: DMOkResponse = try await post(path: "dm-read",
                                             body: DMReadRequest(payload: payload, signature: sig))
    }

    /// 특정 상대와의 대화를 내 쪽에서 삭제(tombstone). 상대 사본은 유지("나만 삭제").
    func dmDeleteThread(deviceId: String, peerDevice: String, hmacKeyBase64: String) async throws {
        let payload = DMDeletePayload(deviceId: deviceId, peerDevice: peerDevice, ts: nowTs())
        let sig = try Self.signEncodable(payload, keyBase64: hmacKeyBase64)
        let _: DMOkResponse = try await post(path: "dm-delete",
                                             body: DMDeleteRequest(payload: payload, signature: sig))
    }

    // MARK: - 수신 정책 · 차단 (dm-settings)

    private func dmSettingsAction(action: String, deviceId: String, hmacKeyBase64: String,
                                  allowFrom: String? = nil, targetNickname: String? = nil,
                                  targetDevice: String? = nil) async throws -> DMSettingsResponse {
        let payload = DMSettingsPayload(action: action, deviceId: deviceId, allowFrom: allowFrom,
                                        targetNickname: targetNickname, targetDevice: targetDevice,
                                        ts: nowTs())
        let sig = try Self.signEncodable(payload, keyBase64: hmacKeyBase64)
        return try await post(path: "dm-settings",
                              body: DMSettingsRequest(payload: payload, signature: sig))
    }

    func dmGetSettings(deviceId: String, hmacKeyBase64: String) async throws -> DMSettingsResponse {
        try await dmSettingsAction(action: "get", deviceId: deviceId, hmacKeyBase64: hmacKeyBase64)
    }
    @discardableResult
    func dmSetAllowFrom(deviceId: String, allowFrom: String,
                        hmacKeyBase64: String) async throws -> DMSettingsResponse {
        try await dmSettingsAction(action: "set", deviceId: deviceId,
                                   hmacKeyBase64: hmacKeyBase64, allowFrom: allowFrom)
    }
    @discardableResult
    func dmBlock(deviceId: String, targetNickname: String,
                 hmacKeyBase64: String) async throws -> DMSettingsResponse {
        try await dmSettingsAction(action: "block", deviceId: deviceId,
                                   hmacKeyBase64: hmacKeyBase64, targetNickname: targetNickname)
    }
    @discardableResult
    func dmUnblock(deviceId: String, targetDevice: String,
                   hmacKeyBase64: String) async throws -> DMSettingsResponse {
        try await dmSettingsAction(action: "unblock", deviceId: deviceId,
                                   hmacKeyBase64: hmacKeyBase64, targetDevice: targetDevice)
    }

    /// 계정 영구 삭제. 서버측 row + submissions 로그 모두 제거.
    func deleteAccount(deviceId: String, hmacKeyBase64: String) async throws {
        let payload = SubmitPayload(deviceId: deviceId, delta: 0, prevTotal: 0,
                                    ts: Int64(Date().timeIntervalSince1970))
        let sig = try Self.sign(payload: payload, keyBase64: hmacKeyBase64)
        let req = SubmitRequest(payload: payload, signature: sig, profileJson: nil,
                                appVersion: nil, osVersion: nil)
        try await postVoid(path: "delete", body: req)
    }

    /// 429 응답 body 디코딩용. Swift는 generic 함수 내부 nested struct 불가 → outer scope에 둠.
    /// 등록된 랭킹 계정에 GitHub 계정을 연결(#293). 서버가 토큰을 GitHub API로 직접 검증해
    /// login/id를 확정한다 — 등록 후에 GitHub을 연결한 계정이 서버에 그 사실을 전하는 유일한 경로.
    /// 같은 계정이면 멱등. 다른 랭킹 계정에 이미 묶인 GitHub이면 `.githubLinkedElsewhere`.
    func linkGitHub(deviceId: String, githubToken: String,
                    hmacKeyBase64: String) async throws -> LinkGitHubResponse {
        let payload = LinkGitHubPayload(deviceId: deviceId, githubToken: githubToken,
                                        ts: Int64(Date().timeIntervalSince1970))
        let sig = try Self.signLinkGitHub(payload: payload, keyBase64: hmacKeyBase64)
        let req = LinkGitHubRequest(payload: payload, signature: sig)
        return try await post(path: "link-github", body: req)
    }

    private struct RateLimitedBody: Decodable { let retryAfterSec: Int? }

    // MARK: - HMAC

    /// payload를 sortedKeys JSON으로 정렬 후 HMAC-SHA256. 서버측도 동일 규칙으로 검증.
    /// hex 소문자 출력.
    static func sign(payload: SubmitPayload, keyBase64: String) throws -> String {
        try signEncodable(payload, keyBase64: keyBase64)
    }

    /// ClaimRewardPayload 서명. 위 sign과 동일 알고리즘이지만 별도 타입.
    static func signClaim(payload: ClaimRewardPayload, keyBase64: String) throws -> String {
        try signEncodable(payload, keyBase64: keyBase64)
    }

    /// SetPodiumMessagePayload 서명. 동일 알고리즘.
    static func signPodium(payload: SetPodiumMessagePayload, keyBase64: String) throws -> String {
        try signEncodable(payload, keyBase64: keyBase64)
    }

    /// RenameNicknamePayload 서명. 동일 알고리즘 — 사용자 입력 한글이 서명 대상이 되는 점은 podium과 같다.
    static func signRename(payload: RenameNicknamePayload, keyBase64: String) throws -> String {
        try signEncodable(payload, keyBase64: keyBase64)
    }

    /// LinkGitHubPayload 서명. 동일 알고리즘.
    static func signLinkGitHub(payload: LinkGitHubPayload, keyBase64: String) throws -> String {
        try signEncodable(payload, keyBase64: keyBase64)
    }

    private static func signEncodable<T: Encodable>(_ payload: T, keyBase64: String) throws -> String {
        guard let keyData = Data(base64Encoded: keyBase64) else {
            throw RankingError.decoding("invalid HMAC key base64")
        }
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let body = try enc.encode(payload)
        let key = SymmetricKey(data: keyData)
        let mac = HMAC<SHA256>.authenticationCode(for: body, using: key)
        return Data(mac).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - HTTP helpers

    /// 기본 요청 타임아웃. Supabase Edge Function은 cold start가 붙어 Cursor(10/15s)·
    /// Codex(12s)보다 여유를 두되, 폴링 사이클이 한 호출에 오래 붙잡히지 않도록 제한한다.
    /// (`URLRequest` 기본값은 60s라, 서버가 늘어지면 sync·leaderboard·claim이 순차로 도는
    ///  사이클 전체가 그만큼 밀렸다.)
    private static let defaultTimeout: TimeInterval = 20
    /// 뒤에 OpenAI 호출이 붙는 endpoint(운세 생성·퀴즈 생성)는 별도로 길게 잡는다.
    private static let llmTimeout: TimeInterval = 60

    /// 서명은 body 내부 `signature` 필드로 전달되며 헤더에는 anon key만 실음 — 호출 측에서
    /// `signed` 플래그를 따로 넘길 필요 없음 (v0.8.12 dead parameter 정리).
    private func buildPostRequest<Req: Encodable>(
        path: String, body: Req, timeout: TimeInterval = RankingAPI.defaultTimeout
    ) throws -> URLRequest {
        guard let base = Self.baseURL, let anon = Self.anonKey else {
            throw RankingError.notConfigured
        }
        let url = base.appendingPathComponent("functions/v1/\(path)")
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(anon)", forHTTPHeaderField: "Authorization")
        req.setValue(anon, forHTTPHeaderField: "apikey")
        if path == "pvp-challenge" || path == "manual-arena" || path == "pvp-history" {
            let historyCapability = path == "pvp-history" ? ";history-summary=1" : ""
            req.setValue("aiusage-pet-roster=\(PetKind.allCases.count)\(historyCapability)", forHTTPHeaderField: "X-Client-Info")
        }

        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        do {
            req.httpBody = try enc.encode(body)
        } catch {
            throw RankingError.decoding("encode: \(error.localizedDescription)")
        }
        return req
    }

    private func post<Req: Encodable, Resp: Decodable>(
        path: String, body: Req, timeout: TimeInterval = RankingAPI.defaultTimeout
    ) async throws -> Resp {
        let req = try buildPostRequest(path: path, body: body, timeout: timeout)
        return try await execute(req)
    }

    /// 응답 본문이 없는 endpoint 전용. `deleteAccount` 등에서 사용.
    private func postVoid<Req: Encodable>(path: String, body: Req) async throws {
        let req = try buildPostRequest(path: path, body: body)
        try await executeVoid(req)
    }

    private func get<Resp: Decodable>(
        path: String, queryItems: [URLQueryItem]? = nil,
        timeout: TimeInterval = RankingAPI.defaultTimeout
    ) async throws -> Resp {
        guard let base = Self.baseURL, let anon = Self.anonKey else {
            throw RankingError.notConfigured
        }
        // appendingPathComponent로 path만 붙이고, query는 URLComponents로 따로 구성.
        // 단순 문자열 결합 시 `?`가 percent-encode되어 path의 일부가 되는 버그를 회피.
        let pathURL = base.appendingPathComponent("functions/v1/\(path)")
        var components = URLComponents(url: pathURL, resolvingAgainstBaseURL: false)
        components?.queryItems = queryItems
        guard let url = components?.url else { throw RankingError.notConfigured }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        // 라이브 데이터(리더보드/게시판/운세) — 캐시된 옛 응답을 절대 쓰지 않는다.
        // 기본 정책은 URLSession.shared의 URLCache가 Cache-Control 없는 200 GET을 heuristic
        // 캐시해 새 필드(previousMonth.myRank 등)가 없는 옛 응답을 계속 내보내는 문제가 있었다.
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(anon)", forHTTPHeaderField: "Authorization")
        req.setValue(anon, forHTTPHeaderField: "apikey")
        return try await execute(req)
    }

    // MARK: - 오늘의 개발 운세

    /// `daily_fortunes` row. 서버측에서 camelCase 변환 + `sajuJson` 은 다시 문자열로 직렬화.
    struct FortuneRow: Decodable, Sendable {
        let deviceId: String
        let fortuneDate: String     // "YYYY-MM-DD"
        let sajuJson: String        // SajuChart JSON
        let fortuneText: String
        let model: String?
        let createdAt: Date
        let cached: Bool            // 서버 캐시 hit 였는지 — 클라이언트 표시용 (선택)
    }

    struct FortuneResponse: Decodable, Sendable {
        let row: FortuneRow
    }

    private struct FortunePayload: Encodable {
        let date: String
        let dailyJson: String
        let deviceId: String
        let sajuJson: String
        let ts: Int64
    }
    private struct FortuneRequest: Encodable {
        let payload: FortunePayload
        let signature: String
    }

    /// 운세 한 번에 요청 — 서버가 (deviceId, date) row 조회 → 없으면 OpenAI 호출 → save → 반환.
    /// OpenAI 키는 서버 환경변수에 박혀 있어 클라이언트가 알 필요 없음.
    /// `sajuJson`/`dailyJson` 은 클라이언트가 결정론적 계산 후 JSON 문자열로 전달 (프롬프트 변수).
    func requestFortune(deviceId: String, hmacKeyBase64: String, date: String,
                        sajuJson: String, dailyJson: String) async throws -> FortuneRow {
        let payload = FortunePayload(
            date: date, dailyJson: dailyJson, deviceId: deviceId,
            sajuJson: sajuJson, ts: Int64(Date().timeIntervalSince1970)
        )
        let sig = try Self.signEncodable(payload, keyBase64: hmacKeyBase64)
        let req = FortuneRequest(payload: payload, signature: sig)
        // 캐시 미스면 서버가 OpenAI를 호출하고 나서 응답한다 — 기본 타임아웃으론 잘린다.
        let resp: FortuneResponse = try await post(path: "fortune", body: req, timeout: Self.llmTimeout)
        return resp.row
    }

    // MARK: - 리캡 내레이션 (Claude 생성 + 영구 캐시)

    private struct RecapNarrationPayload: Encodable {
        let deviceId: String
        let petKind: String
        let summaryJson: String
        let ts: Int64
        let year: Int
    }
    private struct RecapNarrationRequest: Encodable {
        let payload: RecapNarrationPayload
        let signature: String
    }

    func requestRecapNarration(deviceId: String, hmacKeyBase64: String, year: Int,
                               petKind: String, summaryJson: String) async throws -> RecapNarrationResponse {
        let payload = RecapNarrationPayload(deviceId: deviceId, petKind: petKind,
            summaryJson: summaryJson, ts: Int64(Date().timeIntervalSince1970), year: year)
        let signature = try Self.signEncodable(payload, keyBase64: hmacKeyBase64)
        // 서버는 생성 작업을 백그라운드로 넘겨 즉시 pending을 반환한다.
        return try await post(path: "recap-narration", body: RecapNarrationRequest(payload: payload, signature: signature))
    }

    // MARK: - 오늘의 AI 뉴스 퀴즈 (daily-quiz)

    /// 전역 1세트/일. 문제·보기만 내려오고 정답은 서버에만 — 채점도 서버가 한다.
    struct DailyQuizResponse: Decodable, Sendable {
        let date: String
        let brief: String
        let sourceName: String
        let sourceTitle: String
        let sourceUrl: String
        let questions: [QuizQuestion]
        /// 이미 제출했으면 결과(+ 정답), 미제출이면 nil.
        let submission: QuizSubmission?
    }
    struct QuizQuestion: Decodable, Sendable {
        let question: String
        let choices: [String]
    }
    struct QuizSubmission: Decodable, Sendable {
        let correctCount: Int
        let rewardCoins: Int
        let answers: [Int]     // 내가 낸 답
        let correct: [Int]?    // 정답 (제출 후 공개)
    }
    /// 채점 결과. 코인은 서버가 reward_grants에 적재 → 다음 leaderboard 폴링에서 자동 수령.
    struct DailyQuizSubmitResponse: Decodable, Sendable {
        let alreadySubmitted: Bool
        let correctCount: Int
        let rewardCoins: Int
        let correct: [Int]     // 정답
        let submitted: [Int]   // 내가 낸 답
    }

    private struct DailyQuizTodayPayload: Encodable {
        let action: String
        let date: String
        let deviceId: String
        let ts: Int64
    }
    private struct DailyQuizSubmitPayload: Encodable {
        let action: String
        let answersJson: String
        let date: String
        let deviceId: String
        let ts: Int64
    }
    private struct DailyQuizTodayRequest: Encodable {
        let payload: DailyQuizTodayPayload
        let signature: String
    }
    private struct DailyQuizSubmitRequest: Encodable {
        let payload: DailyQuizSubmitPayload
        let signature: String
    }

    /// 오늘 퀴즈 조회 — 서버가 캐시 조회 → 미스 시 RSS fetch + OpenAI 생성 → 반환.
    func fetchDailyQuiz(deviceId: String, hmacKeyBase64: String,
                        date: String) async throws -> DailyQuizResponse {
        let payload = DailyQuizTodayPayload(
            action: "today", date: date, deviceId: deviceId,
            ts: Int64(Date().timeIntervalSince1970))
        let sig = try Self.signEncodable(payload, keyBase64: hmacKeyBase64)
        let req = DailyQuizTodayRequest(payload: payload, signature: sig)
        // 캐시 미스면 RSS fetch + OpenAI 생성까지 이 요청 안에서 끝난다(제출은 채점만이라 기본값).
        return try await post(path: "daily-quiz", body: req, timeout: Self.llmTimeout)
    }

    /// 답안 제출 — 서버 채점 + 코인 지급(reward_grants). 이미 풀었으면 alreadySubmitted=true로 기존 결과.
    func submitDailyQuiz(deviceId: String, hmacKeyBase64: String,
                         date: String, answers: [Int]) async throws -> DailyQuizSubmitResponse {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let answersJson = String(data: try enc.encode(answers), encoding: .utf8) ?? "[]"
        let payload = DailyQuizSubmitPayload(
            action: "submit", answersJson: answersJson, date: date, deviceId: deviceId,
            ts: Int64(Date().timeIntervalSince1970))
        let sig = try Self.signEncodable(payload, keyBase64: hmacKeyBase64)
        let req = DailyQuizSubmitRequest(payload: payload, signature: sig)
        return try await post(path: "daily-quiz", body: req)
    }

    // MARK: - 펫 강화 (pet-enhance) — 서버 authoritative RNG·VP

    /// 강화소 진입 상태 — 가용 VP + 강화 레벨 + 완화 아이템 + 진행 중 이벤트.
    struct VPReward: Decodable, Identifiable, Sendable {
        let id: Int
        let amount: Int
        let grantKey: String
        let date: Date

        var label: String {
            guard grantKey.hasPrefix("weekly-vp-"),
                  let tier = grantKey.split(separator: "-").last,
                  let day = Int(tier), (3...7).contains(day) else { return "강화용 VP 지급" }
            return "주간 연속 사용 · \(day)일차"
        }
    }

    struct EnhanceStateResponse: Decodable, Sendable {
        let vpRewardHistory: [VPReward]?

        let availableVp: Int
        let totalCoins: Int
        let grantedVp: Int
        let spentVp: Int
        let levels: [String: Int]   // kind rawValue → 강화 레벨
        let protectCount: Int
        let guaranteeCount: Int
        let protectPrice: Int
        let guaranteePrice: Int
        let eventActive: Bool
        let eventDiscount: Double
        let eventLabel: String
    }
    /// 강화 1회 시도 결과 — 서버가 RNG를 굴려 확정. 클라는 연출만 재생.
    struct EnhanceResultResponse: Decodable, Sendable {
        let outcome: String         // "success" | "stay" | "downgrade" | "destroy"
        let beforeLevel: Int
        let newLevel: Int
        let cost: Int
        let availableVp: Int        // 차감 후 잔여
        let failStreak: Int
        let protectUsed: Bool
        let guaranteeUsed: Bool
        let protectCount: Int
        let guaranteeCount: Int
    }
    /// 완화 아이템 구매 결과.
    struct BuyEnhanceItemResponse: Decodable, Sendable {
        let item: String
        let protectCount: Int
        let guaranteeCount: Int
        let availableVp: Int
    }

    private struct EnhanceStatePayload: Encodable {
        let action: String
        let deviceId: String
        let ts: Int64
    }
    private struct EnhancePayload: Encodable {
        let action: String
        let deviceId: String
        let kind: String
        let safe: Bool
        let useProtect: Bool
        let useGuarantee: Bool
        let ts: Int64
    }
    private struct EnhanceStateRequest: Encodable {
        let payload: EnhanceStatePayload
        let signature: String
    }
    private struct EnhanceRequest: Encodable {
        let payload: EnhancePayload
        let signature: String
    }
    private struct BuyEnhanceItemPayload: Encodable {
        let action: String
        let deviceId: String
        let item: String
        let ts: Int64
    }
    private struct BuyEnhanceItemRequest: Encodable {
        let payload: BuyEnhanceItemPayload
        let signature: String
    }

    /// 가용 VP + 강화 레벨 조회 (강화소 열 때).
    func fetchEnhanceState(deviceId: String, hmacKeyBase64: String) async throws -> EnhanceStateResponse {
        let payload = EnhanceStatePayload(
            action: "state", deviceId: deviceId, ts: Int64(Date().timeIntervalSince1970))
        let sig = try Self.signEncodable(payload, keyBase64: hmacKeyBase64)
        return try await post(path: "pet-enhance", body: EnhanceStateRequest(payload: payload, signature: sig))
    }

    /// 강화 1회 시도 — 서버가 가용 VP 검증 → 차감 → RNG 롤 → level 갱신. insufficient_vp/max_level 등은
    /// `RankingError.enhanceError(code)` 로 throw.
    func enhancePet(deviceId: String, hmacKeyBase64: String, kind: String,
                    safe: Bool = false, useProtect: Bool = false, useGuarantee: Bool = false)
        async throws -> EnhanceResultResponse {
        let payload = EnhancePayload(
            action: "enhance", deviceId: deviceId, kind: kind, safe: safe,
            useProtect: useProtect, useGuarantee: useGuarantee, ts: Int64(Date().timeIntervalSince1970))
        let sig = try Self.signEncodable(payload, keyBase64: hmacKeyBase64)
        return try await post(path: "pet-enhance", body: EnhanceRequest(payload: payload, signature: sig))
    }

    /// 완화 아이템 VP 구매 — item = "protect" | "guarantee".
    func buyEnhanceItem(deviceId: String, hmacKeyBase64: String, item: String) async throws -> BuyEnhanceItemResponse {
        let payload = BuyEnhanceItemPayload(
            action: "buy", deviceId: deviceId, item: item, ts: Int64(Date().timeIntervalSince1970))
        let sig = try Self.signEncodable(payload, keyBase64: hmacKeyBase64)
        return try await post(path: "pet-enhance", body: BuyEnhanceItemRequest(payload: payload, signature: sig))
    }

    // MARK: - 아레나 랭크전 (pvp-register-team / pvp-challenge)

    /// 배틀 팀 등록 결과 — 서버가 강화 반영해 재계산한 전투력·현재 레이팅.
    struct RegisterTeamResponse: Decodable, Sendable {
        let power: Int
        let rating: Int
        let teamSize: Int
    }
    /// 랭크전 결과 — 서버 authoritative. myTeam/oppTeam/log 를 기존 배틀 재생에 그대로 먹인다.
    struct ChallengeResponse: Decodable, Sendable {
        let winner: String            // "me" | "opp" | "draw"
        let ratingDelta: Int
        let newRating: Int
        let coinReward: Int
        let opponentNickname: String
        let myTeam: [BattlePetSnapshot]
        let oppTeam: [BattlePetSnapshot]
        let maxHpA: [Int]?            // 서버 계산 HP 실링(팀 순서). 구서버 응답엔 없어 Optional → 클라 로컬 폴백.
        let maxHpB: [Int]?
        let log: [BattleEvent]
        let rounds: Int
        let dailyUsed: Int
        let dailyLimit: Int
        var matchId: String? = nil
        var highlight: ArenaImpact? = nil
        var effectEvents: [EffectEvent]? = nil
    }

    private struct PvPTeamMember: Encodable { let kind: String; let variant: Int; let progressUnits: Double }
    private struct PvPRegisterPayload: Encodable {
        let action: String
        let deviceId: String
        let teamJson: String
        let ts: Int64
    }
    private struct PvPChallengePayload: Encodable {
        let action: String
        let deviceId: String
        let ts: Int64
    }
    private struct PvPRegisterRequest: Encodable { let payload: PvPRegisterPayload; let signature: String }
    private struct PvPChallengeRequest: Encodable { let payload: PvPChallengePayload; let signature: String }

    /// 배틀 팀 스냅샷 등록/갱신. 강화 레벨은 서버가 pet_enhancements에서 동결하므로 여기선 안 보냄.
    func registerBattleTeam(deviceId: String, hmacKeyBase64: String,
                            team: [(kind: String, variant: Int, progressUnits: Double)]) async throws -> RegisterTeamResponse {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let members = team.map { PvPTeamMember(kind: $0.kind, variant: $0.variant, progressUnits: $0.progressUnits) }
        let teamJson = String(data: try enc.encode(members), encoding: .utf8) ?? "[]"
        let payload = PvPRegisterPayload(
            action: "register", deviceId: deviceId, teamJson: teamJson, ts: Int64(Date().timeIntervalSince1970))
        let sig = try Self.signEncodable(payload, keyBase64: hmacKeyBase64)
        return try await post(path: "pvp-register-team", body: PvPRegisterRequest(payload: payload, signature: sig))
    }

    /// 랭크전 도전 — 서버가 상대 매칭 + 시뮬 + Elo 갱신. daily_limit/no_team/no_opponent 는
    /// `RankingError.pvpError(code)` 로 throw.
    func challengeRanked(deviceId: String, hmacKeyBase64: String) async throws -> ChallengeResponse {
        let payload = PvPChallengePayload(action: "challenge", deviceId: deviceId, ts: Int64(Date().timeIntervalSince1970))
        let sig = try Self.signEncodable(payload, keyBase64: hmacKeyBase64)
        return try await post(path: "pvp-challenge", body: PvPChallengeRequest(payload: payload, signature: sig))
    }

    // 아레나 레이팅 랭킹 + 내 순위·전적.
    struct PvpLeaderboardEntry: Decodable, Sendable {
        let rank: Int; let nickname: String; let rating: Int; let wins: Int; let losses: Int; let isMe: Bool
    }
    struct PvpLastSeason: Decodable, Sendable {
        let period: String
        let championNickname: String?
        let myRp: Int
    }
    struct PvpLeaderboardResponse: Decodable, Sendable {
        let entries: [PvpLeaderboardEntry]
        let myRank: Int?; let myRating: Int?; let myWins: Int; let myLosses: Int
        let dailyUsed: Int; let dailyLimit: Int
        let lastSeason: PvpLastSeason?
    }
    /// 내 최근 매치 — teamA(도전자)/teamB(방어자)/events 는 배틀 재생에 그대로 먹인다.
    struct PvpMatch: Decodable, Sendable {
        let id: String; let createdAt: String; let iAmChallenger: Bool
        let opponentNickname: String; let result: String; let ratingDelta: Int
        let teamA: [BattlePetSnapshot]; let teamB: [BattlePetSnapshot]; let events: [BattleEvent]
        var manual: Bool? = nil                  // 수동 랭크전 — 자동전 재생 로그가 없다.
        let maxHpA: [Int]?; let maxHpB: [Int]?   // 서버 HP 실링(저장 로그). 구 로그엔 없어 Optional → 로컬 폴백.
        var replayUnavailable: Bool? = nil
        var highlight: ArenaImpact? = nil
        var effectEvents: [EffectEvent]? = nil
        var canReplay: Bool { manual != true && replayUnavailable != true }
    }
    struct PvpHistoryResponse: Decodable, Sendable {
        let matches: [PvpMatch]
        var omittedMatches: Int? = nil
    }

    func fetchPvpLeaderboard(deviceId: String, hmacKeyBase64: String) async throws -> PvpLeaderboardResponse {
        let payload = PvPChallengePayload(action: "leaderboard", deviceId: deviceId, ts: Int64(Date().timeIntervalSince1970))
        let sig = try Self.signEncodable(payload, keyBase64: hmacKeyBase64)
        return try await post(path: "pvp-leaderboard", body: PvPChallengeRequest(payload: payload, signature: sig))
    }
    func fetchPvpHistory(deviceId: String, hmacKeyBase64: String) async throws -> PvpHistoryResponse {
        let payload = PvPChallengePayload(action: "history", deviceId: deviceId, ts: Int64(Date().timeIntervalSince1970))
        let sig = try Self.signEncodable(payload, keyBase64: hmacKeyBase64)
        return try await post(path: "pvp-history", body: PvPChallengeRequest(payload: payload, signature: sig))
    }

    func fetchArenaCareer(deviceId: String, hmacKeyBase64: String) async throws -> ArenaCareerResponse {
        let payload = PvPChallengePayload(action: "career", deviceId: deviceId, ts: Int64(Date().timeIntervalSince1970))
        let sig = try Self.signEncodable(payload, keyBase64: hmacKeyBase64)
        return try await post(path: "pvp-history", body: PvPChallengeRequest(payload: payload, signature: sig))
    }

    /// 수동 랭크전 정산 결과 — 경기가 끝나(또는 만료돼) 서버가 레이팅을 반영한 뒤에만 온다.
    struct ManualRankedRating: Codable, Equatable {
        let delta: Int; let newRating: Int; let coinReward: Int; let opponentNickname: String
    }
    struct ManualArenaResponse: Codable {
        let state: ManualBattleState
        let eligibleKinds: [String]
        let expiresAt: String
        var ranked: Bool? = nil                    // 구 서버 응답엔 없다 → 비랭크
        var rating: ManualRankedRating? = nil
    }
    struct ManualArenaStatus: Decodable {
        let enabled: Bool
        let records: [String: ManualMasteryRecord]
        let active: ManualArenaResponse?
        var rankedEnabled: Bool? = nil
        var achievements: ManualAchievementProgress? = nil
    }
    private struct ManualArenaPayload: Encodable {
        let action: String; let deviceId: String; let ts: Int64; let requestId: String
        let battleId: String; let revision: Int; let commandJson: String; let branchesJson: String
    }
    private struct ManualArenaRequest: Encodable { let payload: ManualArenaPayload; let signature: String }

    private func manualArenaCall<Response: Decodable>(deviceId: String, hmac: String, action: String,
        requestID: UUID = UUID(), battleID: UUID? = nil, revision: Int = 0,
        commandJSON: String = "{}", branchesJSON: String = "{}") async throws -> Response {
        let payload = ManualArenaPayload(action: action, deviceId: deviceId, ts: Int64(Date().timeIntervalSince1970),
            requestId: requestID.uuidString.lowercased(), battleId: battleID?.uuidString.lowercased() ?? "",
            revision: revision, commandJson: commandJSON, branchesJson: branchesJSON)
        let signature = try Self.signEncodable(payload, keyBase64: hmac)
        return try await post(path: "manual-arena", body: ManualArenaRequest(payload: payload, signature: signature))
    }
    func manualArenaStatus(deviceId: String, hmac: String) async throws -> ManualArenaStatus {
        try await manualArenaCall(deviceId: deviceId, hmac: hmac, action: "status")
    }
    func manualArenaAction(deviceId: String, hmac: String, action: String, requestID: UUID,
        battleID: UUID?, revision: Int, commandJSON: String, branchesJSON: String) async throws -> ManualArenaResponse {
        try await manualArenaCall(deviceId: deviceId, hmac: hmac, action: action, requestID: requestID,
            battleID: battleID, revision: revision, commandJSON: commandJSON, branchesJSON: branchesJSON)
    }

    /// 응답 statusline + body 만 검증. 본문 디코드가 없는 endpoint(`executeVoid`)와
    /// 공유하기 위해 추출. 404는 호출 측이 body 메시지로 분기 매핑하므로 여기선
    /// generic `.http(404, body)`만 throw — 사용자에게 정확한 메시지 노출.
    /// 길드 endpoint의 에러 body — `{ "error": "...", "until": "ISO" }`. 전역 상태코드 매핑
    /// (409→nicknameTaken, 403→banned)이 길드 의미와 충돌해서 body 코드로 먼저 분기한다.
    private struct ServerErrorBody: Decodable {
        let error: String?
        let until: String?
    }

    /// body의 error 코드가 길드/초대/쪽지 도메인이면 전역 상태코드 매핑(409→닉네임중복 등)보다
    /// 우선해 `guildConflict(code)`로 던진다. 호출 측이 코드로 친절한 메시지 분기.
    /// ⚠️ `rate_limited`(429)는 게시판(post/comment)과 공유되므로 넣지 않는다 — 429 경로가
    ///    `rateLimited(retryAfterSec)`로 처리(게시판 카운트다운 유지). DM은 mapError가 별도 처리.
    private static let domainErrorCodes: Set<String> = [
        // 길드
        "already_in_guild", "name_taken", "invalid_guild_name", "slot_taken",
        "decor_changed", "decor_not_found", "invalid_decor_position", "invalid_decor_kind",
        "not_in_guild", "invalid_code", "not_leader", "target_not_in_guild",
        "cannot_kick_self", "guild_not_found", "furniture_conflict", "furniture_inventory_conflict", "invalid_layout",
        // 초대
        "cannot_invite", "cannot_invite_self", "already_invited",
        "invite_not_found", "invite_expired", "redecline_cooldown", "too_many_pending",
        // 가입신청
        "already_requested", "request_not_found", "request_expired", "too_many_requests",
        // 방명록
        "own_guild", "guestbook_cooldown", "entry_not_found", "not_entry_owner",
        "delete_window_expired", "content_too_long", "empty_content",
        "cannot_reply", "reply_not_found",
        // 쪽지
        "no_key", "cannot_send", "cannot_send_self", "cannot_block",
    ]

    /// 테넌트 편입 전용 error 코드 — tenant 엔드포인트에서만 반환되므로 전역 매핑(409→닉네임중복)보다
    /// 우선해도 다른 endpoint와 충돌 없음. `rate_limited`는 제외(429 경로 공유).
    private static let tenantErrorCodes: Set<String> = [
        "domain_not_allowed", "invalid_email", "already_gated",
        "bad_code", "code_expired", "no_pending_code", "too_many_attempts",
        "mail_failed", "mail_not_configured",
        // 교차 테넌트 상호작용 거부(403) — body 코드 우선 처리해 전역 403→banned 오매핑 방지.
        "cross_tenant",
    ]

    /// 펫 강화(pet-enhance) 전용 error 코드 — 전역 409→nicknameTaken 오매핑 방지(강화 409는 의미가 다름).
    private static let enhanceErrorCodes: Set<String> = [
        "insufficient_vp", "max_level", "concurrent_modification", "invalid_kind", "safe_unavailable",
    ]

    /// 아레나 랭크전(pvp-*) 전용 error 코드 — 전역 409 오매핑 방지.
    private static let pvpErrorCodes: Set<String> = [
        "daily_limit", "no_team", "no_opponent", "duplicate_kind",
        "invalid_team", "invalid_team_size", "match_settlement_failed",
    ]

    private func validateHTTPStatus(data: Data, response: URLResponse) throws {
        let http = response as? HTTPURLResponse
        let code = http?.statusCode ?? 0
        guard !(200..<300).contains(code) else { return }

        // 길드 도메인 에러 — 전역 상태코드 매핑보다 먼저 (409/403의 의미가 endpoint마다 다름).
        if let body = try? JSONDecoder().decode(ServerErrorBody.self, from: data),
           let errCode = body.error {
            if response.url?.lastPathComponent == "manual-arena" {
                throw ManualArenaAPIError(code: errCode)
            }
            // 게시판 쓰기 게이트(403) — body 코드 우선 처리해 전역 403→banned 오매핑 방지.
            // "차단된 계정" 문구가 뜨면 원인을 오해하게 되므로 반드시 여기서 먼저 잡는다.
            if errCode == "github_required" {
                throw RankingError.githubRequired
            }
            // link-github 전용 — 전역 409→닉네임중복 오매핑 방지. 401 코드는 peek/recover도 같은
            // 문자열을 쓰므로 경로로 한정한다(그쪽 기존 에러 표시는 건드리지 않는다).
            if errCode == "github_linked_elsewhere" {
                throw RankingError.githubLinkedElsewhere
            }
            if errCode == "github_verification_failed",
               response.url?.lastPathComponent == "link-github" {
                throw RankingError.githubTokenRejected
            }
            if errCode == "join_cooldown" {
                let until = body.until.flatMap {
                    Self.iso8601WithFractional.date(from: $0) ?? Self.iso8601Basic.date(from: $0)
                }
                throw RankingError.guildCooldown(until: until)
            }
            if Self.domainErrorCodes.contains(errCode) {
                throw RankingError.guildConflict(errCode)
            }
            if Self.tenantErrorCodes.contains(errCode) {
                throw RankingError.tenantError(errCode)
            }
            if Self.enhanceErrorCodes.contains(errCode) {
                throw RankingError.enhanceError(errCode)
            }
            if Self.pvpErrorCodes.contains(errCode) {
                throw RankingError.pvpError(errCode)
            }
        }

        if code == 409 { throw RankingError.nicknameTaken }
        if code == 403 { throw RankingError.banned }
        if code == 412 { throw RankingError.privacyNotAccepted }
        if code == 429 {
            let s = (try? JSONDecoder().decode(RateLimitedBody.self, from: data))?.retryAfterSec ?? 60
            throw RankingError.rateLimited(retryAfterSec: s)
        }
        let body = String(data: data, encoding: .utf8)
        throw RankingError.http(code, body)
    }

    /// 응답 본문이 없는 endpoint 전용 (`delete` 등). `execute<Resp>`의 generic 분기에서
    /// `EmptyResponse() as! Resp` force cast로 처리하던 경로를 타입 안전하게 분리.
    private func executeVoid(_ req: URLRequest) async throws {
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await URLSession.shared.data(for: req)
        } catch {
            throw RankingError.network(error.localizedDescription)
        }
        try validateHTTPStatus(data: data, response: response)
    }

    private func execute<Resp: Decodable>(_ req: URLRequest) async throws -> Resp {
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await URLSession.shared.data(for: req)
        } catch {
            throw RankingError.network(error.localizedDescription)
        }
        try validateHTTPStatus(data: data, response: response)
        let decoder = JSONDecoder()
        // Deno `new Date().toISOString()` 은 항상 fractional seconds 포함("…35.123Z").
        // PostgreSQL timestamptz 응답은 미세 분수초 또는 없는 형태 둘 다 가능.
        // `.iso8601` 기본은 fractional seconds 미지원 → fortune 응답 같은 곳에서 decode 실패.
        // 두 포맷 모두 지원하는 custom strategy 로 둘 다 커버.
        decoder.dateDecodingStrategy = .custom { dec in
            let c = try dec.singleValueContainer()
            // 서버 생성 날짜(timestamptz / Deno toISOString)는 ISO8601 문자열.
            if let s = try? c.decode(String.self) {
                if let d = Self.iso8601WithFractional.date(from: s) { return d }
                if let d = Self.iso8601Basic.date(from: s) { return d }
                throw DecodingError.dataCorruptedError(in: c, debugDescription: "Invalid ISO 8601 date: \(s)")
            }
            // 클라이언트 백업(ProfileState.backup)의 날짜(firstCreditedAt·dailyFortuneLastShownDate)는
            // 기본 JSONEncoder(.deferredToDate)로 인코딩돼 timeIntervalSinceReferenceDate(초) '숫자'로
            // jsonb에 저장되고 recover 응답에 그대로 실려온다. 문자열이 아니면 이 경로로 파싱해
            // recover 응답 전체 디코딩 실패(→ 복구 불가)를 막는다.
            if let n = try? c.decode(Double.self) { return Date(timeIntervalSinceReferenceDate: n) }
            throw DecodingError.dataCorruptedError(
                in: c, debugDescription: "Unsupported date value (neither ISO8601 string nor number)")
        }
        do {
            return try decoder.decode(Resp.self, from: data)
        } catch {
            // 디코딩 실패 raw 를 마스킹·캡해 stash — 버그리포트에서 첨부(#56). throw 동작은 불변.
            Self.captureDecodeFailure(req: req, data: data, response: response, error: error)
            throw RankingError.decoding(error.localizedDescription)
        }
    }

    /// 랭킹 응답 디코딩 실패 순간의 페이로드를 PII 마스킹 후 1건 보관(#56 — #54류 디버깅 사각지대).
    /// nonisolated static — UserDefaults/DebugLog 만 건드려 actor 격리가 필요 없다.
    private static func captureDecodeFailure(req: URLRequest, data: Data,
                                             response: URLResponse, error: Error) {
        let path = req.url?.lastPathComponent ?? "?"
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        let failure = RankingDecodeFailure(
            path: path,
            status: status,
            errorDesc: error.localizedDescription,
            maskedJson: RankingResponseMask.maskedJSON(from: data),
            capturedAt: Date()
        )
        RankingDiagnosticStore.record(failure)
        DebugLog.log(" RankingAPI decode 실패 캡처: path=\(path) status=\(status) (\(data.count)B)")
    }

    private static let iso8601WithFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let iso8601Basic: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
}
