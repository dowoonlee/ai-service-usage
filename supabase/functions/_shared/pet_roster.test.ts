import { incompatiblePetRosterResponse } from "./pet_roster.ts";
import { COLLECTION } from "./pet_meta_gen.ts";

Deno.test("battle client roster compatibility follows the newest pet in a match", () => {
  const legacy = new Request("https://example.invalid");
  const first = new Request("https://example.invalid", {
    headers: { "x-client-info": "aiusage-pet-roster=253" },
  });
  const current = new Request("https://example.invalid", {
    headers: { "x-client-info": "aiusage-pet-roster=303" },
  });
  if (incompatiblePetRosterResponse(legacy, ["fox", "warrior"]) !== null) throw new Error("legacy team rejected");
  if (incompatiblePetRosterResponse(legacy, ["fox", "lynxCipher"])?.status !== 426) throw new Error("first expansion decoded by legacy client");
  if (incompatiblePetRosterResponse(first, ["fox", "lynxCipher"]) !== null) throw new Error("first expansion rejected");
  if (incompatiblePetRosterResponse(first, ["lynxCipher", "pondFrogKing"])?.status !== 426) throw new Error("second expansion decoded by first client");
  if (incompatiblePetRosterResponse(current, Object.keys(COLLECTION)) !== null) throw new Error("expanded roster rejected");
});
