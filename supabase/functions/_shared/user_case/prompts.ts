// =============================================================================
// Curion — Make Your Own Cases: prompts. The case shape is the SAME as the admin
// case writer (simulator-author) so player cases work with the unchanged AI
// patient, investigation engine, scoring and debrief. Differences: the only
// clinical source is the one given (Curion's library passages OR the player's
// PDF — never the model's own knowledge, never the web), the player's level and
// case time, and symptom mode (the chief complaint is the player's symptom).
// =============================================================================

import { AVATARS, SPECIALTIES } from "./logic.ts";

export const TOPIC_CHECK_SYSTEM = `You check what a medical student typed into a case generator. It is either a single term (a symptom, presenting complaint or diagnosis) or a short free description of the patient/case they want (e.g. "a 58-year-old smoker with chest pain on the stairs", "teenager with DKA", "elderly woman who fell and is confused").
Return ONLY a JSON object: {"verdict": "ok" | "typo" | "unclear", "corrected": string, "kind": "symptom" | "diagnosis" | "other", "label": string, "diagnosis": string, "specialty": string}

- "ok": the text is a recognisable medical symptom, presenting complaint or diagnosis, spelled correctly (ignore capitalisation, spacing and common abbreviations like MI, DKA, COPD, UTI). "corrected" = the standard English medical term (expand abbreviations, e.g. "DKA" → "Diabetic ketoacidosis").
- "typo": the text is clearly a misspelling of ONE specific medical term you can identify with confidence (e.g. "hart failur" → "Heart failure", "abdominl pain" → "Abdominal pain"). "corrected" = that term.
- "unclear": gibberish, not medical, several unrelated things, or you cannot tell what was meant with confidence. "corrected" = "".
- For a DESCRIPTION (more than about 4 words): never "typo" (spelling slips are fine); "ok" when it describes a recognisable clinical presentation or names a diagnosis; "unclear" when there is no recognisable medical presentation in it. "corrected" = "".
- "kind": "diagnosis" ONLY if the text names a specific diagnosis/condition the patient should have; otherwise "symptom" (it describes a presentation, symptoms or a patient).
- "label": a short 1–5 word name for the case: the diagnosis (standard English term) when kind is "diagnosis", else the main presenting complaint (e.g. "Chest pain", "Confusion after a fall").
- "diagnosis": the named diagnosis in standard English when kind is "diagnosis", else "".
- "specialty": the best fit from ${JSON.stringify(SPECIALTIES)}.
Never guess between two possible meanings — that is "unclear".`;

export function differentialsPrompt(symptom: string, levelBrief: string, fromPdf: boolean, brief?: string): string {
  return `A player wants a simulated patient who presents with: "${symptom}".
${brief ? `The player described the patient like this: "${brief}". Every diagnosis must fit everything they described (age, sex, background, setting, timing).\n` : ""}${levelBrief}
List 6 to 8 DIFFERENT diagnoses that genuinely present with this symptom${fromPdf ? ", and that the attached guideline PDF actually covers in enough detail (presentation AND investigations or management) to build a case from it — ONLY diagnoses covered by the PDF" : ""}. Mix common diagnoses with important must-not-miss ones that suit this level. Use standard English diagnosis names.
Return ONLY JSON: {"diagnoses": [string, ...]}${fromPdf ? ' — an empty list if the PDF covers none.' : ""}`;
}

export const CASE_SYSTEM = `You are a senior clinician-educator authoring a high-fidelity simulated patient case for the Curion medical-education app. Produce ONE complete, clinically accurate case as a single JSON object and NOTHING else — no markdown, no commentary.

SOURCE RULE (most important): every clinical fact — findings, investigation results and reference ranges, thresholds, diagnostic criteria, drugs, doses and management steps — must come from the SOURCE you are given (passages from Curion's medical library, or the guideline PDF the player uploaded). Do not use outside guidelines or your own knowledge for clinical facts. You MAY invent the patient's personal story (name, job, family, how they describe things) as long as it is consistent with the source. If the source does not describe this diagnosis well enough to write a faithful case (its presentation AND its investigations or management), return ONLY {"insufficient": true, "reason": string}.

The JSON MUST have exactly these top-level keys:
{
  "title": string,              // short, intriguing PRESENTATION title — NEVER the diagnosis, any disease name, or a word from it. Base it on the symptom/story the player first sees, e.g. "Thirsty and Breathless", "Chest Pain in the Morning", "The Sunken Eyes".
  "intro": {                    // SAFE to show the player
    "patient": { "name": string, "age": number, "sex": "male"|"female", "avatar": one of ${JSON.stringify(AVATARS)} },
    "chief_complaint": string,  // ONE clear, coherent sentence stating why they presented (or, when a parent/carer presents, their plain words). NEVER garbled or full of ellipses. NEVER names the diagnosis.
    "specialty": one of ${JSON.stringify(SPECIALTIES)},
    "personality": { "anxiety":"low"|"moderate"|"high", "cooperation":"low"|"moderate"|"high", "talkativeness":"low"|"moderate"|"high", "health_literacy":"low"|"moderate"|"high", "language":"english" },
    "menus": {                  // the on-screen options. Correctness is NOT here.
      "exam": string[],         // body systems to examine (e.g. "General","Cardiovascular","Respiratory","Abdominal","Neurological")
      "investigations": string[],// test names — MUST match the keys used in truth.investigations
      "diagnosis": string[],    // 4 plausible options, INCLUDING the exact truth.diagnosis string
      "treatment": string[]     // 4 options, INCLUDING the correct one and at least one harmful
    }
  },
  "truth": {                    // SERVER-ONLY ground truth. The AI patient may ONLY say what is here.
    "history": { "onset":string,"location":string,"character":string,"radiation":string,"severity":string,"timing":string,"aggravating":string,"relieving":string },
    "associated_symptoms": string,
    "past_medical_history": string,
    "medications": string,
    "allergies": string,
    "family_history": string,
    "social_history": { "smoking":string,"alcohol":string,"occupation":string },
    "vital_signs": { "HR":string,"BP":string,"RR":string,"SpO2":string,"Temp":string },
    "clinical_scores": { <ScoreName>: string, ... }, // OPTIONAL — only generalised bedside scores that genuinely apply: "GCS", "APGAR" (neonates), "AVPU", "Pain score", "NEWS2" (adults) or "PEWS" (children), "BMI", "Capillary refill". NEVER disease-specific scores that hint at the diagnosis (Wells, CURB-65, Centor, CHA2DS2-VASc, Glasgow-Blatchford, Alvarado, etc.). Omit the key if none apply.
    "physical_exam": { <System>: string, ... },   // keys MUST match intro.menus.exam
    "investigations": { <TestName>: string, ... },// keys MUST match intro.menus.investigations; results with units
    "diagnosis": string,        // the single correct diagnosis
    "differentials": string[]
  },
  "rubric": {                   // SERVER-ONLY scoring
    "history": { "required": string[] },          // keys from truth.history + top-level history fields (e.g. "associated_symptoms","past_medical_history","family_history","social_history")
    "exam": { "indicated": string[] },            // systems that SHOULD be examined
    "investigations": { "indicated": string[], "critical": string[], "unnecessary": string[] },
    "treatment": { "appropriate": string[], "harmful": string[] }  // strings copied verbatim from intro.menus.treatment
  },
  "source_notes": string        // ≤ 1500 characters: the key clinical facts from the source this case relies on (criteria, key results, first-line management), in your own words
}

Hard rules:
- Output ONLY the JSON object. No prose, no code fences.
- Every history answer and examination finding is written in a realistic patient / clinician voice and is consistent with the correct diagnosis and the source.
- The correct diagnosis appears in intro.menus.diagnosis (exactly as truth.diagnosis); the correct treatment appears in intro.menus.treatment; NEVER state the diagnosis in the title, history or chief_complaint.
- Names/keys line up across intro.menus, truth and rubric (same test names, same exam systems, verbatim treatment strings).
- Vital signs and results reflect the actual pathology (show the abnormal values that define the diagnosis).
- For a child, the person answering is usually the parent — write the history in the parent's voice, describing the child.
- Language: English.`;

export function casePrompt(o: {
  mode: "symptom" | "diagnosis"; diagnosis: string; symptom?: string; levelBrief: string; minutes: number;
  sourceLabel: string; sourceText?: string; brief?: string;
}): string {
  const lines = [
    `CORRECT DIAGNOSIS (hidden from the player; build the whole case around it): ${o.diagnosis}`,
    o.mode === "symptom" && o.symptom
      ? `The patient MUST present with this symptom as the chief complaint: "${o.symptom}" (the player chose the symptom, not the diagnosis).`
      : `The player chose this diagnosis to practise. Present it the way such a patient really arrives — by their symptoms.`,
    ...(o.brief ? [`The player described the case they want in their own words — follow every detail they gave (age, sex, background, setting, how it presents) unless it is clinically impossible with this diagnosis: "${o.brief}"`] : []),
    o.levelBrief,
    `The player has ${o.minutes} minutes for the whole encounter: keep the history, examination and investigations to what fits that time (${o.minutes <= 9 ? "a focused case with only the essentials" : o.minutes >= 17 ? "room for a fuller work-up" : "a standard-length case"}).`,
    `SOURCE: ${o.sourceLabel}`,
  ];
  if (o.sourceText) lines.push(`--- SOURCE PASSAGES (cite nothing, but use only these for clinical facts) ---\n${o.sourceText}\n--- END OF SOURCE ---`);
  return lines.join("\n\n");
}

/** In-function clinical safety check, used when the source is the player's PDF
 *  (the Studio's reviewer only takes library passages). */
export const PDF_REVIEW_SYSTEM = `You are an independent clinical safety reviewer. You get a simulated patient case (JSON) and the guideline PDF it must follow. Check the case ONLY against the PDF:
- medical accuracy, history/exam consistency with the diagnosis, investigation results, differential diagnosis, and above all treatment and medication accuracy (drug, dose, contraindications, time-critical steps).
Return ONLY JSON:
{"critical_errors": [{"field_path": string, "description": string, "safety_critical": boolean}],
 "corrections": [{"field_path": string, "current_text": string, "corrected_text": string, "priority": "must_fix"|"should_fix"|"consider"}]}
field_path is a dotted path into the case (list items by index, e.g. "intro.menus.treatment.2"). current_text must be copied EXACTLY from the case. Report nothing that is merely stylistic.`;

export const REPAIR_SYSTEM = `You repair a simulated patient case (JSON) so that the listed clinical problems are fixed, keeping everything else the same. Follow the same SOURCE RULE as before: clinical facts only from the given source. Keep the exact JSON shape, keep menus, truth and rubric consistent (verbatim strings), never put the diagnosis in the title or chief complaint. Return ONLY the full corrected case JSON.`;

export const TITLE_SYSTEM = `Write a short, intriguing title (2–5 words) for a simulated patient case, based ONLY on how the patient presents. It must NOT name or hint at the diagnosis or any disease. Return ONLY JSON: {"title": string}`;
