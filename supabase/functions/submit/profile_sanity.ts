import { COLLECTION } from "../_shared/pet_meta_gen.ts";

// 프로필 위조 sanity. profileJson은 opaque 표시용이고 내용 진실성은 서버가 검증 불가다
// (클라 자가신고 + 사용량 서버 재계산 불가). 순위/보상은 total_coins(HMAC submit으로만 증가)
// 로만 산정하므로 프로필 위조의 피해는 "보드에 가짜 카드 노출"로 제한된다. 다만 배열 길이가
// 절대 상한을 넘는 명백한 오염/blob 폭주는 abuse_flags로 기록한다(저장은 막지 않음 — 표시
// 데이터라 차단 무의미). 상한은 현재 컬렉션 카탈로그와 뱃지 카테고리×티어를 기준으로 둬
// false positive를 0으로 만든다.
const PROFILE_MAX_COLLECTIONS = Math.max(30, new Set(Object.values(COLLECTION)).size);
// 기존 19 카테고리 × 4티어 + 타입 리그 6 타입 × 4티어.
const PROFILE_MAX_BADGES = (19 + 6) * 4;

export function profileArrayOverflow(profile: unknown): { field: string; len: number } | null {
  if (!profile || typeof profile !== "object") return null;
  const p = profile as Record<string, unknown>;
  const cols = Array.isArray(p.completedCollections) ? p.completedCollections.length : 0;
  if (cols > PROFILE_MAX_COLLECTIONS) return { field: "completedCollections", len: cols };
  const badges = Array.isArray(p.clearedBadges) ? p.clearedBadges.length : 0;
  if (badges > PROFILE_MAX_BADGES) return { field: "clearedBadges", len: badges };
  return null;
}
