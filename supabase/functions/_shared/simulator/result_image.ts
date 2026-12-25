// =============================================================================
// Result pictures for simulator cases: the prompt that paints a scan (admin side)
// and the stored links (player side). Pure, so it is tested without a network.
// Scans only: an ECG is read from the live monitor and its written result.
// =============================================================================

export const SCAN_STYLES: Record<string, string> = {
  xray: "A single plain radiograph (X-ray) as shown on a hospital PACS viewer: greyscale, bone white, air black, realistic exposure and fine film grain. AIR IS ALWAYS THE DARKEST THING: lungs, throat, voice box and windpipe are dark, darker than the soft tissue around them, never pale or white. A narrowed windpipe is a dark column that tapers to a thin DARK line at the narrow point, then goes on as a dark column down into the chest",
  ct: "A single CT slice as shown on a hospital PACS viewer: greyscale, correct window for the region, realistic CT noise and resolution",
  mri: "A single MRI slice as shown on a hospital PACS viewer: greyscale, contrast true to the stated sequence, realistic MRI texture",
  ultrasound: "A single ultrasound frame as saved from the machine: greyscale speckle inside a fan-shaped or rectangular sector on black, realistic shadowing and gain, colour only if Doppler is described",
  angiogram: "A single digital subtraction angiography frame: greyscale, contrast-filled vessels dark on a pale even background",
  mammogram: "A single mammogram view: greyscale on black, realistic breast tissue texture and compression",
  nuclear: "A single nuclear medicine scan image: realistic count noise and low resolution, in the usual colour or grey scale for the tracer",
};

export const isImageType = (t: unknown): t is string => typeof t === "string" && t in SCAN_STYLES;

type FilmScan = { type: string; name: string; description: string; age?: number; ageMonths?: number; sex?: string };

/** "60-year-old male", "3-month-old female"; a stored age of 0 is a baby, not an unknown age. */
function patient(o: FilmScan): string {
  const months = o.ageMonths && o.ageMonths > 0 && !(o.age && o.age > 2) ? o.ageMonths : 0;
  const age = months ? `${months}-month-old` : o.age === 0 ? "baby under 1 year old," : o.age && o.age > 0 ? `${o.age}-year-old` : "";
  return [age, o.sex === "male" || o.sex === "female" ? o.sex : ""].filter(Boolean).join(" ");
}

// Unless told, the image model gives every child the bones and proportions of an adult.
const childRule = (o: FilmScan): string[] => o.ageMonths || (o.age !== undefined && o.age < 16)
  ? [`THE PATIENT IS A CHILD (${patient(o)}): the body, proportions and bones must be those of this exact age, never an adult's. Growth plates are open, and bone ends that have not turned to bone yet at this age are missing or small. A baby has a short wide chest with level ribs, a relatively large heart and thymus, a large head, a short neck, and mostly cartilage at the hips and knees.`]
  : [];

// Left and right come out swapped when they are named only by the patient's side.
const SIDES = "LEFT AND RIGHT: frontal and axial pictures are seen as if facing the patient. The patient's RIGHT side is the LEFT half of the picture; the patient's LEFT side is the RIGHT half of the picture. In a frontal picture of one upright knee, lower leg, thigh or hip, the outer side (with the fibula) of a RIGHT limb is on the LEFT of the picture, and of a LEFT limb on the RIGHT.";

// A scan with contrast: normal chambers otherwise come out grey, like a clot or a mass.
const CONTRAST = "If contrast was given: blood is evenly bright. Every normal heart chamber and vessel in the slice is filled evenly from wall to wall, and the same chamber keeps the same brightness in every panel, with no grey patch or dark area in it. Only a finding described below is darker.";

export function scanPrompt(o: FilmScan): string {
  const who = patient(o);
  return [
    `${SCAN_STYLES[o.type]}.`,
    `Investigation: ${o.name.trim().slice(0, 160)}${who ? `, ${who} patient` : ""}.`,
    `It must show exactly this, with every finding on the stated side and at the stated site and size:\n${o.description.trim().slice(0, 4000)}`,
    ...childRule(o),
    `${SIDES} Anatomically correct, one image only, filling the frame, on black.`,
    "Do not add any abnormality that isn't described. No text, letters, numbers, labels, arrows, circles, measurements, logos, side markers, borders or patient details anywhere.",
  ].join("\n\n");
}

// ---- Films --------------------------------------------------------------------
//
// A CT, an MRI, an echo… is read as a moving picture, not one still. The image model draws
// nine frames as one 3 × 3 sheet; the apps show the frames one after another, on a loop.
// filmMotion() mirrors SimFilm.motion(type:name:) in Shared/Logic/SimFilm.swift.

/** scroll: through the slices. beat: one heartbeat. sweep: the probe moves. run: contrast flows. */
export type FilmMotion = "scroll" | "beat" | "sweep" | "run";

/** How a scan moves on the doctor's screen; null when it is a single still (X-ray…). */
export function filmMotion(type: string, name: string): FilmMotion | null {
  const n = name.toLowerCase();
  if (type === "ct" || type === "mri") return "scroll";
  if (type === "ultrasound") return /echocardio|\becho\b|\btte\b|\btee\b/.test(n) ? "beat" : "sweep";
  if (type === "angiogram") return "run";
  if (type === "mammogram") return /tomosynthesis/.test(n) ? "scroll" : null;
  if (type === "nuclear") return /\bpet\b|\bspect\b/.test(n) ? "scroll" : null;
  if (type === "xray") return /swallow|fluorosc/.test(n) ? "run" : null;
  return null;
}

/** Divides by 3 (whole frames) and by 16 (the image model's rule). */
export const FILM_SHEET = 2016;

const FILM_FRAMES: Record<FilmMotion, string> = {
  scroll: "NINE PARALLEL SLICES of one scan, in equal steps and all in the same plane: one scroll from the first level to the last. From level to level the anatomy and the outer outline change the way they really do",
  beat: "NINE CONSECUTIVE FRAMES of one heart ultrasound loop: exactly one heartbeat, so panel 9 leads straight back into panel 1. Between two panels only the walls and valves move, by a small smooth step",
  sweep: "NINE CONSECUTIVE FRAMES of one ultrasound clip: the probe sweeps slowly and steadily. Between two panels the picture changes only by a small, smooth, anatomically correct step",
  run: "NINE CONSECUTIVE FRAMES of one contrast run: the contrast flows in steadily. The patient and the camera do not move",
};

// A description says what is seen, often at one level only. Left to itself the image model
// invents the other frames, so a text model first plans what belongs in each of the nine.
const PLAN_RULES: Record<FilmMotion, string> = {
  scroll: `- One scroll, frame 1 the highest (or most right or front) level, frame 9 the lowest, in equal steps. Choose the range so that every finding you show is met at its own real level: start just above the first and end just below the last.
- Name the exact anatomical level of each frame and what a radiologist sees there: which organs, vessels, chambers or bones are cut, and roughly how large. A structure is listed only at levels where it really exists.
- Give each finding only in the frames that cut it: small where it starts, largest in the middle, gone after it ends. Say in the other frames that the structure is normal.
- A finding stays inside its own structure. A clot lies inside its vessel, with contrast around it, and never reaches into a heart chamber, the heart wall or the lung unless the description says so. When the vessel leaves the slice, so does the clot.
- With contrast, say in every frame that each normal heart chamber and vessel is evenly bright from wall to wall.
- A finding at another level than the main one (for example enlarged right heart chambers with a clot in the pulmonary arteries) gets its own frames at its own level, with the chambers named by position and compared in size.`,
  beat: `- Choose the apical four-chamber view whenever the description allows it and the main finding can be seen in it; it is drawn most reliably. Use a parasternal or transoesophageal view only when the finding needs it.
- Stay in greyscale whenever chamber size, wall movement, leaflet shape, a mass or fluid already shows the case, even if the description also mentions a leak; leave the leak out then. Use colour only when a leak is the one thing to see.
- Name every chamber with its place in the picture, for example "the lower right chamber (left atrium)". In an apical view the ventricles are the upper chambers and the atria the lower ones; in a transoesophageal four-chamber view the atria are the upper ones.
- Regurgitation in colour lies in the chamber behind the leaking valve, never in the one in front of it: a mitral leak is a jet in the left atrium, a tricuspid leak in the right atrium, an aortic leak in the left ventricle, and only while that valve should be closed.
- One heartbeat in one view: frame 1 end-diastole, frames 2 to 4 the ventricles squeeze, frame 5 end-systole, frames 6 to 9 they relax and fill, so frame 9 leads back into frame 1.
- For each frame: how large each chamber in the view is compared with frame 1, how each wall moves, and whether each valve is open, opening, closing or closed. Mitral and tricuspid valves are closed in frames 1 to 5 and open in frames 6 to 8, and close again in frame 9. The aortic and pulmonary valves are the other way round: open in frames 2 to 4, closed in the others.
- Describe every valve in view in every frame by its shape, never only as "open" or "closed". Closed: the leaflets meet and form one thin unbroken line across the valve ring. Open: the leaflets have swung apart, their tips point along the blood flow (mitral and tricuspid: into the ventricle), and lie almost flat along the walls; the tips are far apart and never touch, and between them is nothing but black blood, so that the atrium and the ventricle of that same side join into one black space. Never describe an open normal valve as a peak, tent or dome. A stiff or narrowed valve opens only as far as the description says; then give its shape and how narrow its gap is.
- The walls between the right and left heart never open: in a four-chamber view the wall between the two atria and the wall between the two ventricles are one complete unbroken line in all nine frames, also while the valves are open. Say so in every frame, unless the description names a hole.
- Weak or absent movement, a stiff valve or fluid stays true to the description in every frame.`,
  sweep: `- One slow, steady sweep of the probe in one view: the main finding comes in, is best seen in frames 4 to 6, and leaves again or stays at the edge.
- For each frame: which structures are in view, where (left, right, near, deep), how large, and how much of the finding is cut.
- One patient side and one probe position only. No split screen, no second body part.`,
  run: `- One contrast run seen by a still camera: frame 1 is before the contrast arrives, frames 2 to 5 it moves along, frames 6 to 9 everything that can fill is full.
- For each frame: how far the contrast has come in each named branch. A narrowing shows as contrast passes it; beyond a complete blockage nothing ever fills, except by collaterals when the description says so.`,
};

/** What belongs in each of the nine frames of a film. */
export interface FilmPlan { view: string; frames: string[] }

export function filmPlanSystem(motion: FilmMotion): string {
  return `You are a consultant radiologist. A picture model will draw a short teaching video of one investigation as nine frames. It draws what it is told and knows no anatomy, so you write what is in each frame.
Return only JSON: {"view": string, "frames": [exactly nine strings]}
Rules:
- "view": what is the same in all nine frames, in one or two sentences: one modality, one plane or view, one window or sequence, patient position, contrast. If the description names several views, planes, phases or modes, choose the one that shows the main finding best and leave the others out.
- The mode never changes during the film. Doppler colour is on in all nine frames or in none: choose colour only when the main finding can't be seen without it, and say which.
- "frames": what is seen in frame 1 to 9, 25 to 60 words each. Plain visual words: position (patient's left or right), size, shape, brightness.
${PLAN_RULES[motion]}
- Sides, in frontal and axial pictures: the patient's right side is the LEFT half of the picture, the patient's left side is the RIGHT half. Name both every time a side matters, for example "in the patient's right temporal bone, in the left half of the picture", and say what the healthy opposite side looks like. A blocked artery and the tissue it feeds are on the same side: beyond the block the vessels are MISSING on that side, while the healthy side is full of vessels.
- The patient's age decides the anatomy. In a child say how the bones, growth plates and proportions differ from an adult's.
- Every finding must fit the description: the same side, site and size. Leave out a finding that can't be seen in the chosen view. Add no other abnormality; what isn't mentioned is normal.
- From one frame to the next only a small, anatomically correct step.
- Before you answer, check every frame: could this really be cut at this level or moment, on this side? Correct it if not.
- Never name the diagnosis. Ask for no text, labels, arrows, measurements or markers.`;
}

/** The model's answer, checked: nine described frames or an error. */
export function normaliseFilmPlan(raw: unknown): FilmPlan {
  const o = (raw && typeof raw === "object" ? raw : {}) as Record<string, unknown>;
  const text = (v: unknown, max: number) => typeof v === "string" ? v.replace(/\s+/g, " ").trim().slice(0, max) : "";
  const view = text(o.view, 800);
  const frames = (Array.isArray(o.frames) ? o.frames : []).map((f) => text(f, 700));
  if (!view || frames.length !== 9 || frames.some((f) => !f)) throw new Error("no usable film plan");
  return { view, frames };
}

export function filmPlanRequest(o: FilmScan): string {
  const who = patient(o);
  return `Investigation: ${o.name.trim().slice(0, 160)}${who ? ` (${who} patient)` : ""}\n\nDescription:\n${o.description.trim().slice(0, 4000)}`;
}

// Left to itself the image model keeps the valves shut in all nine panels.
const BEAT_VALVES = [
  "WHERE THINGS ARE, the same in all nine panels. In an apical view from the chest the tip of the heart is at the top, so the two VENTRICLES are the two UPPER chambers and the two ATRIA the two LOWER chambers; the right heart is on the left, the left heart on the right. Only in a view from the gullet (transoesophageal) is it the other way up, atria above and ventricles below. THE HEART'S MIDDLE WALL STAYS WHOLE: one grey wall runs down the middle from top to bottom in every panel and never breaks, so left and right never join.",
  "THE VALVES MUST VISIBLY OPEN AND CLOSE; this is what makes the loop a beating heart. Mitral and tricuspid valves, where they are in view, work like a pair of doors between atrium and ventricle. Panels 1 to 5 and 9, CLOSED: one thin unbroken line straight across. Panels 6, 7 and 8, WIDE OPEN: that line is erased. Each leaflet hangs only on its hinge at the edge of the ring, and its free end has swung into the VENTRICLE until it runs along the wall, parallel to it: one short stroke along the outer wall, one along the middle wall. Between them is a wide empty black passage, as wide as the ring itself; a line drawn from the atrium into the ventricle touches nothing. No line across, not even a dotted, bent or peaked one, and never a stroke or piece of valve inside an atrium. An aortic valve in view is open in panels 2 to 4 and closed in the others. Only a valve described below as stiff, narrowed, billowing or not closing differs, exactly as described.",
  "If there is Doppler colour: a leak is a colour cloud that starts at the closed valve and lies ONLY in the atrium behind it, while the ventricle on the other side of that valve stays completely black. In an apical view a mitral leak fills the LOWER RIGHT chamber and the upper right stays black; a tricuspid leak fills the LOWER LEFT chamber and the upper left stays black.",
].join("\n");

export function filmPrompt(o: FilmScan, motion: FilmMotion, plan: FilmPlan): string {
  const who = patient(o);
  const style = SCAN_STYLES[o.type].replace(/^A single (.*?)(?: as | view| image|:|,)/, (m) => m.replace("A single", "Each panel is one"));
  return [
    `A square contact sheet, 3 columns by 3 rows, of ${FILM_FRAMES[motion]}. Read left to right, top to bottom.`,
    "ALIGNMENT IS CRITICAL: the panels are cut apart and played one after another as a video. Every panel is exactly one third of the width and of the height. In every panel the plane, centre, scale, angle, brightness and contrast are identical. The kind of picture never changes either: the same mode, window or sequence in all nine, and Doppler colour in all nine panels or in none. No panel spills into its neighbour: keep a thin black margin around the body or the ultrasound sector in every panel. No lines or borders between panels.",
    `${style}.`,
    `Investigation: ${o.name.trim().slice(0, 160)}${who ? `, ${who} patient` : ""}.`,
    `The same in all nine panels: ${plan.view}`,
    ...(motion === "beat" ? [BEAT_VALVES] : []),
    ...(o.type === "ct" ? [CONTRAST] : []),
    ...childRule(o),
    `What each panel shows. Follow this exactly, with every finding on the stated side, at the stated site and size, and only in the panels that name it:\n${plan.frames.map((f, i) => `Panel ${i + 1}: ${f}`).join("\n")}`,
    `${SIDES} This holds in every panel. Anatomically correct.`,
    "Do not add any abnormality that isn't described. No text, letters, numbers, labels, arrows, circles, measurements, scales, logos, side markers, borders or patient details anywhere.",
  ].join("\n\n");
}

// ---- Player side --------------------------------------------------------------

/** truth.investigation_images → the picture for each investigation, by lower-cased name. */
export function resultImages(rawTruth: Record<string, unknown>): Map<string, { url: string; type: string }> {
  const out = new Map<string, { url: string; type: string }>();
  for (const v of Array.isArray(rawTruth.investigation_images) ? rawTruth.investigation_images : []) {
    const i = (v ?? {}) as Record<string, unknown>;
    if (typeof i.investigation !== "string" || typeof i.url !== "string" || !/^https:\/\//.test(i.url)) continue;
    out.set(i.investigation.trim().toLowerCase(), { url: i.url, type: isImageType(i.type) ? i.type : "" });
  }
  return out;
}
