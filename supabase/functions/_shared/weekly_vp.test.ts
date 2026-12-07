import { deepStrictEqual as assertEquals } from "node:assert/strict";
import { weeklyVpMilestones, weeklyVpWindow } from "./weekly_vp.ts";

Deno.test("weekly VP resets at Monday midnight KST", () => {
  const sunday = weeklyVpWindow(new Date("2026-12-06T14:59:59Z"));
  assertEquals(sunday.weekKey, "2026-11-30");
  assertEquals(sunday.previousDays.length, 6);
  assertEquals(sunday.previousDays[0], {
    start: "2026-11-29T15:00:00.000Z",
    end: "2026-11-30T15:00:00.000Z",
  });
  assertEquals(weeklyVpWindow(new Date("2026-12-06T15:00:00Z")), {
    weekKey: "2026-12-07",
    previousDays: [],
  });
});

Deno.test("weekly VP pays increasing milestones for three through seven days", () => {
  const week = "2026-12-07";
  for (const [i, total] of [0, 0, 0, 200, 450, 800, 1300, 2000].entries()) {
    const grants = weeklyVpMilestones(week, Array(i).fill(true));
    assertEquals(grants.reduce((sum, grant) => sum + grant.amount, 0), total);
    assertEquals(
      grants.map((grant) => grant.grant_key),
      Array.from(
        { length: Math.max(0, i - 2) },
        (_, j) => `weekly-vp-${week}-${j + 3}`,
      ),
    );
  }
});

Deno.test("gaps break the run and a second run cannot duplicate a milestone", () => {
  const week = "2026-12-07";
  assertEquals(
    weeklyVpMilestones(week, [true, false, true, true, false, true, true]),
    [],
  );
  const firstRun = weeklyVpMilestones(week, [true, true, true]);
  assertEquals(
    weeklyVpMilestones(week, [true, true, true, false, true, true, true]),
    firstRun,
  );
  assertEquals(weeklyVpMilestones(week, [false, true, true, true]), firstRun);
});
