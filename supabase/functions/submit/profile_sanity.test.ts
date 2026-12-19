import { COLLECTION } from "../_shared/pet_meta_gen.ts";
import { profileArrayOverflow } from "./profile_sanity.ts";

Deno.test("a completed current collection catalog is legitimate; excess entries are flagged", () => {
  const completedCollections = [...new Set(Object.values(COLLECTION))];
  if (profileArrayOverflow({ completedCollections }) !== null) {
    throw new Error("valid complete collection roster was flagged");
  }
  const overflow = profileArrayOverflow({ completedCollections: Array.from({ length: Math.max(30, completedCollections.length) + 1 }) });
  if (overflow?.field !== "completedCollections") throw new Error("collection overflow was not flagged");
  const legacy = Array.from({ length: 76 }, (_, i) => `legacy.${i}`);
  const league = ["beast", "warrior", "chaos", "arcane", "machine", "mascot"].flatMap(type =>
    ["localhost", "dev", "staging", "production"].map(tier => `typeLeague.${type}.${tier}`));
  if (profileArrayOverflow({ clearedBadges: [...legacy, ...league] }) !== null) throw new Error("valid 100 badges flagged");
  if (profileArrayOverflow({ clearedBadges: Array.from({ length: 101 }) })?.field !== "clearedBadges") {
    throw new Error("badge overflow was not flagged");
  }
});
