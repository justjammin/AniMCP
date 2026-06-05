// Rendered-.ics cache, keyed by feed id. Its own module so the feed store
// (feeds.ts) can evict on edit without importing the server entrypoint.
// This cache is the AniList rate-limit guard: clients poll on their own
// cadence, AniList is hit at most once per feedCacheTtlMs per feed.
export interface CachedIcs {
  body: string;
  etag: string;
  at: number; // epoch ms when rendered
}

const store = new Map<string, CachedIcs>();

export function getCachedIcs(id: string): CachedIcs | undefined {
  return store.get(id);
}

export function setCachedIcs(id: string, value: CachedIcs): void {
  store.set(id, value);
}

// Called when a feed's definition changes so the next poll re-renders instead
// of serving a stale body for up to the TTL.
export function evictCachedIcs(id: string): void {
  store.delete(id);
}
