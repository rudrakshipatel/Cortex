import { assertEquals } from "https://deno.land/std@0.224.0/assert/mod.ts";
import { DR_VIX_VOICE, examinerVoice } from "./store.ts";
import { pickPatientVoice } from "../simulator/runtime.ts";

Deno.test("Dr. Vix examines with his own male voice, never the default", () => {
  assertEquals(examinerVoice(() => undefined), DR_VIX_VOICE);
  assertEquals(examinerVoice((k) => k === "AMC_EXAMINER_VOICE" ? "other" : undefined), "other");
  assertEquals(examinerVoice(() => undefined, "deepgram"), undefined);
});

Deno.test("his voice counts as a man's: never picked for a woman", () => {
  const env = (k: string) => k === "SIM_TTS_VOICES_FEMALE" ? DR_VIX_VOICE : undefined;
  assertEquals(pickPatientVoice({ sex: "female", age: 30, seed: "x" }, env), undefined);
});
