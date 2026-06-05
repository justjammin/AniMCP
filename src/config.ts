// All tunables live here. Override via env (.env.example documents them).
const port = Number(process.env.PORT ?? 1337);

export const config = {
  port,
  // Public base URL used to build subscription links. No trailing slash.
  publicUrl: (process.env.PUBLIC_URL ?? `http://localhost:${port}`).replace(/\/$/, ""),
  // How long a generated .ics is reused before regenerating from AniList.
  // Calendar clients poll on their own cadence; this is the real rate-limit guard.
  feedCacheTtlMs: Number(process.env.FEED_CACHE_TTL_MS ?? 12 * 60 * 60 * 1000),
  // Default look-ahead window for airing schedules, in days.
  defaultDaysAhead: Number(process.env.DEFAULT_DAYS_AHEAD ?? 60),
  // Minutes before airing to fire a calendar reminder (VALARM). 0 disables.
  reminderMinutes: Number(process.env.REMINDER_MINUTES ?? 10),
  // Where feed definitions are persisted (swap the store impl to move off disk).
  feedStorePath: process.env.FEED_STORE_PATH ?? "./feeds.json",
};
