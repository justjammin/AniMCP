import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { z } from "zod";
import { config } from "./config.js";
import { searchAnime, seasonalAnime, airingSchedules, watchlistMediaIds } from "./anilist.js";
import { createFeed, listFeeds, updateFeed, deleteFeed } from "./feeds.js";

const SEASONS = ["WINTER", "SPRING", "SUMMER", "FALL"] as const;
const FORMATS = ["TV", "TV_SHORT", "MOVIE", "OVA", "ONA", "SPECIAL"] as const;
const LIST_STATUSES = ["CURRENT", "PLANNING", "COMPLETED", "REPEATING", "PAUSED", "DROPPED"] as const;

function feedUrls(id: string) {
  const httpUrl = `${config.publicUrl}/feed/${id}.ics`;
  // webcal:// makes calendar apps subscribe rather than download a snapshot.
  const webcal = httpUrl.replace(/^https?:/, "webcal:");
  return { httpUrl, webcal };
}

function json(data: unknown) {
  return { content: [{ type: "text" as const, text: JSON.stringify(data, null, 2) }] };
}

export function buildServer(): McpServer {
  const server = new McpServer({ name: "anime-cal-mcp", version: "1.0.0" });

  server.registerTool(
    "search_anime",
    {
      title: "Search anime",
      description: "Search AniList by title. Returns ids you can pass to a feed.",
      inputSchema: { query: z.string(), perPage: z.number().int().min(1).max(50).optional() },
    },
    async ({ query, perPage }) => json(await searchAnime(query, perPage ?? 10))
  );

  server.registerTool(
    "get_seasonal_anime",
    {
      title: "Get seasonal anime",
      description: "List new anime for a season and year, most popular first.",
      inputSchema: {
        season: z.enum(SEASONS),
        year: z.number().int(),
        perPage: z.number().int().min(1).max(50).optional(),
      },
    },
    async ({ season, year, perPage }) => json(await seasonalAnime(season, year, perPage ?? 25))
  );

  server.registerTool(
    "get_airing_schedule",
    {
      title: "Get airing schedule",
      description: "Upcoming episodes for the given anime ids within a look-ahead window (days).",
      inputSchema: {
        mediaIds: z.array(z.number().int()).min(1),
        daysAhead: z.number().int().min(1).max(365).optional(),
      },
    },
    async ({ mediaIds, daysAhead }) => {
      const from = Math.floor(Date.now() / 1000);
      const to = from + (daysAhead ?? config.defaultDaysAhead) * 86400;
      return json(await airingSchedules(mediaIds, from, to));
    }
  );

  server.registerTool(
    "create_feed",
    {
      title: "Create calendar feed",
      description:
        "Create a subscribable calendar feed for the given anime ids. Returns a webcal URL " +
        "to add to any calendar app; it auto-updates as new episodes get scheduled.",
      inputSchema: { name: z.string(), mediaIds: z.array(z.number().int()).min(1) },
    },
    async ({ name, mediaIds }) => {
      const feed = await createFeed(name, mediaIds);
      return json({ ...feed, ...feedUrls(feed.id) });
    }
  );

  server.registerTool(
    "create_seasonal_feed",
    {
      title: "Create seasonal/filtered feed",
      description:
        "Create a self-updating feed defined by a filter (season+year, genre, and/or format) " +
        "rather than a fixed list. The feed re-resolves against AniList on each poll, so newly " +
        "scheduled shows that match the filter join automatically. Returns a webcal URL.",
      inputSchema: {
        name: z.string(),
        season: z.enum(SEASONS).optional(),
        year: z.number().int().optional(),
        genre: z.string().optional(),
        format: z.enum(FORMATS).optional(),
      },
    },
    async ({ name, season, year, genre, format }) => {
      if (!season && year === undefined && !genre && !format) {
        return json({ error: "provide at least one filter: season, year, genre, or format" });
      }
      const feed = await createFeed(name, [], {
        season,
        seasonYear: year,
        genre,
        format,
      });
      return json({ ...feed, ...feedUrls(feed.id) });
    }
  );

  server.registerTool(
    "import_watchlist",
    {
      title: "Import AniList watchlist",
      description:
        "Create a self-updating feed from a public AniList user's anime list. Defaults to their " +
        "'Watching' (CURRENT) list. Re-syncs on each poll, so shows they add later appear " +
        "automatically. The user's list must be public. Returns a webcal URL.",
      inputSchema: {
        name: z.string(),
        username: z.string(),
        statuses: z.array(z.enum(LIST_STATUSES)).optional(),
      },
    },
    async ({ name, username, statuses }) => {
      // Resolve once now so the most likely failure — a bad username — surfaces
      // at create time instead of as a silently empty calendar. AniList signals
      // a missing user with a 404 (thrown by the client) and a private/empty
      // list with a null collection (resolves to []); handle both.
      let resolved: number[];
      try {
        resolved = await watchlistMediaIds(username, statuses);
      } catch (err) {
        const msg = err instanceof Error ? err.message : String(err);
        const notFound = /404|User not found/i.test(msg);
        return json({
          error: notFound
            ? `AniList user '${username}' not found — check the spelling. No feed was created.`
            : `Could not reach AniList for '${username}': ${msg}. No feed was created.`,
        });
      }
      const feed = await createFeed(name, [], {
        anilistUser: username,
        watchStatuses: statuses,
      });
      const result: Record<string, unknown> = {
        ...feed,
        ...feedUrls(feed.id),
        resolvedShows: resolved.length,
      };
      if (resolved.length === 0) {
        result.warning = `'${username}' resolved to 0 shows — the list may be private or empty. The feed was created and will pick up shows once the list has reachable entries.`;
      }
      return json(result);
    }
  );

  server.registerTool(
    "list_feeds",
    { title: "List feeds", description: "List all calendar feeds.", inputSchema: {} },
    async () => json((await listFeeds()).map((f) => ({ ...f, ...feedUrls(f.id) })))
  );

  server.registerTool(
    "update_feed",
    {
      title: "Update feed",
      description: "Add or remove anime ids on an existing feed.",
      inputSchema: {
        id: z.string(),
        add: z.array(z.number().int()).optional(),
        remove: z.array(z.number().int()).optional(),
      },
    },
    async ({ id, add, remove }) => {
      const feed = await updateFeed(id, add ?? [], remove ?? []);
      if (!feed) return json({ error: "feed not found", id });
      return json({ ...feed, ...feedUrls(feed.id) });
    }
  );

  server.registerTool(
    "delete_feed",
    {
      title: "Delete feed",
      description: "Delete a calendar feed by id.",
      inputSchema: { id: z.string() },
    },
    async ({ id }) => json({ deleted: await deleteFeed(id), id })
  );

  return server;
}
