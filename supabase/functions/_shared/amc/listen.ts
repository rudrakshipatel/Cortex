// =============================================================================
// Curion — AMC station: when the patient (or examiner) simply keeps listening.
//
// A real patient doesn't answer "yeah", "okay" or half a sentence: they wait.
//   staysQuiet()    → decided in code, before any AI call (instant, no AI cost);
//   isSilent()      → the model's own "[silent]" for the less obvious cases;
//   spokenOnly()    → never says or shows a stage direction such as
//                     "*(Waiting for the candidate…)*".
// Tests: listen_test.ts
// =============================================================================

/** Words that only acknowledge or buy time. */
const FILLER = new Set(("yeah yes yep yup yea no nope ok okay okey k right alright sure hmm hm mm mmm mhm mmhmm "
  + "um umm uh uhh er erm ah oh huh so well and but like").split(" "));
/** Of those, the ones that answer a question the patient just asked. */
const ANSWERS = new Set("yeah yes yep yup yea no nope ok okay okey right alright sure mhm mmhmm".split(" "));
const FILLER_PHRASES = /\b(i see|got it|all right|uh huh|mm hmm|you know)\b/g;
/** A sentence can't end on these: more is coming. */
const DANGLING = new Set("and or but the a an your my because if um umm uh uhh er erm".split(" "));

const words = (s: string) => s.toLowerCase().replace(/[’']/g, "").split(/[^a-z0-9]+/).filter(Boolean);

/** A complete question (the speech engine writes the question mark). */
export const isQuestion = (s: string) => /\?["”'’)\s]*$/.test(s);

const meaningful = (s: string) => words(s.toLowerCase().replace(FILLER_PHRASES, " "));

/** True when what the candidate just said needs no answer yet: only an
 *  acknowledgement, or a sentence that clearly stops part-way.
 *  `lastReply` = what the patient / examiner said last ("" = nothing yet);
 *  `unanswered` = what the candidate said since then that got no reply. */
export function staysQuiet(text: string, lastReply = "", unanswered: string[] = []): boolean {
  const t = text.trim();
  if (!t || isQuestion(t)) return false;
  const all = words(t);
  if (!all.length) return false;   // another script or symbols: let the model decide

  const rest = meaningful(t);
  if (rest.every((w) => FILLER.has(w))) {
    if (!rest.some((w) => ANSWERS.has(w))) return true;
    // "Do I need a scan?" — "No." is an answer, so the patient may react. And
    // "are they on and off, and, uh…" — "Yeah." closes the half-asked question.
    const asked = isQuestion(lastReply);
    const halfAsked = unanswered.some((u) => meaningful(u).some((w) => !FILLER.has(w)));
    return !asked && !halfAsked;
  }
  if (/(\.{2,}|…|[-–—,])$/.test(t)) return true;
  return DANGLING.has(all[all.length - 1]);
}

/** Only the words to be spoken: stage directions in brackets or asterisks are removed. */
export function spokenOnly(s: string): string {
  const out = s
    .replace(/\*+\s*[([][\s\S]*?[)\]]\s*\*+/g, " ")
    .replace(/\([^()]*\)|\[[^[\]]*\]/g, " ")
    .replace(/\*[^*\n]+\*/g, " ")
    .replace(/[*[\]()]/g, " ")
    .replace(/\s+/g, " ").trim();
  return /[\p{L}\p{N}]/u.test(out) ? out : "";
}

/** True while a bracket or asterisk is still open, so a half stage direction
 *  is never sent to the voice while the reply is streaming in. */
export function insideDirection(s: string): boolean {
  const n = (re: RegExp) => (s.match(re) ?? []).length;
  return n(/\(/g) > n(/\)/g) || n(/\[/g) > n(/\]/g) || n(/\*/g) % 2 === 1;
}

/** The model chose to keep listening. */
export const isSilent = (reply: string) =>
  /^\W*silent\W*$/i.test(reply) || spokenOnly(reply) === "";
