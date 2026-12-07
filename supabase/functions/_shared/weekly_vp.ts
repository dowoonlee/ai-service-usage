const DAY = 86_400_000;
const KST_OFFSET = 9 * 3_600_000;
const REWARDS = [200, 250, 350, 500, 700];

export function weeklyVpWindow(now: Date) {
  const kst = new Date(now.getTime() + KST_OFFSET);
  const today = Math.floor(kst.getTime() / DAY) * DAY;
  const weekday = (kst.getUTCDay() + 6) % 7; // Monday = 0
  const monday = today - weekday * DAY;
  const iso = (ms: number) => new Date(ms).toISOString();
  return {
    weekKey: iso(monday).slice(0, 10),
    previousDays: Array.from({ length: weekday }, (_, i) => ({
      start: iso(monday + i * DAY - KST_OFFSET),
      end: iso(monday + (i + 1) * DAY - KST_OFFSET),
    })),
  };
}

// Reconcile all milestones earned this week, including a prior day whose grant write failed.
export function weeklyVpMilestones(
  weekKey: string,
  activeDays: readonly boolean[],
) {
  let run = 0;
  let best = 0;
  for (const active of activeDays) {
    run = active ? run + 1 : 0;
    best = Math.max(best, run);
  }
  return REWARDS.slice(0, Math.max(0, best - 2)).map((amount, index) => ({
    amount,
    grant_key: `weekly-vp-${weekKey}-${index + 3}`,
  }));
}
