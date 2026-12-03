-- Clinical Intent System — per-case authored intents + precomputed embeddings.
-- Additive migration. Run once in the Supabase SQL Editor.
--
--   clinical_intents : the authored intents (array of
--                      { id, title, student_phrasings[], patient_response }).
--   intent_vectors   : precomputed phrasing embeddings (array of { id, vectors[][] }),
--                      filled by the simulator-intents edge function on save.
--
-- Both nullable → cases without intents behave exactly as before (Gemini only).

alter table public.simulator_cases
  add column if not exists clinical_intents jsonb,
  add column if not exists intent_vectors   jsonb;
