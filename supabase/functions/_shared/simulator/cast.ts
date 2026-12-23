// The patient character ("patient-N") a NEW case gets, stored once in
// intro.patient.cast and never changed (user rule 2026-12-21). Mirror of
// PatientAvatar.assign (Shared/Models/PatientAvatar.swift) and
// patient_avatar.dart — keep the three in step. When characters are added,
// add them to CURRENT here and in both apps; existing cases keep theirs.

import { parentHistorian } from "./historian.ts";

const CURRENT = {
  youngMan: [1, 3, 13, 14, 15, 21], man: [10, 11, 22, 25, 26], olderMan: [6, 9, 24],
  youngWoman: [2, 12, 16, 17, 18, 19, 20], woman: [4, 7, 23, 27, 28, 29], olderWoman: [5, 8, 30],
  mother: [2, 4, 7, 8, 12, 16, 17, 18, 19, 20, 23, 27, 28, 29],
  father: [1, 3, 10, 11, 13, 14, 21, 22, 25, 26],
  relative: [1, 3, 4, 6, 7, 8, 10, 11, 14, 21, 22, 23, 24, 25, 26, 28, 29, 30],
};

const YOUNG_CHILD = ["baby", "infant", "newborn", "neonate", "toddler", "preschool",
  "months old", "month old", "month-old", "week-old", "weeks-old", "day-old"];
const CANNOT_SPEAK = ["unconscious", "unrespons", "obtunded", "comatose", " coma",
  "altered mental", "altered conscious", "reduced conscious", "gcs ", "confused and",
  "cannot speak", "unable to speak", "non-verbal", "nonverbal", "aphas",
  "found down", "found collapsed", "brought in unconscious", "unarousable"];

/** Same hash as the apps: Swift `(h &* 31 &+ scalar) & 0x7fffffff`. */
function hash(seed: string): number {
  let h = 0;
  for (const ch of seed) h = Number((BigInt(h) * 31n + BigInt(ch.codePointAt(0)!)) & 0x7fffffffn);
  return h;
}

export function assignCast(age: number, sex: string, text: string, seed: string): string {
  const t = (text ?? "").toLowerCase();
  const youngChild = (age > 0 && age < 13) || YOUNG_CHILD.some((w) => t.includes(w));
  const cannotSpeak = CANNOT_SPEAK.some((w) => t.includes(w));
  let pool: number[];
  if (!youngChild && !cannotSpeak) {
    const male = (sex ?? "").toLowerCase().startsWith("m");
    pool = male ? (age >= 60 ? CURRENT.olderMan : age < 35 ? CURRENT.youngMan : CURRENT.man)
                : (age >= 60 ? CURRENT.olderWoman : age < 35 ? CURRENT.youngWoman : CURRENT.woman);
  } else if (youngChild) {
    pool = parentHistorian(t) === "father" ? CURRENT.father : CURRENT.mother;
  } else {
    const wife = t.includes("wife"), husband = t.includes("husband");
    pool = wife && !husband ? CURRENT.mother : husband && !wife ? CURRENT.father : CURRENT.relative;
  }
  return `patient-${pool[hash(seed) % pool.length]}`;
}

/** Stamp intro.patient.cast on a case being saved (keeps one already there). */
export function withCast(intro: Record<string, unknown>, title: string, seed: string): Record<string, unknown> {
  const p = { ...((intro.patient as Record<string, unknown>) ?? {}) };
  if (typeof p.cast === "string" && p.cast) return intro;
  const age = typeof p.age === "number" ? Math.trunc(p.age) : 0;
  p.cast = assignCast(age, String(p.sex ?? ""), `${String(intro.chief_complaint ?? "")} ${title}`, seed);
  return { ...intro, patient: p };
}
