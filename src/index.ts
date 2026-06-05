import express, { type Request, type Response } from "express";
import { StreamableHTTPServerTransport } from "@modelcontextprotocol/sdk/server/streamableHttp.js";
import { buildServer } from "./mcp.js";
import { getFeed, type Feed } from "./feeds.js";
import { airingSchedules, filterMedia, watchlistMediaIds } from "./anilist.js";
import { renderIcs } from "./ics.js";
import { getCachedIcs, setCachedIcs } from "./cache.js";
import { config } from "./config.js";

// Effective membership of a feed: explicit picks unioned with whatever its
// dynamic query resolves to (season/genre/format filter and/or a watchlist).
// Resolved fresh on each render so newly matching shows appear on their own.
async function resolveMediaIds(feed: Feed): Promise<number[]> {
  const ids = new Set(feed.mediaIds);
  const q = feed.query;
  if (q) {
    if (q.season || q.seasonYear || q.genre || q.format) {
      for (const m of await filterMedia({
        season: q.season,
        seasonYear: q.seasonYear,
        genre: q.genre,
        format: q.format,
      }))
        ids.add(m);
    }
    if (q.anilistUser) {
      for (const m of await watchlistMediaIds(q.anilistUser, q.watchStatuses)) ids.add(m);
    }
  }
  return [...ids];
}

const app = express();
app.use(express.json());

// --- MCP endpoint (stateless Streamable HTTP) ---
// Fresh transport + server per request avoids request-id collisions when
// running without sessions. Tools are plain request/response, so no sessions.
app.post("/mcp", async (req: Request, res: Response) => {
  const server = buildServer();
  const transport = new StreamableHTTPServerTransport({
    sessionIdGenerator: undefined,
    enableJsonResponse: true,
  });
  res.on("close", () => {
    transport.close();
    server.close();
  });
  await server.connect(transport);
  await transport.handleRequest(req, res, req.body);
});

// --- Calendar feed endpoint ---
// The rendered .ics lives in cache.ts (so the feed store can evict on edit).
// It is the rate-limit guard: clients poll on their own cadence, AniList is
// hit at most once per TTL per feed.
app.get("/feed/:id", async (req: Request, res: Response) => {
  const id = req.params.id.replace(/\.ics$/, "");
  const feed = await getFeed(id);
  if (!feed) {
    res.status(404).type("text/plain").send("feed not found");
    return;
  }

  const cached = getCachedIcs(id);
  const fresh = cached && Date.now() - cached.at < config.feedCacheTtlMs;

  let body: string;
  let etag: string;
  if (fresh && cached) {
    ({ body, etag } = cached);
  } else {
    try {
      const from = Math.floor(Date.now() / 1000);
      const to = from + config.defaultDaysAhead * 86400;
      const mediaIds = await resolveMediaIds(feed);
      const entries = mediaIds.length ? await airingSchedules(mediaIds, from, to) : [];
      body = renderIcs({ feedId: feed.id, name: feed.name }, entries);
      etag = `"${Buffer.byteLength(body)}-${entries.length}-${Math.floor(from / 3600)}"`;
      setCachedIcs(id, { body, etag, at: Date.now() });
    } catch (err) {
      // A dynamic feed resolves AniList on every render (bad username, AniList
      // blip). Never 500 a subscribed calendar: serve the last good body if we
      // have one, otherwise report upstream failure.
      if (cached) {
        ({ body, etag } = cached);
        console.error(`feed ${id} refresh failed, serving stale cache:`, err);
      } else {
        res.status(502).type("text/plain").send("upstream (AniList) error");
        return;
      }
    }
  }

  // Conditional GET: clients revalidate cheaply and we return 304 unchanged.
  if (req.headers["if-none-match"] === etag) {
    res.status(304).end();
    return;
  }

  res
    .status(200)
    .set("content-type", "text/calendar; charset=utf-8")
    .set("etag", etag)
    .set("cache-control", `public, max-age=${Math.floor(config.feedCacheTtlMs / 1000)}`)
    .set("content-disposition", `inline; filename="${id}.ics"`)
    .send(body);
});

app.get("/health", (_req: Request, res: Response) => {
  res.json({ ok: true });
});

app.listen(config.port, () => {
  console.log(`anime-cal-mcp on :${config.port}`);
  console.log(`  MCP    POST ${config.publicUrl}/mcp`);
  console.log(`  feeds  GET  ${config.publicUrl}/feed/:id.ics`);
});
