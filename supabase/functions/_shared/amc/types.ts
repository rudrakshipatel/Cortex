// =============================================================================
// Curion — AMC exam mode: shared types. Kept entirely apart from the normal
// simulator (no imports of its case knowledge, prompts or guidelines).
// =============================================================================

export type TalksTo = "patient" | "examiner";
export type WhoAnswers = "patient" | "patient_scripted" | "examiner" | "nobody";
export type OnScreen = "patient" | "examiner" | "image";

/** Built-in task types of the admin task bar. Custom ("+") types use any other key. */
export const BUILT_IN_TASKS: Record<string, { label: string; talks_to: TalksTo; who_answers: WhoAnswers; on_screen: OnScreen }> = {
  history:               { label: "History",                              talks_to: "patient",  who_answers: "patient",  on_screen: "patient" },
  ask_examiner:          { label: "Ask examiner (physical examination)", talks_to: "examiner", who_answers: "examiner", on_screen: "examiner" },
  describe_exam:         { label: "Describe the examination",            talks_to: "examiner", who_answers: "nobody",   on_screen: "examiner" },
  explain_investigation: { label: "Explain investigation",               talks_to: "examiner", who_answers: "nobody",   on_screen: "image" },
  diagnosis:             { label: "Diagnosis & differentials",           talks_to: "patient",  who_answers: "nobody",   on_screen: "patient" },
  management:            { label: "Management plan",                     talks_to: "examiner", who_answers: "nobody",   on_screen: "examiner" },
  counselling:           { label: "Counselling",                          talks_to: "patient",  who_answers: "patient",  on_screen: "patient" },
};

export interface StationTask {
  key: string;            // unique within the station, e.g. "t1"
  type: string;           // built-in key or a custom task-type key
  label: string;
  seconds: number;        // ≥ 60; all tasks sum to 480
  instruction: string;    // what the candidate is asked to do, e.g. "Take a focused history from the patient."
  talks_to: TalksTo;
  who_answers: WhoAnswers;
  on_screen: OnScreen;
  image_url?: string;     // the admin-supplied X-ray / ECG / bloods image (never generated)
}

export const DISCIPLINES = ["medicine", "surgery", "womens_health", "paediatrics", "mental_health"] as const;
export const MAIN_FOCUS = ["history_taking", "examination", "diagnostic_formulation", "management_counselling"] as const;
export type MainFocus = typeof MAIN_FOCUS[number];

/** The 13 AMC clinical-exam assessment domains. */
export const DOMAINS: Record<string, string> = {
  approach: "Approach to patient",
  history: "History",
  exam_choice: "Choice & technique of examination",
  exam_accuracy: "Accuracy of examination",
  equipment: "Familiarity with equipment",
  procedure: "Performance of procedure",
  explain_procedure: "Explanation of procedure",
  commentary: "Commentary to examiner",
  investigations_choice: "Choice of investigations",
  investigations_interpretation: "Interpretation of investigation",
  diagnosis: "Diagnosis / differential diagnosis",
  management: "Management plan",
  counselling: "Patient counselling / education",
};

/** Core domains per Predominant Assessment Area: the global rating starts from these. */
export const CORE_DOMAINS: Record<MainFocus, string[]> = {
  history_taking: ["history"],
  examination: ["exam_choice", "exam_accuracy", "commentary"],
  diagnostic_formulation: ["diagnosis", "investigations_interpretation"],
  management_counselling: ["management", "counselling"],
};

export interface Station {
  id: string;
  slug: string;
  title: string;
  discipline: string;
  main_focus: MainFocus;
  reading_seconds: number;
  tasks: StationTask[];
  candidate: Record<string, unknown>;
  patient: Record<string, unknown>;
  examiner: Record<string, unknown>;
  marking: Record<string, unknown>;
}

export interface AttemptLine {
  task_index: number;
  speaker: "candidate" | "patient" | "examiner";
  text: string;
  at_second: number | null;
  typed: boolean;
}

export function taskTotalSeconds(tasks: { seconds: number }[]): number {
  return tasks.reduce((s, t) => s + (Number(t.seconds) || 0), 0);
}
