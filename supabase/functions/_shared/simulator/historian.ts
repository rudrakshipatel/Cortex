// Who gives the history for a young child: the mother or the father.
//
// Shared by the patient agent (which ROLE-PLAYS the parent) and the voice picker
// (which gives that parent a male/female voice) so the words and the voice always
// agree. The apps run the same rule for the parent's avatar
// (PatientAvatar.swift / patient_avatar.dart) — keep the three in step.
//
// Order of evidence:
//   1. An explicit historian phrase — "brought in by her father", "accompanied by
//      his mum", "the father reports…", "according to the mother". If only one
//      parent is named this way, that parent is the historian.
//   2. Otherwise, a parent who is merely mentioned: father/dad named and no
//      mother/mum → father.
//   3. Otherwise the mother (the usual default).
// Words like "son"/"daughter"/"boy"/"girl" describe the CHILD, never the speaker,
// so they never decide this.

export type Parent = "mother" | "father";

const MOTHER = "(?:grand|step)?(?:mother|mum|mom|mummy|mommy|mama)";
const FATHER = "(?:grand|step)?(?:father|dad|daddy|papa)";
const POSSESSIVE = "(?:his|her|their|the|a|an|its|my)?\\s*(?:single\\s+|worried\\s+|anxious\\s+|young\\s+)?";
const ARRIVE = "(?:brought|accompanied|carried|presented|presents|comes|came|arrives|arrived|attends|attended|seen|escorted|rushed|taken)";
const SPEAK = "(?:reports?|says|said|states?|stated|notes?|noted|noticed|explains?|explained|describes?|described|is\\s+(?:worried|concerned|anxious)|was\\s+(?:worried|concerned)|brings|brought|gives|gave|provides|tells|told|recalls|mentions|complains)";

function explicit(t: string, who: string): boolean {
  return [
    new RegExp(`\\b${ARRIVE}(?:\\s+(?:in|along|here|to\\s+\\w+))?\\s+(?:by|with)\\s+${POSSESSIVE}${who}\\b`),
    new RegExp(`\\b${who}\\s+${SPEAK}\\b`),
    new RegExp(`\\b(?:per|according\\s+to)\\s+${POSSESSIVE}${who}\\b`),
    new RegExp(`\\bhistory\\s+(?:is\\s+)?(?:given|provided|obtained|taken)\\s+(?:by|from)\\s+${POSSESSIVE}${who}\\b`),
  ].some((r) => r.test(t));
}

/** Which parent speaks for a young child, from the case text (any case). */
export function parentHistorian(text: string): Parent {
  const t = ` ${(text ?? "").toLowerCase().replace(/\s+/g, " ")} `;
  const m = explicit(t, MOTHER), f = explicit(t, FATHER);
  if (f && !m) return "father";
  if (m && !f) return "mother";
  const mentionsMother = new RegExp(`\\b${MOTHER}\\b`).test(t);
  const mentionsFather = new RegExp(`\\b${FATHER}\\b`).test(t);
  return mentionsFather && !mentionsMother ? "father" : "mother";
}
