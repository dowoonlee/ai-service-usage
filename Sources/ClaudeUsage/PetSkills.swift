import Foundation

// 펫 스킬 시스템 (Phase A/B1/B2/C) — 순수 로직. 서버 `_shared/pvp_policy.ts` 스킬 계층과 규칙 1:1.
// 설계 SSOT: docs/plans/pet-skills.md.
//
// 이로치(variant) 단계마다 스킬을 얻는다: variant 0 = generic(기본기 풀 12종 per-kind 배정) /
// 1 = typeShared(타입 풀 25종 per-kind 배정) / 2 = collectionShared(컬렉션 19종·오프타입 커버리지) /
// 3 = unique(Epic+ per-kind 고유기·자기타입).
// variant 4 = **궁극기**(타입 6종) — 정규 슬롯이 아니라 BattleEngine의 충전 게이지로 발동(아래 ultimateTable).
// 데미지식은 "스킬 타입 vs 방어자 타입" 상성(×2.0/×0.5)과 자속(STAB ×1.5)으로 전환 — 패시브 ×1.6/0.625 대체.
// generic/typeShared 배정은 컬렉션 멤버 인덱스에서 **결정적 파생**(assignIndex) — 서버는 gen_pet_meta.py가
// emit한 resolved 테이블을 조회한다(카탈로그 다양화 설계: docs/plans/skill-catalog-expansion.md).

enum SkillTier: String, Codable, Equatable {
    case generic, typeShared, collectionShared, unique, ultimate
}

/// 스킬 부수효과(rider) — 공격이 적중하면 chance 확률로 효과를 부여한다 (E2, pet-effects.md §3).
/// `chance == 1.0`은 확정 부여로 **rng draw를 소비하지 않는다**(결정성 — 확률일 때만 draw).
/// `selfTarget == true`면 시전자 자신(버프), false면 적 활성 펫(디버프 — 막타로 기절 시 부여 생략, draw도 생략).
struct SkillRider: Equatable {
    let effectId: String
    let chance: Double
    let selfTarget: Bool
}

/// 한 개의 스킬. `type`은 6배틀타입 중 하나, `power`는 데미지 계수, `tier`는 획득 계층.
/// `rider`는 부수효과(E2) — 없으면 nil(기존 스킬과 동작 동일).
struct Skill: Equatable {
    let id: String
    let name: String
    let type: BattleType
    let power: Double
    let tier: SkillTier
    var rider: SkillRider? = nil
}

/// 효과 정의 카탈로그 (E2) — pet-effects.md §2 + §7.5(궁극기 부여용 2종). 서버 pvp_policy.EFFECTS 1:1.
/// 스킬 id와 같은 이름의 효과(mem_leak 등)는 "그 스킬이 부여하는 효과" — 스킬/효과는 별도 네임스페이스라
/// 충돌이 아니며, 표시명 조회도 각자 카탈로그를 쓴다(status doc의 네임스페이스 정리 = 이 규칙 명문화).
enum EffectCatalog {
    /// id → (표시명, 정의). magnitude/duration/chance 의미는 BattleEngine.BattleEffect 참조. 수치는 튜닝 대상.
    static let table: [String: (name: String, def: BattleEngine.BattleEffect)] = {
        func fx(_ id: String, _ name: String, _ kind: BattleEngine.EffectKind,
                _ magnitude: Double, _ duration: Int, _ chance: Double? = nil) -> (String, (String, BattleEngine.BattleEffect)) {
            (id, (name, BattleEngine.BattleEffect(id: id, kind: kind, magnitude: magnitude, duration: duration, chance: chance)))
        }
        return Dictionary(uniqueKeysWithValues: [
            // 상태이상(디버프)
            fx("mem_leak",      "메모리 릭",      .dot, 0.05, 3),
            fx("infinite_loop", "무한 루프",      .dot, 0.08, 3),
            fx("deadlock",      "데드락",         .controlChance, 0, 3, 0.35),
            fx("rate_limited",  "레이트 리밋",    .controlFixed, 0, 2),
            fx("tech_debt",     "기술 부채",      .statMod(.atk), 0.80, 3),
            fx("legacy",        "레거시",         .statMod(.spd), 0.75, 3),
            // 버프(자신)
            fx("optimization",  "최적화",         .statMod(.atk), 1.25, 3),
            fx("firewall",      "방화벽",         .statMod(.def), 1.30, 3),
            fx("caching",       "캐싱",           .statMod(.spd), 1.25, 3),
            fx("load_balancer", "로드 밸런서",    .shield, 0.20, 3),
            fx("autoscaling",   "오토스케일링",   .regen, 0.06, 3),
            fx("hot_reload",    "핫 리로드",      .cleanse, 0, 0),
            // 궁극기 부여 전용 (§7.5 — 카탈로그판과 지속이 달라 별도 id)
            fx("outage_stun",   "전면 장애",      .controlFixed, 0, 1),
            fx("bsod_lag",      "블루 스크린",    .statMod(.spd), 0.60, 2),
        ])
    }()
    static func effect(_ id: String) -> BattleEngine.BattleEffect? { table[id]?.def }
    static func displayName(_ id: String) -> String? { table[id]?.name }
}

enum SkillCatalog {
    // 스킬 상성 — 타입 6-사이클(`BattleType.beats`)을 재사용하고 배수만 ×2.0/×0.5로 전환(패시브 ×1.6/0.625 대체).
    static let skillSuper = 2.0
    static let skillWeak = 0.5

    /// 스킬 타입이 방어자 타입을 이기면 ×2.0, 지면 ×0.5, 중립 ×1.0. 서버 pvp_policy.skillEffectiveness 1:1.
    static func skillEffectiveness(_ skillType: BattleType, vs defender: BattleType) -> Double {
        if skillType.beats == defender { return skillSuper }
        if defender.beats == skillType { return skillWeak }
        return 1.0
    }

    /// 자속(STAB) — 스킬 타입 == 펫 타입이면 ×1.5(자기 타입 스킬 보상).
    static let stabMult = 1.5
    static func stab(skillType: BattleType, petType: BattleType) -> Double {
        skillType == petType ? stabMult : 1.0
    }

    static let genericPower = 8.0
    static let typeSharedPower = 11.0

    // ── 스킬 카탈로그 다양화 (docs/plans/skill-catalog-expansion.md) ─────────────
    // generic/typeShared를 "전원 공용 1종/타입당 1종"에서 **풀 + 결정적 per-kind 배정**으로 전환.
    // 신규 스킬은 기존 tier의 (자속·power·타입 rider)를 그대로 상속 — 선택 AI 점수(power×eff×stab)가
    // 동일해 배틀 결과·승률이 비트 불변, 로그의 move id만 다양해진다(밸런스 무손상 콘텐츠 확장).
    // 각 풀 idx 0 = 기존 id 잔류(구 로그 표시명·기존 골든의 fox/scrapBot 경로 호환).

    /// generic 풀 — "신입 기본기" 12종(variant 0). 전 타입 공용·항상 자속. 타입 무관 톤-중립.
    static let genericPool: [(id: String, name: String)] = [
        ("hotfix", "핫픽스"),                         // idx 0 — 기존 잔류
        ("printf_debug", "printf 디버깅"),
        ("stackoverflow_paste", "스택오버플로 복붙"),
        ("off_and_on", "껐다 켜기"),
        ("cache_purge", "캐시 삭제"),
        ("git_blame", "git blame"),
        ("rubber_duck", "러버덕 디버깅"),
        ("console_log_spam", "console.log 도배"),
        ("retry_loop", "일단 재시도"),
        ("todo_later", "TODO: 나중에"),
        ("ctrl_cv", "Ctrl+C Ctrl+V"),
        ("regenerate", "다시 생성"),
    ]

    /// typeShared 풀 — 타입 정체성 확장(variant 1). 풀 크기는 로스터 비례(beast 60→6 … machine 16→3).
    /// 전부 자기 타입·power 11·타입 rider 상속. idx 0 = 기존 6종 잔류.
    static let typeSharedPools: [BattleType: [(id: String, name: String)]] = [
        .beast: [
            ("mem_leak", "메모리 릭"),
            ("cpu_spike", "CPU 스파이크"),
            ("fork_bomb", "포크 폭탄"),
            ("disk_full", "디스크 100%"),
            ("swap_thrash", "스왑 지옥"),
            ("thread_stampede", "스레드 폭주"),
        ],
        .warrior: [
            ("force_push", "강제 푸시"),
            ("hard_reset", "hard reset"),
            ("sudo_strike", "sudo 일격"),
            ("breaking_change", "브레이킹 체인지"),
            ("prod_hotpatch", "프로드 직수정"),
        ],
        .chaos: [
            ("friday_deploy", "금요일 배포"),
            ("heisenbug", "하이젠버그"),
            ("cascade_failure", "연쇄 장애"),
            ("flaky_test", "플레이키 테스트"),
        ],
        .arcane: [
            ("context_overflow", "컨텍스트 폭발"),
            ("hallucinated_api", "존재하지 않는 API"),
            ("temperature_max", "temperature 1.0"),
        ],
        .machine: [
            ("regression_sweep", "회귀 스윕"),
            ("retry_storm", "리트라이 폭풍"),
            ("cron_avalanche", "크론 눈사태"),
        ],
        .mascot: [
            ("onboarding", "온보딩"),
            ("lgtm", "LGTM"),
            ("pair_programming", "페어 프로그래밍"),
            ("daily_standup", "데일리 스탠드업"),
        ],
    ]

    /// 배정 인덱스 — (컬렉션 순번 cIdx, 컬렉션 내 멤버 순번 mIdx). **members 배열은 append-only 규약** —
    /// 중간 삽입 시 기존 유저의 배정이 바뀐다(신규 펫은 뒤에 추가). 서버는 gen_pet_meta.py가 emit한
    /// resolved 테이블을 조회하므로 이 공식의 유일한 대응물은 py 구현 — 드리프트는 PARITYBASE 골든이 잡는다.
    static let assignIndex: [PetKind: (cIdx: Int, mIdx: Int)] = {
        var m: [PetKind: (cIdx: Int, mIdx: Int)] = [:]
        for (ci, c) in PetCollection.allCases.enumerated() {
            for (mi, k) in c.members.enumerated() { m[k] = (ci, mi) }
        }
        return m
    }()

    /// generic 인덱스 stride — 두 tier의 배정 인덱스 정렬(멤버 0이 항상 양쪽 idx 0을 받는 류) 방지.
    static let genericStride = 5

    /// generic — per-kind 배정(variant 0). 항상 펫 자기 타입(자속)·power 8.
    static func generic(for kind: PetKind) -> Skill {
        let (ci, mi) = assignIndex[kind] ?? (0, 0)   // 미배정(이론상 없음) → idx 0 = hotfix
        let e = genericPool[(ci * genericStride + mi) % genericPool.count]
        return Skill(id: e.id, name: e.name, type: kind.battleType, power: genericPower, tier: .generic)
    }

    /// typeShared — per-kind 배정(variant 1). 자기 타입·power 11·타입 rider 상속.
    static func typeShared(for kind: PetKind) -> Skill {
        let t = kind.battleType
        let pool = typeSharedPools[t]!               // 6타입 전부 정의 — 강제 언랩 안전.
        let mi = assignIndex[kind]?.mIdx ?? 0
        let e = pool[mi % pool.count]
        return Skill(id: e.id, name: e.name, type: t, power: typeSharedPower, tier: .typeShared,
                     rider: typeSharedRiderTable[t])
    }
    /// typeShared 부수효과(E2) — 타입당 1개, 밈 정합 매핑. 디버프 25~30% / 버프(onboarding) 확정 자부여.
    /// 서버 pvp_policy.TYPE_SHARED_RIDER 1:1. 수치는 밸런스 튜닝 대상(E2는 골든 승률 실측 전 초기값).
    static let typeSharedRiderTable: [BattleType: SkillRider] = [
        .beast:   SkillRider(effectId: "mem_leak", chance: 0.30, selfTarget: false),       // 램 잠식 DoT
        .warrior: SkillRider(effectId: "tech_debt", chance: 0.30, selfTarget: false),      // 강제 푸시 → 부채
        .chaos:   SkillRider(effectId: "infinite_loop", chance: 0.25, selfTarget: false),  // 주말 장애 DoT
        .arcane:  SkillRider(effectId: "deadlock", chance: 0.25, selfTarget: false),       // 컨텍스트 혼란
        .machine: SkillRider(effectId: "legacy", chance: 0.30, selfTarget: false),         // 회귀에 발목
        .mascot:  SkillRider(effectId: "load_balancer", chance: 1.0, selfTarget: true),    // 방어형 실드(확정)
    ]
    static let collectionSharedPower = 12.0

    /// collectionShared — 컬렉션 밈 스킬(variant 2). **오프타입**: 각 컬렉션의 자기 배틀타입과 다른 타입을
    /// 부여해 "자기타입 STAB 무브 vs 오프타입 상성 무브" 커버리지 선택을 만든다(스킬 타입 시스템의 본래 목적).
    /// power 12. 타입은 밸런스 레버 — 6타입에 고르게 분산. Swift 유닛테스트가 "자기타입 아님"을 회귀 가드.
    static let collectionSharedTable: [PetCollection: (id: String, name: String, type: BattleType)] = [
        // beast 컬렉션(자기타입 beast → 오프타입 부여)
        .mainframe:        ("mainframe_overload", "메인프레임 과부하", .machine),
        .emotionalSupport: ("emotional_support", "정서적 지지", .mascot),
        .npmInstall:       ("dependency_hell", "의존성 지옥", .chaos),
        .nodeModules:      ("node_modules_summon", "node_modules 소환", .arcane),
        .dns:              ("dns_propagation", "DNS 전파 지연", .arcane),
        .deprecated:       ("deprecated_strike", "@deprecated", .warrior),
        // warrior 컬렉션
        .vibeCoders:       ("vibe_coding", "바이브 코딩", .chaos),
        .tenXEngineer:     ("tenx_refactor", "10x 리팩터", .beast),
        .onCall:           ("oncall_page", "온콜 호출", .beast),
        .rustEvangelists:  ("rewrite_in_rust", "Rust로 재작성", .machine),
        .noVerify:         ("no_verify", "--no-verify", .chaos),
        // chaos 컬렉션
        .wontfix:          ("wontfix_close", "won't fix", .mascot),
        .oomKilled:        ("oom_kill", "OOM 킬러", .machine),
        .fridayDeploy:     ("friday_5pm", "금요일 5시 배포", .warrior),
        // arcane 컬렉션
        .tokenBurners:     ("token_burn", "토큰 소각", .chaos),
        .todoSince2019:    ("tech_debt_invoice", "기술부채 청구서", .warrior),
        // machine 컬렉션
        .ciRunners:        ("pipeline_stall", "파이프라인 병목", .arcane),
        // mascot 컬렉션
        .happyPath:        ("happy_path", "해피 패스", .beast),
        .helloWorld:       ("hello_world", "Hello, World!", .arcane),
        .wildThreads: ("thread_dispatch", "스레드 디스패치", .warrior),
        .reviewGuard: ("review_gate", "리뷰 게이트", .arcane),
        .edgeNodes: ("edge_failover", "엣지 페일오버", .mascot),
        .forestRuntime: ("runtime_binding", "런타임 바인딩", .beast),
        .redTeam: ("red_team_probe", "레드팀 프로브", .machine),
        .buildGuild: ("guild_support", "길드 지원", .chaos),
        .packetSafari: ("packet_route", "패킷 경로 탐색", .machine),
        .stealthOps: ("stealth_commit", "은밀 커밋", .beast),
        .serviceDroids: ("service_reroute", "서비스 재라우팅", .mascot),
        .spellCache: ("spell_cache_bind", "주문 캐시 바인딩", .beast),
        .faultDomain: ("fault_isolation_probe", "장애 영역 프로브", .arcane),
        .comfortQueue: ("comfort_checkpoint", "휴식 체크포인트", .machine),
    ]
    /// collectionShared 부수효과 — 31종 전량 배정(E3 콘텐츠 패스). 밈 정합 우선, 디버프 25~30%
    /// (control 계열은 강력해서 20%) / 버프는 확정 자부여(draw 없음). 서버 COLLECTION_SHARED_RIDER 1:1.
    /// 수치는 밸런스 튜닝 대상(effects 완료 후 승률표 실측).
    static let collectionSharedRiderTable: [PetCollection: SkillRider] = [
        // 디버프 (적 활성)
        .mainframe:        SkillRider(effectId: "legacy", chance: 0.30, selfTarget: false),        // 과부하 → 굼뜸
        .npmInstall:       SkillRider(effectId: "deadlock", chance: 0.25, selfTarget: false),      // 의존성 지옥 = 서로 대기
        .nodeModules:      SkillRider(effectId: "mem_leak", chance: 0.30, selfTarget: false),      // 램 잠식(밈 원조)
        .dns:              SkillRider(effectId: "legacy", chance: 0.30, selfTarget: false),        // 전파 지연
        .deprecated:       SkillRider(effectId: "tech_debt", chance: 0.30, selfTarget: false),     // deprecated = 부채
        .vibeCoders:       SkillRider(effectId: "deadlock", chance: 0.25, selfTarget: false),      // 뭐가 뭔지 모름
        .onCall:           SkillRider(effectId: "rate_limited", chance: 0.20, selfTarget: false),  // 새벽 호출 = 행동불가
        .noVerify:         SkillRider(effectId: "infinite_loop", chance: 0.25, selfTarget: false), // 검증 생략 → 장애
        .oomKilled:        SkillRider(effectId: "rate_limited", chance: 0.20, selfTarget: false),  // 킬 후 재시작 대기
        .fridayDeploy:     SkillRider(effectId: "infinite_loop", chance: 0.25, selfTarget: false), // 주말 장애
        .tokenBurners:     SkillRider(effectId: "deadlock", chance: 0.25, selfTarget: false),      // 컨텍스트 소실
        .todoSince2019:    SkillRider(effectId: "tech_debt", chance: 0.30, selfTarget: false),     // 청구서 그 자체
        .ciRunners:        SkillRider(effectId: "rate_limited", chance: 0.20, selfTarget: false),  // 파이프라인 대기
        // 버프 (자신, 확정)
        .emotionalSupport: SkillRider(effectId: "firewall", chance: 1.0, selfTarget: true),        // 정서적 방어막
        .tenXEngineer:     SkillRider(effectId: "caching", chance: 1.0, selfTarget: true),         // 10x는 빠르다
        .rustEvangelists:  SkillRider(effectId: "optimization", chance: 1.0, selfTarget: true),    // 재작성 = 성능
        .wontfix:          SkillRider(effectId: "hot_reload", chance: 1.0, selfTarget: true),      // 이슈 닫기 = 디버프 털기
        .happyPath:        SkillRider(effectId: "autoscaling", chance: 1.0, selfTarget: true),     // 낙관 회복
        .helloWorld:       SkillRider(effectId: "caching", chance: 1.0, selfTarget: true),         // 가볍고 빠르다
        .wildThreads: SkillRider(effectId: "caching", chance: 1.0, selfTarget: true),
        .reviewGuard: SkillRider(effectId: "tech_debt", chance: 0.3, selfTarget: false),
        .edgeNodes: SkillRider(effectId: "optimization", chance: 1.0, selfTarget: true),
        .forestRuntime: SkillRider(effectId: "legacy", chance: 0.3, selfTarget: false),
        .redTeam: SkillRider(effectId: "tech_debt", chance: 0.3, selfTarget: false),
        .buildGuild: SkillRider(effectId: "autoscaling", chance: 1.0, selfTarget: true),
        .packetSafari: SkillRider(effectId: "legacy", chance: 0.3, selfTarget: false),
        .stealthOps: SkillRider(effectId: "caching", chance: 1.0, selfTarget: true),
        .serviceDroids: SkillRider(effectId: "caching", chance: 1.0, selfTarget: true),
        .spellCache: SkillRider(effectId: "deadlock", chance: 0.25, selfTarget: false),
        .faultDomain: SkillRider(effectId: "rate_limited", chance: 0.2, selfTarget: false),
        .comfortQueue: SkillRider(effectId: "autoscaling", chance: 1.0, selfTarget: true),
    ]
    static func collectionShared(for collection: PetCollection) -> Skill {
        let e = collectionSharedTable[collection]!   // 31컬렉션 전부 정의 — 강제 언랩 안전.
        return Skill(id: e.id, name: e.name, type: e.type, power: collectionSharedPower, tier: .collectionShared,
                     rider: collectionSharedRiderTable[collection])
    }

    static let uniquePower = 14.0

    /// unique — Epic 이상 per-kind 고유기(variant 3). **자기타입 시그니처**(고파워 STAB) — variant 2
    /// collectionShared가 오프타입 커버리지를 주므로, variant 3은 "자기타입 한 방" 역할. power 14.
    /// per-kind 데이터라 서버는 `scripts/gen_pet_meta.py`가 pet_meta_gen.ts `UNIQUE_SKILL`로 포팅.
    /// **저레어(Common/Rare)는 여기 없음** → variant 3에서도 3슬롯 유지(레어리티 차별화). 톤: 개발 + AI 밈.
    static let uniqueTable: [PetKind: (id: String, name: String)] = [
        // Epic (23)
        .maskDude:      ("anon_commit", "익명 커밋"),
        .ghost:         ("zombie_process", "좀비 프로세스"),
        .plant:         ("dependency_tree", "의존성 트리"),
        .skull:         ("segfault", "세그폴트"),
        .ogre:          ("monolith", "모놀리스"),
        .bigDemon:      ("prod_outage", "프로덕션 장애"),
        .kingHuman:     ("legacy_monarch", "레거시 군주"),
        .clownCaptain:  ("clown_deploy", "광대 배포"),
        .wizardM:       ("hallucination", "환각 시전"),
        .knightF:       ("blue_green", "블루-그린 배포"),
        .visorBot:      ("gradient_explosion", "그래디언트 폭발"),
        .princessSera:  ("graceful_shutdown", "우아한 종료"),
        .mrMochi:       ("infinite_scroll", "무한 스크롤"),
        .geralt:        ("prompt_injection", "프롬프트 인젝션"),
        .roboRetro:     ("quantization", "양자화"),
        .orc:           ("brute_merge", "강제 머지"),
        .fairy:         ("pixie_patch", "픽시 패치"),
        .gordon:        ("crunch_mode", "크런치 모드"),
        .skeletonLord:  ("dead_code", "데드 코드"),
        .dinoDragon:    ("dino_stack", "공룡 스택"),
        .pterodactyl:   ("race_condition", "레이스 컨디션"),
        .heroKnight:    ("full_refactor", "풀 리팩터"),
        .huntress:      ("pinpoint_debug", "핀포인트 디버그"),
        // Legendary (6)
        .ninjaFrog:     ("stealth_deploy", "은신 배포"),
        .knightM:       ("zero_downtime", "무중단 배포"),
        .pirateCaptain: ("code_plunder", "코드 약탈"),
        .whale:         ("docker_whale", "도커 웨일"),
        .tRex:          ("extinction_event", "레거시 멸종"),
        .medievalKing:  ("feudal_arch", "봉건 아키텍처"),
        // Mythic (5)
        .warrior:       ("fullstack_smash", "풀스택 강타"),
        .lancer:        ("zero_day", "제로데이"),
        .monk:          ("zen_mode", "젠 모드"),
        .archer:        ("remote_exec", "원격 실행"),
        .pawn:          ("merge_conflict", "머지 컨플릭트"),
        // 신규 Epic+
        .direWolf: ("pack_scheduler", "무리 스케줄러"),
        .elvenSentinel: ("green_gate", "녹색 게이트"),
        .goldGuardian: ("armored_fallback", "장갑 페일오버"),
        .forestEnt: ("root_traversal", "루트 순회"),
        .forestFairy: ("tiny_encouragement", "작은 응원"),
        .gnollOverseer: ("queue_overrun", "큐 오버런"),
        .stoneGolem: ("stone_circuit", "석판 회로"),
        .highElfPrincess: ("spell_schema", "주문 스키마"),
        .highElfKing: ("root_authority", "루트 권한"),
        .giantSpore: ("spore_replication", "포자 복제"),
        .forestTroll: ("troll_rebase", "트롤 리베이스"),
        .royalBishop: ("trusted_certificate", "신뢰 인증서"),
        .royalEliteKnight: ("review_verdict", "리뷰 판결"),
        .royalKing: ("release_edict", "릴리스 칙령"),
        .mountainKing: ("high_availability", "고산 가용성"),
        .royalPrincess: ("welcome_commit", "환영 커밋"),
        .royalQueen: ("royal_capacity", "왕실 용량 계획"),
        .gothicHunter: ("nightly_audit", "야간 감사"),
        .hellHound: ("hound_tracer", "지옥 추적기"),
        .nightmareSteed: ("blue_flame_ride", "푸른 불꽃 질주"),
        .infernoSkull: ("incinerate_context", "컨텍스트 소각"),
        .gothicWraith: ("phantom_thread", "유령 스레드"),
        .hellBeast: ("thermal_break", "열폭주"),
        .gothicDemon: ("abyssal_breach", "심연 침투"),
        .lynxVanguard: ("signal_shot", "신호 사격"),
        .lynxCipher: ("cipher_cannon", "암호 포격"),
        .turretWalker: ("turret_watch", "포탑 감시"),
        .shieldDisk: ("disk_shield", "디스크 보호막"),
        // 신규 Epic+
        .savannaLion: ("lion_loadtest", "사바나 부하 시험"),
        .giantTanuki: ("tanuki_swipe", "너구리 스와이프"),
        .azureNinja: ("silent_pipeline", "무음 파이프라인"),
        .indigoSamurai: ("atomic_slash", "원자적 베기"),
        .grayMech: ("gray_watchdog", "회색 워치독"),
        .goldenAutomaton: ("gold_replica", "황금 레플리카"),
        .rocketDroid: ("boost_executor", "가속 실행기"),
        .treadDroid: ("tread_shield", "궤도 보호막"),
        .labMechaTitan: ("titan_overdrive", "타이탄 오버드라이브"),
        .cyberPrisoner: ("cyber_unlock", "사이버 잠금 해제"),
        .jadeDrake: ("dragon_spellbook", "용의 주문책"),
        .bambooOracle: ("oracle_context", "신탁 컨텍스트"),
        .stormTengu: ("tengu_firestorm", "텐구 불꽃폭풍"),
        .scarletCyclops: ("single_point_failure", "단일 장애점"),
        .skeletalFiend: ("dangling_handle", "댕글링 핸들"),
        .demonOrb: ("kernel_fault", "커널 결함"),
        .emeraldSquid: ("tentacle_deadlock", "촉수 데드락"),
        .pondKappa: ("pond_checkpoint", "연못 체크포인트"),
        .azureGelKing: ("gel_recovery", "젤 복구"),
        .pondFrogKing: ("frog_team_heal", "연못 왕의 회복"),
    ]
    /// Epic+ 고유기(자기타입 시그니처). 저레어는 nil. 서버 pvp_policy.uniqueSkill 1:1.
    /// rider는 자기 타입의 typeShared rider를 **상속** — 선택 AI가 같은 타입 고파워 unique로 typeShared를
    /// 항상 지배하므로(21 > 16.5), 상속하지 않으면 Epic+ 펫은 rider가 영영 발동하지 않는다(E2 실측).
    /// 사실상 "타입 특성": 자기타입 공격(ts/unique)이면 타입 rider가 살아있다.
    static func unique(for kind: PetKind) -> Skill? {
        guard let e = uniqueTable[kind] else { return nil }
        return Skill(id: e.id, name: e.name, type: kind.battleType, power: uniquePower, tier: .unique,
                     rider: typeSharedRiderTable[kind.battleType])
    }

    static let ultimatePower = 24.0

    /// ultimate — 레인보우(variant 4) 궁극기. **타입별 6종**(규칙 파생), 자기타입 시그니처 power 24.
    /// 정규 슬롯이 아니라 충전 게이지(BattleEngine.ultChargeCost)가 차면 발동. 효과는 effects
    /// 페이즈로 분리(현재 순수 고파워). 톤: 개발 밈 아이코닉. 서버 pvp_policy.ultimateSkill 1:1.
    static let ultimateTable: [BattleType: (id: String, name: String)] = [
        .beast:   ("kernel_panic", "커널 패닉"),
        .warrior: ("rm_rf", "rm -rf --no-preserve-root"),
        .chaos:   ("total_outage", "전면 장애"),
        .arcane:  ("context_window_exceeded", "컨텍스트 초과"),
        .machine: ("blue_screen", "블루 스크린"),
        .mascot:  ("full_rollback", "전체 롤백"),
    ]
    /// 타입의 궁극기(순수 — 발동 조건 variant4는 엔진이 isRainbow로 게이팅).
    static func ultimate(for type: BattleType) -> Skill {
        let e = ultimateTable[type]!   // 6타입 전부 정의 — 강제 언랩 안전.
        return Skill(id: e.id, name: e.name, type: type, power: ultimatePower, tier: .ultimate)
    }
    static let ultimateIds: Set<String> = Set(ultimateTable.values.map { $0.id })
    static func isUltimate(_ id: String) -> Bool { ultimateIds.contains(id) }

    /// 궁극기 특수효과 (E2, pet-effects.md §7.5) — 히트 변형 3종(그 한 방의 계산 변경) + 지속/즉시 3종.
    /// 서버 pvp_policy.ULT_EFFECT 1:1. 발동은 BattleEngine.attack이 궁극기 시전 시 적용.
    enum UltimateEffect: Equatable {
        case defIgnore          // rm_rf — 방어무시: defEff × ultDefIgnoreMult로 계산
        case forceCrit          // context_window_exceeded — 확정 크리(크리 draw는 소비, 결과만 강제 — 스트림 보존)
        case splash             // kernel_panic — 후열 전원에 최종 데미지 × ultSplashMult
        case grant(String)      // total_outage/blue_screen — 적 활성에 효과 부여(확정)
        case selfHeal(Double)   // full_rollback — 자힐 maxHP 비율(즉시)
    }
    static let ultDefIgnoreMult = 0.3
    static let ultSplashMult = 0.3
    static let ultimateEffectTable: [String: UltimateEffect] = [
        "rm_rf":                   .defIgnore,
        "context_window_exceeded": .forceCrit,
        "kernel_panic":            .splash,
        "total_outage":            .grant("outage_stun"),
        "blue_screen":             .grant("bsod_lag"),
        "full_rollback":           .selfHeal(0.25),
    ]

    /// 이 펫이 variant까지 해금한 정규 스킬 목록. 슬롯 인덱스 순(선택 AI tie-break 기준).
    /// 서버 pvp_policy.skillsFor 1:1.
    static func skills(kind: PetKind, variant: Int) -> [Skill] {
        var out = [generic(for: kind)]                                   // 슬롯0 — 항상 보유
        if variant >= 1 { out.append(typeShared(for: kind)) }           // 슬롯1 — 이로치1
        if variant >= 2 { out.append(collectionShared(for: kind.collection)) }  // 슬롯2 — 이로치2(오프타입 커버리지)
        if variant >= 3, let u = unique(for: kind) { out.append(u) }    // 슬롯3 — 이로치3, Epic+ 고유기(자기타입)
        // 궁극기(variant 4)는 **의도적으로 여기 없음** — 정규 선택 슬롯이 아니라 BattleEngine 충전 게이지로 발동.
        return out
    }

    /// 스킬 기대 데미지 점수 = power × skillEff × stab (결정적, RNG 없음).
    static func score(_ s: Skill, attackerType: BattleType, defenderType: BattleType) -> Double {
        s.power * skillEffectiveness(s.type, vs: defenderType) * stab(skillType: s.type, petType: attackerType)
    }

    /// 결정적 선택 AI — 점수 최대, 동점이면 슬롯 인덱스 낮은 것(strict >). 서버 selectSkill 1:1.
    /// 전제: `skills`는 비지 않음(`skills(kind:variant:)`가 generic을 항상 첫 슬롯에 넣음).
    /// ⚠️ 파리티: score(power×eff×stab)가 Phase A/B1에선 전부 dyadic rational(power 8/11/12, 배수
    /// 0.5/1.0/1.5/2.0)이라 Swift Double·JS number가 비트동일 → tie-break 결과 일치. B2에서 비-dyadic
    /// power/배수(예: 13, ×1.3)를 도입하면 반올림이 갈려 동점 tie-break가 어긋날 수 있으니 dyadic 유지.
    ///
    /// E3 확장(pet-effects.md §6 축소판, RNG 없이 상태 기반): **자기버프 우선** — 자기 대상 rider 스킬 중
    /// ①일반 버프는 해당 효과 미보유일 때 ②cleanse는 자기에게 디버프가 있을 때가 "우선 후보"가 되고,
    /// 우선 후보가 있으면 그중 점수 최대를 고른다(버프 uptime > 그 턴 데미지). 없으면 기존 최대 데미지.
    /// (원안의 "위급 자힐"은 전용 힐 스킬이 없어 regen 버프 우선으로 흡수 — E3 결정.)
    static func select(from skills: [Skill], attackerType: BattleType, defenderType: BattleType,
                       activeEffectIds: Set<String> = [], hasDebuff: Bool = false) -> Skill {
        func pick(_ candidates: [Skill]) -> Skill {
            var best = candidates[0]
            var bestScore = score(best, attackerType: attackerType, defenderType: defenderType)
            for s in candidates.dropFirst() {
                let sc = score(s, attackerType: attackerType, defenderType: defenderType)
                if sc > bestScore { bestScore = sc; best = s }
            }
            return best
        }
        let buffWanted = skills.filter { s in
            guard let r = s.rider, r.selfTarget, let def = EffectCatalog.effect(r.effectId) else { return false }
            if def.kind == .cleanse { return hasDebuff }
            return !activeEffectIds.contains(r.effectId)
        }
        return pick(buffWanted.isEmpty ? skills : buffWanted)
    }

    /// 스킬 id → 표시명(로그 UI). 구 로그의 "basic"/"signature"는 없음(호출부에서 레거시 폴백).
    static let nameById: [String: String] = {
        var m: [String: String] = [:]
        for e in genericPool { m[e.id] = e.name }
        for (_, pool) in typeSharedPools { for e in pool { m[e.id] = e.name } }
        for (_, e) in collectionSharedTable { m[e.id] = e.name }
        for (_, e) in uniqueTable { m[e.id] = e.name }
        for (_, e) in ultimateTable { m[e.id] = e.name }
        return m
    }()
    static func displayName(id: String) -> String? { nameById[id] }
}
