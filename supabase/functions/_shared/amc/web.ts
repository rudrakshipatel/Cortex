// =============================================================================
// AMC guideline LINKS — read a guideline web page (or a linked PDF) so the
// station generator can use it. The admin adds links only for sites the AI can
// open (no check on save); sites that block reading are uploaded as PDFs.
// Admin-only callers (amc-author). http(s) only; local / private hosts refused.
// =============================================================================

/** Below this much readable text a page is treated as unreadable (JS-only app,
 *  login wall, cookie wall, bot block). */
export const MIN_TEXT_CHARS = 800;
/** Per-link cap on page content (lean HTML) handed to the model (Gemini 2.5 Pro has a large context;
 *  this keeps one huge page from crowding out the rest). */
export const MAX_TEXT_CHARS = 250_000;
const MAX_BYTES = 30 * 1024 * 1024;

export type LinkRead =
  | { ok: true; kind: "text"; title: string; text: string; finalUrl: string }
  | { ok: true; kind: "pdf"; title: string; bytes: Uint8Array; finalUrl: string }
  | { ok: false; reason: string };

/** A public http(s) URL — no localhost / private ranges / metadata hosts. */
export function safeUrl(raw: string): URL | null {
  let u: URL;
  try { u = new URL(raw.trim()); } catch { return null; }
  if (u.protocol !== "https:" && u.protocol !== "http:") return null;
  const h = u.hostname.toLowerCase().replace(/^\[|\]$/g, "");
  if (!h.includes(".") || h === "localhost" || h.endsWith(".local") || h.endsWith(".internal")) return null;
  if (/^(127\.|10\.|0\.|169\.254\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.)/.test(h)) return null;
  if (h === "::1" || h.startsWith("fc") || h.startsWith("fd") || h.startsWith("fe80")) return null;
  return u;
}

const ENTITIES: Record<string, string> = { amp: "&", lt: "<", gt: ">", quot: '"', apos: "'", nbsp: " ", ndash: "–", mdash: "—", hellip: "…", deg: "°", micro: "µ", times: "×", plusmn: "±", le: "≤", ge: "≥", rsquo: "’", lsquo: "‘", rdquo: "”", ldquo: "“" };

function decode(s: string): string {
  return s.replace(/&(#x[0-9a-f]+|#\d+|[a-z]+);/gi, (m, e: string) => {
    if (e[0] === "#") {
      const n = e[1] === "x" || e[1] === "X" ? parseInt(e.slice(2), 16) : parseInt(e.slice(1), 10);
      return Number.isFinite(n) ? String.fromCodePoint(n) : m;
    }
    return ENTITIES[e.toLowerCase()] ?? m;
  });
}

/** Readable text from HTML: drops scripts/styles/nav chrome, keeps headings,
 *  paragraphs, list items and table cells on their own lines. */
export function htmlToText(html: string): { title: string; text: string } {
  const title = decode((html.match(/<title[^>]*>([\s\S]*?)<\/title>/i)?.[1] ?? "").replace(/\s+/g, " ").trim());
  const main = html.match(/<main[\s\S]*?<\/main>/i)?.[0] ?? html.match(/<article[\s\S]*?<\/article>/i)?.[0] ?? html;
  const text = decode(main
    .replace(/<(script|style|noscript|svg|nav|footer|header|iframe|select|button)[\s\S]*?<\/\1>/gi, " ")
    .replace(/<!--[\s\S]*?-->/g, " ")
    .replace(/<(br|\/p|\/div|\/li|\/tr|\/h[1-6]|\/section|\/table|\/ul|\/ol)[^>]*>/gi, "\n")
    .replace(/<(li)[^>]*>/gi, "\n• ")
    .replace(/<(td|th)[^>]*>/gi, " | ")
    .replace(/<[^>]+>/g, " "))
    .replace(/\r/g, "")
    .replace(/[ \t\f\v]+/g, " ")
    .replace(/ *\n */g, "\n")
    .replace(/^(•|\|)[\s|•]*$/gm, "")
    .replace(/\n{3,}/g, "\n\n")
    .trim();
  return { title, text };
}

/** Lean HTML for the model: keeps headings, lists and TABLES (so a severity
 *  table keeps its columns), drops scripts, styles, menus and every attribute
 *  except colspan/rowspan. */
export function htmlForModel(html: string): string {
  const body = html.match(/<main[\s\S]*?<\/main>/i)?.[0] ?? html.match(/<article[\s\S]*?<\/article>/i)?.[0]
    ?? html.match(/<body[\s\S]*<\/body>/i)?.[0] ?? html;
  return body
    .replace(/<(script|style|noscript|svg|nav|footer|header|iframe|select|button|picture|video|audio)[\s\S]*?<\/\1>/gi, "")
    .replace(/<!--[\s\S]*?-->/g, "")
    .replace(/<(img|input|link|meta|source|br|hr)\b[^>]*>/gi, (m, t: string) => (t.toLowerCase() === "br" ? "<br>" : t.toLowerCase() === "hr" ? "<hr>" : ""))
    .replace(/<\/?(div|span|form|section|aside|a|font|center|label|fieldset)\b[^>]*>/gi, " ")
    .replace(/<([a-z][a-z0-9]*)\b([^>]*)>/gi, (_m, tag: string, attrs: string) => {
      const keep = (attrs.match(/\b(colspan|rowspan)\s*=\s*("[^"]*"|'[^']*'|\d+)/gi) ?? []).join(" ");
      return `<${tag.toLowerCase()}${keep ? " " + keep : ""}>`;
    })
    .replace(/\r/g, "")
    .replace(/[ \t]+/g, " ")
    .replace(/ *\n[\n ]*/g, "\n")
    .replace(/<(p|li|td|th|h[1-6])>\s*<\/\1>/gi, "")
    .trim();
}

/** Fetch a guideline link as the generator would see it. */
export async function readGuidelineLink(raw: string): Promise<LinkRead> {
  const u = safeUrl(raw);
  if (!u) return { ok: false, reason: "That isn't a public web link (it must start with https://)." };
  let res: Response;
  try {
    res = await fetch(u.toString(), {
      redirect: "follow",
      signal: AbortSignal.timeout(25_000),
      headers: {
        "User-Agent": "Mozilla/5.0 (compatible; CurionGuidelineReader/1.0)",
        "Accept": "text/html,application/xhtml+xml,application/pdf;q=0.9,*/*;q=0.5",
        "Accept-Language": "en-AU,en;q=0.9",
      },
    });
  } catch (e) {
    return { ok: false, reason: `The site didn't respond (${e instanceof Error ? e.name : "error"}).` };
  }
  const finalUrl = res.url || u.toString();
  if (!safeUrl(finalUrl)) return { ok: false, reason: "The link redirected somewhere that can't be read." };
  if (res.status === 401 || res.status === 403) return { ok: false, reason: `The site blocks automated reading (${res.status}).` };
  if (!res.ok) return { ok: false, reason: `The site answered ${res.status}.` };
  const len = Number(res.headers.get("content-length") ?? 0);
  if (len > MAX_BYTES) return { ok: false, reason: "The file is too large to read from a link — upload it as a PDF." };
  const type = (res.headers.get("content-type") ?? "").toLowerCase();
  const bytes = new Uint8Array(await res.arrayBuffer());
  if (bytes.length > MAX_BYTES) return { ok: false, reason: "The file is too large to read from a link — upload it as a PDF." };

  const name = decodeURIComponent(new URL(finalUrl).pathname.split("/").pop() ?? "").replace(/\.pdf$/i, "");
  if (type.includes("application/pdf") || (bytes.length > 4 && new TextDecoder().decode(bytes.subarray(0, 5)) === "%PDF-")) {
    return { ok: true, kind: "pdf", title: name || new URL(finalUrl).hostname, bytes, finalUrl };
  }
  if (!type.includes("html") && !type.includes("text")) return { ok: false, reason: `It's not a web page or PDF (${type || "unknown type"}).` };

  const { title, text } = htmlToText(new TextDecoder().decode(bytes));
  if (text.length < MIN_TEXT_CHARS) {
    return { ok: false, reason: "The page has almost no readable text for the AI (it may need a login, cookies or JavaScript)." };
  }
  if (/verify you are (a )?human|enable javascript and cookies|access denied|captcha/i.test(text.slice(0, 3000)) && text.length < 5000) {
    return { ok: false, reason: "The site shows a robot check instead of the guideline." };
  }
  // The model gets lean HTML (tables intact); the plain text above only decides readability.
  const lean = htmlForModel(new TextDecoder().decode(bytes));
  return { ok: true, kind: "text", title: title || new URL(finalUrl).hostname,
           text: (lean.length >= text.length ? lean : text).slice(0, MAX_TEXT_CHARS), finalUrl };
}
