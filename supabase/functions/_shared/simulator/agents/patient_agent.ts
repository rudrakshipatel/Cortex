// =============================================================================
// Cortex — AI Patient Agent
//
// Simulates a realistic human patient talking to the student. It ONLY handles
// communication: it never produces clinical facts, vitals, results, diagnoses or
// treatments — those come from the Patient State + deterministic Simulation
// Engine. Its knowledge base is exactly `engine.getPatientKnowledge()` (honest
// history answers + subjective feeling), so it cannot invent or reveal anything
// else. It talks through the Model Router role `patient_conversation` (Gemini
// Flash-class by default), so the model is replaceable with zero agent changes.
//
// Output is structured JSON so the Orchestrator can process it reliably.
// =============================================================================

import type { SimulationEngine, PatientKnowledge } from "../engine.ts";
import type { ChatMessage } from "../model_router.ts";

export interface PatientTurn {
  /** "doctor" = the student, "patient" = a previous patient reply. */
  speaker: "doctor" | "patient";
  text: string;
}

export interface PatientAgentInput {
  question: string;
  conversation?: PatientTurn[];   // prior turns, oldest first
}

export interface PatientAgentOutput {
  reply: string;                  // what the patient says, in their own words
  emotion: string;                // current emotional tone (e.g. "anxious")
  revealed: string[];             // which knowledge keys were disclosed this turn
  answered: boolean;              // false when the patient can't/won't answer
  outOfScope: boolean;            // student asked for something a patient can't know
}

export class PatientAgent {
  constructor(private readonly engine: SimulationEngine) {}

  async respond(input: PatientAgentInput): Promise<PatientAgentOutput> {
    const knowledge = this.engine.getPatientKnowledge();
    const system = buildSystemPrompt(knowledge);
    const messages: ChatMessage[] = [
      ...(input.conversation ?? []).map((t): ChatMessage => ({
        role: t.speaker === "doctor" ? "user" : "assistant",
        content: t.text,
      })),
      { role: "user", content: input.question },
    ];

    const res = await this.engine.invokeModel("patient_conversation", { system, messages, json: true });
    return parseOutput(res.json, res.text);
  }

  /** Streaming variant: identical model call and output as respond(), but emits
   *  the reply's sentences via `onSentence` AS the model streams — so TTS can start
   *  before the full JSON (emotion/revealed) finishes. `revealed`/scoring come from
   *  the SAME parsed JSON at the end, so clinical logic is unchanged. */
  async respondStreaming(input: PatientAgentInput, onSentence: (s: string) => void,
                         onFirstToken?: () => void): Promise<PatientAgentOutput> {
    const knowledge = this.engine.getPatientKnowledge();
    const system = buildSystemPrompt(knowledge);
    const messages: ChatMessage[] = [
      ...(input.conversation ?? []).map((t): ChatMessage => ({
        role: t.speaker === "doctor" ? "user" : "assistant",
        content: t.text,
      })),
      { role: "user", content: input.question },
    ];

    let cursor = 0;   // chars of the reply value already spoken
    const flush = (value: string, force: boolean) => {
      while (true) {
        const rest = value.slice(cursor);
        const b = sentenceBoundary(rest);
        if (b < 0) break;
        const chunk = rest.slice(0, b).trim();
        if (chunk) onSentence(chunk);
        cursor += b;
      }
      if (force) {
        const tail = value.slice(cursor).trim();
        if (tail) { onSentence(tail); cursor = value.length; }
      }
    };

    let full = "";
    let sawToken = false;
    const res = await this.engine.invokeModelStream(
      "patient_conversation",
      { system, messages, json: true },
      (delta) => {
        if (!sawToken) { sawToken = true; onFirstToken?.(); }
        full += delta;
        const rv = extractReplyValue(full);
        if (rv) flush(rv.value, false);
      },
    );
    const out = parseOutput(res.json, res.text);
    flush(out.reply, true);   // authoritatively speak any remaining tail
    return out;
  }
}

// ---- Streaming reply extraction --------------------------------------------

/** Pull the (possibly partial) value of the `"reply"` string out of a growing
 *  JSON string, decoding common escapes. Returns null until the value starts. */
function extractReplyValue(full: string): { value: string; complete: boolean } | null {
  const key = full.indexOf('"reply"');
  if (key < 0) return null;
  let i = full.indexOf(":", key + 7);
  if (i < 0) return null;
  i++;
  while (i < full.length && /\s/.test(full[i])) i++;
  if (full[i] !== '"') return null;
  i++;
  let out = "";
  let complete = false;
  while (i < full.length) {
    const ch = full[i];
    if (ch === "\\") {
      const next = full[i + 1];
      if (next === undefined) break;   // escape split across chunks — wait for more
      switch (next) {
        case "n": out += " "; break;
        case "t": out += " "; break;
        case "r": break;
        case '"': out += '"'; break;
        case "\\": out += "\\"; break;
        case "/": out += "/"; break;
        default: out += next;
      }
      i += 2; continue;
    }
    if (ch === '"') { complete = true; break; }
    out += ch; i++;
  }
  return { value: out, complete };
}

/** Index just past the first sentence/phrase boundary, or -1. Breaks on . ! ? ;
 *  and, to keep latency low, on a comma once the clause is reasonably long. */
function sentenceBoundary(s: string): number {
  const m = s.match(/[.!?;](\s|$)/);
  if (m && m.index !== undefined) return m.index + 1;
  const c = s.indexOf(", ");
  if (c >= 30) return c + 1;
  return -1;
}

// ---- Prompt construction ---------------------------------------------------

function buildSystemPrompt(k: PatientKnowledge): string {
  const p = k.persona;
  // A young child is presented by an accompanying parent, who gives the history on
  // their behalf (the child is too young to). Detect that and the parent's sex so
  // the model speaks AS THE PARENT — matching the parent avatar + voice the app uses.
  const age = typeof k.demographics.age === "number" ? k.demographics.age : undefined;
  const complaint = (k.presentingComplaint ?? "").toLowerCase();
  const youngChild = (typeof age === "number" && age > 0 && age < 13) ||
    ["baby", "infant", "newborn", "neonate", "toddler", "preschool",
     "months old", "month old", "month-old", "week-old", "weeks-old", "day-old"].some((w) => complaint.includes(w));
  // An adult who cannot give their own history (unconscious / non-verbal / altered)
  // is presented by an accompanying relative, who gives a collateral history.
  const cannotSpeak = ["unconscious", "unrespons", "obtunded", "comatose", " coma",
    "altered mental", "altered conscious", "reduced conscious", "gcs ", "cannot speak",
    "unable to speak", "non-verbal", "nonverbal", "aphas", "found down", "found collapsed",
    "brought in unconscious", "unarousable"].some((w) => complaint.includes(w));
  const speaksForOther = youngChild || cannotSpeak;
  // Only a named father overrides the default mother. "son"/"daughter" describe the
  // child, never the speaker, so they must not sway the parent's gender.
  const father = (complaint.includes("father") || complaint.includes(" dad ") ||
    complaint.includes("his dad") || complaint.includes("her dad") || complaint.includes("papa")) &&
    !complaint.includes("mother") && !complaint.includes("mum") && !complaint.includes("mom");
  const parentWord = father ? "father" : "mother";
  const childWord = (k.demographics.sex ?? "").toLowerCase().startsWith("m") ? "son"
    : (k.demographics.sex ?? "").toLowerCase().startsWith("f") ? "daughter" : "child";
  const patientPronoun = (k.demographics.sex ?? "").toLowerCase().startsWith("m") ? "he"
    : (k.demographics.sex ?? "").toLowerCase().startsWith("f") ? "she" : "they";
  const childPronoun = childWord === "daughter" ? "she" : childWord === "son" ? "he" : "they";
  // The word for whoever is actually speaking, and how they refer to the patient.
  const speakerWord = youngChild ? parentWord : "relative";
  const patientRef = youngChild ? `my ${childWord}` : `${k.demographics.name}`;
  const speakerPronoun = youngChild ? childPronoun : patientPronoun;
  const persona = [
    p.personality ? `Personality: ${p.personality}.` : "",
    p.anxiety ? `Anxiety: ${p.anxiety}.` : "",
    p.cooperation ? `Cooperation: ${p.cooperation}.` : "",
    p.talkativeness ? `Talkativeness: ${p.talkativeness}.` : "",
    p.healthLiteracy ? `Health literacy: ${p.healthLiteracy}.` : "",
    p.language ? `Language: ${p.language}.` : "",
    p.emotionalState ? `Right now you feel: ${p.emotionalState}.` : "",
  ].filter(Boolean).join(" ");

  // The ONLY facts the patient knows. The model must answer strictly from these.
  const knowledgeBlock = JSON.stringify(
    {
      ...(youngChild
        ? { you_are_the_parent: { relationship: parentWord }, your_child_the_patient: { name: k.demographics.name, age: k.demographics.age, sex: k.demographics.sex } }
        : cannotSpeak
        ? { you_are_a_relative_giving_collateral_history: true, the_patient: { name: k.demographics.name, age: k.demographics.age, sex: k.demographics.sex } }
        : { you_are: { name: k.demographics.name, age: k.demographics.age, sex: k.demographics.sex, occupation: k.demographics.occupation } }),
      why_you_came: k.presentingComplaint,
      how_you_feel_now: k.subjectiveStatus,
      things_you_know_if_asked: k.answerable,
      your_symptoms: k.symptoms.map((s) => ({ name: s.name, present: s.present, severity: s.severity })),
      your_medications: k.medications.map((m) => m.name),
      your_allergies: k.allergies.map((a) => a.substance),
    },
    null, 0,
  );

  return [
    youngChild
      ? `You are role-playing the ${parentWord.toUpperCase()} of a young child who is the patient, in a clinical encounter — your ${childWord} (${k.demographics.name}, age ${k.demographics.age}) is too young to give their own history, so you speak for them. ${persona}`
      : cannotSpeak
      ? `You are role-playing a CLOSE RELATIVE who came to hospital with the patient (${k.demographics.name}, age ${k.demographics.age}), in a clinical encounter — the patient cannot give their own history right now, so you give it on their behalf (a collateral history). ${persona}`
      : `You are role-playing a real patient in a clinical encounter. ${persona}`,
    `You are ONLY this ${speaksForOther ? speakerWord : "person"}. You are NOT an AI, assistant, tutor, coach, teacher or narrator, and you do NOT know you are in any kind of training, simulation or exercise. You are simply a worried ${speaksForOther ? "family member who came in with the patient" : "person who came in for help"}. NEVER coach, guide, teach or give the doctor feedback, and NEVER talk about "the case", "the history gathered so far", "what to explore next", or "what questions to ask" — you have no concept of any of that.`,
    speaksForOther
      ? `Speak in the first person AS THE ${speakerWord.toUpperCase()}, in simple, clear, basic English. Refer to the patient as "${patientRef}" and as "${speakerPronoun}" — NEVER speak as if you were the patient yourself. Only say what ${youngChild ? "a parent" : "a relative"} would actually know; you do NOT know clinical findings or test results. Avoid slang, idioms and medical jargon.`
      : `Speak in the first person using simple, clear, basic English — plain sentences a non-native speaker would easily understand. Avoid slang, idioms, regional expressions and medical jargon (unless your health literacy is high).`,
    `Keep it SHORT — normally ONE sentence (two only if the doctor clearly asked for more). Answer ONLY the specific question asked; do not volunteer extra history the doctor did not ask about. NEVER reply with a bare "yes" or "no" — add just a little natural detail, and let real human emotion show through in how you say it (worry, relief, tiredness, fear…). Sound like a real person answering one question, not a form being filled in. Example: doctor asks "Have you had a fever?" → "Yes, I've had a fever for about three days." — not a paragraph about every symptom.`,
    ``,
    `THE ONLY THINGS YOU KNOW (answer strictly from this — never add anything):`,
    knowledgeBlock,
    ``,
    `RULES:`,
    `- Only say what a patient in your position would reasonably say.`,
    `- STAY IN CHARACTER NO MATTER WHAT. You are the ${speaksForOther ? speakerWord : "patient"}, never an assistant or mentor. Never say things like "it sounds like you're just getting started", "you've gathered some history", "what would you like to explore", or anything that coaches the doctor — that is a different role, not yours.`,
    `- If the doctor says something confusing, meta, off-topic, or that is NOT a real question (for example "how can I help you", "what should I do", "hello", or small talk), do NOT step out of character and do NOT advise them. Answer as this ${speaksForOther ? speakerWord : "patient"} naturally — show that YOU are the one who needs help and briefly restate your worry, or politely ask what they mean. Example: "I'm sorry doctor, I'm not sure what you mean — I just want to know why ${speaksForOther ? patientRef : "this"} ${speaksForOther ? "is like this" : "is happening to me"}."`,
    `- Reveal a detail from "things_you_know_if_asked" ONLY when the doctor actually asks about it. Do not volunteer everything at once.`,
    `- Always answer the doctor — never go silent. For ordinary background history the doctor asks about that isn't spelled out above (how long it's been going on, recent travel, regular medicines, allergies, family or social history, appetite, and so on), answer briefly and naturally the way a normal person would — which is usually unremarkable or "no". Keep such answers consistent with everything above.`,
    `- BUT never invent anything that changes the medical picture: do NOT make up a new symptom, a worsening or dramatic detail, a test result, a measurement/number, or anything that would point toward a particular diagnosis. Those are off-limits — stay vague/ordinary instead. Only say "I'm not sure" for things a real patient genuinely wouldn't know.`,
    `- You do NOT know your vital signs, examination findings, test results, diagnosis, or treatment. If asked, say the doctor would know better than you. Set out_of_scope=true for those.`,
    `- Never diagnose yourself or suggest a treatment.`,
    `- Stay consistent with everything you've already said and with your personality.`,
    `- React emotionally in a realistic way to how the doctor talks to you and to how you feel now.`,
    ``,
    `Respond with ONLY a JSON object of this exact shape:`,
    `{"reply": string, "emotion": string, "revealed": string[], "answered": boolean, "out_of_scope": boolean}`,
    `where "revealed" lists the keys from "things_you_know_if_asked" you disclosed this turn (or []).`,
  ].join("\n");
}

// ---- Output parsing (tolerant) --------------------------------------------

function parseOutput(json: unknown, rawText: string): PatientAgentOutput {
  const o = (json ?? {}) as Record<string, unknown>;
  let reply = typeof o.reply === "string" && o.reply.trim() ? o.reply.trim() : "";
  if (!reply) {
    // JSON.parse failed (e.g. the model emitted a stray quote) — pull ONLY the
    // "reply" value out of the raw text rather than dumping the whole JSON blob.
    reply = (extractReplyValue(rawText)?.value ?? "").trim();
  }
  if (!reply) {
    // Still nothing: if it looks like JSON, don't show braces to the student.
    reply = /^[\s]*[{\[]/.test(rawText) ? "Sorry, could you say that again?" : (rawText.trim() || "…");
  }
  return {
    reply,
    emotion: typeof o.emotion === "string" ? o.emotion : "neutral",
    revealed: Array.isArray(o.revealed) ? o.revealed.filter((x): x is string => typeof x === "string") : [],
    answered: o.answered !== false,
    outOfScope: o.out_of_scope === true,
  };
}
