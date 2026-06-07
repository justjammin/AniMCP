import type { AiringEntry } from "./anilist.js";
import { config } from "./config.js";

// Fold content lines to <=75 octets per RFC 5545 (CRLF + leading space).
// Char-based split is fine for the short titles we emit.
function fold(line: string): string {
  if (Buffer.byteLength(line, "utf8") <= 75) return line;
  const chunks: string[] = [];
  for (let i = 0; i < line.length; i += 73) chunks.push(line.slice(i, i + 73));
  return chunks.join("\r\n ");
}

// Escape TEXT values: backslash, semicolon, comma, newline.
function esc(text: string): string {
  return text
    .replace(/\\/g, "\\\\")
    .replace(/;/g, "\\;")
    .replace(/,/g, "\\,")
    .replace(/\r?\n/g, "\\n");
}

// unix seconds -> YYYYMMDDTHHMMSSZ (UTC). Clients localize on display.
function stamp(unixSeconds: number): string {
  return new Date(unixSeconds * 1000)
    .toISOString()
    .replace(/[-:]/g, "")
    .replace(/\.\d{3}Z$/, "Z");
}

export interface CalendarMeta {
  feedId: string;
  name: string;
}

export function renderIcs(meta: CalendarMeta, entries: AiringEntry[]): string {
  const dtstamp = stamp(Math.floor(Date.now() / 1000));
  const host = new URL(config.publicUrl).host;
  const lines: string[] = [
    "BEGIN:VCALENDAR",
    "VERSION:2.0",
    "PRODID:-//anime-cal-mcp//AniList Airing//EN",
    "CALSCALE:GREGORIAN",
    "METHOD:PUBLISH",
    `X-WR-CALNAME:${esc(meta.name)}`,
    "X-WR-TIMEZONE:UTC",
    // Hint to clients on how often to re-poll.
    "REFRESH-INTERVAL;VALUE=DURATION:PT12H",
    "X-PUBLISHED-TTL:PT12H",
  ];

  for (const e of entries) {
    const end = e.airingAt + e.durationMin * 60;
    // Streaming links go in the body so the user can jump straight to a player.
    const streamLines = e.streams.map((s) => `${s.site}: ${s.url}`);
    const description = [`Episode ${e.episode} airs.`, e.url, ...streamLines].join("\n");
    lines.push(
      "BEGIN:VEVENT",
      // Stable UID keyed on show+episode so re-syncs update, never duplicate.
      `UID:${e.mediaId}-${e.episode}@${host}`,
      `DTSTAMP:${dtstamp}`,
      `DTSTART:${stamp(e.airingAt)}`,
      `DTEND:${stamp(end)}`,
      `SUMMARY:${esc(`${e.title} E${e.episode}`)}`,
      `DESCRIPTION:${esc(description)}`,
      `URL:${esc(e.url)}`,
      // Per-show grouping; some clients color-code events by category.
      `CATEGORIES:${esc(e.title)}`,
      "STATUS:CONFIRMED",
      // SEQUENCE:0 + changing DTSTART updates events in practice on Google/Apple.
      // For strict reschedule semantics, persist prior airingAt and bump this.
      "SEQUENCE:0"
    );
    if (config.reminderMinutes > 0) {
      lines.push(
        "BEGIN:VALARM",
        "ACTION:DISPLAY",
        `DESCRIPTION:${esc(`${e.title} E${e.episode} airs soon`)}`,
        `TRIGGER:-PT${config.reminderMinutes}M`,
        "END:VALARM"
      );
    }
    lines.push("END:VEVENT");
  }

  lines.push("END:VCALENDAR");
  return lines.map(fold).join("\r\n") + "\r\n";
}
