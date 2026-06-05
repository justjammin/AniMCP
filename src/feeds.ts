import { promises as fs } from "node:fs";
import { randomBytes } from "node:crypto";
import { config } from "./config.js";
import { evictCachedIcs } from "./cache.js";

// A dynamic membership rule, resolved against AniList on each feed render.
// Combined with the feed's explicit mediaIds as a UNION, so a feed can mix
// hand-picked shows with a season filter and/or a watchlist sync.
export interface FeedQuery {
  season?: string; // WINTER|SPRING|SUMMER|FALL
  seasonYear?: number;
  genre?: string;
  format?: string; // TV|TV_SHORT|MOVIE|OVA|ONA|SPECIAL
  anilistUser?: string; // sync this user's list
  watchStatuses?: string[]; // default ["CURRENT"] when anilistUser is set
}

export interface Feed {
  id: string;
  name: string;
  mediaIds: number[];
  query?: FeedQuery;
  createdAt: string;
}

// JSON-file store behind a few functions. Feeds outlive any MCP session, so
// this is the only stateful part of the system. Swap the body of these four
// async functions for SQLite/Redis without touching callers.
let cache: Record<string, Feed> | null = null;

async function load(): Promise<Record<string, Feed>> {
  if (cache) return cache;
  let loaded: Record<string, Feed>;
  try {
    loaded = JSON.parse(await fs.readFile(config.feedStorePath, "utf8")) as Record<string, Feed>;
  } catch {
    loaded = {};
  }
  cache = loaded;
  return loaded;
}

async function persist(): Promise<void> {
  await fs.writeFile(config.feedStorePath, JSON.stringify(cache ?? {}, null, 2));
}

function shortId(): string {
  return randomBytes(9).toString("base64url"); // 12 url-safe chars, unguessable
}

function dedupe(ids: number[]): number[] {
  return [...new Set(ids)];
}

export async function createFeed(
  name: string,
  mediaIds: number[],
  query?: FeedQuery
): Promise<Feed> {
  const feeds = await load();
  const feed: Feed = {
    id: shortId(),
    name,
    mediaIds: dedupe(mediaIds),
    ...(query ? { query } : {}),
    createdAt: new Date().toISOString(),
  };
  feeds[feed.id] = feed;
  await persist();
  return feed;
}

export async function getFeed(id: string): Promise<Feed | null> {
  const feeds = await load();
  return feeds[id] ?? null;
}

export async function listFeeds(): Promise<Feed[]> {
  return Object.values(await load());
}

export async function updateFeed(
  id: string,
  add: number[],
  remove: number[]
): Promise<Feed | null> {
  const feeds = await load();
  const feed = feeds[id];
  if (!feed) return null;
  const set = new Set(feed.mediaIds);
  for (const m of add) set.add(m);
  for (const m of remove) set.delete(m);
  feed.mediaIds = [...set];
  await persist();
  evictCachedIcs(id); // edited definition: force a re-render on next poll
  return feed;
}

export async function deleteFeed(id: string): Promise<boolean> {
  const feeds = await load();
  if (!feeds[id]) return false;
  delete feeds[id];
  await persist();
  evictCachedIcs(id);
  return true;
}
