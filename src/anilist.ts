// Thin AniList GraphQL client. Two concerns only: fetch and shape.
const ANILIST_URL = "https://graphql.anilist.co";

export interface MediaSummary {
  id: number;
  title: string;
  format: string | null;
  status: string | null;
  episodes: number | null;
  season: string | null;
  seasonYear: number | null;
  nextEpisode: number | null;
  nextAiringAt: number | null;
  url: string;
}

export interface StreamingLink {
  site: string;
  url: string;
}

export interface AiringEntry {
  mediaId: number;
  title: string;
  episode: number;
  airingAt: number; // unix seconds, UTC
  durationMin: number; // average episode duration
  url: string;
  streams: StreamingLink[]; // streaming-platform links from AniList externalLinks
}

interface TitleNode {
  romaji?: string | null;
  english?: string | null;
}

async function gql<T>(query: string, variables: Record<string, unknown>): Promise<T> {
  const res = await fetch(ANILIST_URL, {
    method: "POST",
    headers: { "content-type": "application/json", accept: "application/json" },
    body: JSON.stringify({ query, variables }),
  });
  if (!res.ok) {
    throw new Error(`AniList ${res.status}: ${await res.text()}`);
  }
  const json = (await res.json()) as { data?: T; errors?: { message: string }[] };
  if (json.errors?.length) {
    throw new Error(`AniList GraphQL: ${json.errors.map((e) => e.message).join("; ")}`);
  }
  return json.data as T;
}

function pickTitle(t: TitleNode): string {
  return t.english ?? t.romaji ?? "Untitled";
}

const MEDIA_FIELDS = `
  id
  title { romaji english }
  format
  status
  episodes
  season
  seasonYear
  nextAiringEpisode { episode airingAt }
  siteUrl
`;

interface RawMedia {
  id: number;
  title: TitleNode;
  format: string | null;
  status: string | null;
  episodes: number | null;
  season: string | null;
  seasonYear: number | null;
  nextAiringEpisode: { episode: number; airingAt: number } | null;
  siteUrl: string;
}

function toSummary(m: RawMedia): MediaSummary {
  return {
    id: m.id,
    title: pickTitle(m.title),
    format: m.format,
    status: m.status,
    episodes: m.episodes,
    season: m.season,
    seasonYear: m.seasonYear,
    nextEpisode: m.nextAiringEpisode?.episode ?? null,
    nextAiringAt: m.nextAiringEpisode?.airingAt ?? null,
    url: m.siteUrl,
  };
}

export async function searchAnime(search: string, perPage = 10): Promise<MediaSummary[]> {
  const data = await gql<{ Page: { media: RawMedia[] } }>(
    `query ($search: String, $perPage: Int) {
       Page(page: 1, perPage: $perPage) {
         media(search: $search, type: ANIME, sort: SEARCH_MATCH) { ${MEDIA_FIELDS} }
       }
     }`,
    { search, perPage }
  );
  return data.Page.media.map(toSummary);
}

export async function seasonalAnime(
  season: string,
  seasonYear: number,
  perPage = 25
): Promise<MediaSummary[]> {
  const data = await gql<{ Page: { media: RawMedia[] } }>(
    `query ($season: MediaSeason, $seasonYear: Int, $perPage: Int) {
       Page(page: 1, perPage: $perPage) {
         media(season: $season, seasonYear: $seasonYear, type: ANIME, sort: POPULARITY_DESC) {
           ${MEDIA_FIELDS}
         }
       }
     }`,
    { season, seasonYear, perPage }
  );
  return data.Page.media.map(toSummary);
}

interface RawAiring {
  episode: number;
  airingAt: number;
  media: {
    id: number;
    title: TitleNode;
    duration: number | null;
    siteUrl: string;
    externalLinks: { site: string; url: string; type: string | null }[] | null;
  };
}

// Keep only watch links (drop INFO/SOCIAL like Wikipedia/Twitter) and cap the
// count so event descriptions stay readable.
function pickStreams(links: RawAiring["media"]["externalLinks"]): StreamingLink[] {
  if (!links) return [];
  return links
    .filter((l) => l.type === "STREAMING")
    .slice(0, 6)
    .map((l) => ({ site: l.site, url: l.url }));
}

// One paginated query covers every show in a feed via mediaId_in.
export async function airingSchedules(
  mediaIds: number[],
  fromUnix: number,
  toUnix: number
): Promise<AiringEntry[]> {
  if (mediaIds.length === 0) return [];
  const out: AiringEntry[] = [];
  let page = 1;
  for (;;) {
    const data = await gql<{
      Page: { pageInfo: { hasNextPage: boolean }; airingSchedules: RawAiring[] };
    }>(
      `query ($ids: [Int], $from: Int, $to: Int, $page: Int) {
         Page(page: $page, perPage: 50) {
           pageInfo { hasNextPage }
           airingSchedules(
             mediaId_in: $ids
             airingAt_greater: $from
             airingAt_lesser: $to
             sort: TIME
           ) {
             episode
             airingAt
             media {
               id
               title { romaji english }
               duration
               siteUrl
               externalLinks { site url type }
             }
           }
         }
       }`,
      { ids: mediaIds, from: fromUnix, to: toUnix, page }
    );
    for (const s of data.Page.airingSchedules) {
      out.push({
        mediaId: s.media.id,
        title: pickTitle(s.media.title),
        episode: s.episode,
        airingAt: s.airingAt,
        durationMin: s.media.duration ?? 24,
        url: s.media.siteUrl,
        streams: pickStreams(s.media.externalLinks),
      });
    }
    if (!data.Page.pageInfo.hasNextPage) break;
    page += 1;
    if (page > 20) break; // safety bound against runaway pagination
  }
  return out;
}

// A dynamic feed's membership: shows matching a season/genre/format filter.
// Re-resolved on each feed render, so newly added matching shows appear on
// their own. Only currently-airing/upcoming shows are useful for a calendar,
// but we let AniList sort by popularity and cap the count.
export interface MediaFilter {
  season?: string; // MediaSeason: WINTER|SPRING|SUMMER|FALL
  seasonYear?: number;
  genre?: string; // e.g. "Action"
  format?: string; // MediaFormat: TV|TV_SHORT|MOVIE|OVA|ONA|SPECIAL
}

export async function filterMedia(filter: MediaFilter, perPage = 50): Promise<number[]> {
  // Only include set filters as variables. AniList treats an explicit `null`
  // argument as a filter value (matches nothing), but ignores an *absent*
  // variable — so omitting unset keys is what makes a partial filter work.
  const variables: Record<string, unknown> = { perPage };
  if (filter.season) variables.season = filter.season;
  if (filter.seasonYear !== undefined) variables.seasonYear = filter.seasonYear;
  if (filter.genre) variables.genre = filter.genre;
  if (filter.format) variables.format = filter.format;

  const data = await gql<{ Page: { media: { id: number }[] } }>(
    `query ($season: MediaSeason, $seasonYear: Int, $genre: String, $format: MediaFormat, $perPage: Int) {
       Page(page: 1, perPage: $perPage) {
         media(
           season: $season
           seasonYear: $seasonYear
           genre: $genre
           format: $format
           type: ANIME
           sort: POPULARITY_DESC
         ) { id }
       }
     }`,
    variables
  );
  return data.Page.media.map((m) => m.id);
}

// A user's AniList anime list, by status. Default CURRENT ("Watching").
// Re-resolved per render so shows the user adds later sync into the feed.
interface RawListCollection {
  MediaListCollection: { lists: { entries: { media: { id: number } }[] }[] } | null;
}

export async function watchlistMediaIds(
  userName: string,
  statuses: string[] = ["CURRENT"]
): Promise<number[]> {
  const data = await gql<RawListCollection>(
    `query ($userName: String, $statuses: [MediaListStatus]) {
       MediaListCollection(userName: $userName, type: ANIME, status_in: $statuses) {
         lists { entries { media { id } } }
       }
     }`,
    { userName, statuses }
  );
  const coll = data.MediaListCollection;
  if (!coll) return [];
  const ids = coll.lists.flatMap((l) => l.entries.map((e) => e.media.id));
  return [...new Set(ids)];
}
