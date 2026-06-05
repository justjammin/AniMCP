# anime-cal-mcp

An MCP server that turns AniList airing schedules into subscribable calendar feeds.
Query new seasonal anime through MCP tools, create a feed from the shows you care
about, and subscribe to it in any calendar app. The feed regenerates from AniList on
each poll, so newly scheduled episodes appear on their own.

One Express process serves both the MCP endpoint and the `.ics` feed.

## How it works

```
Calendar app  --poll-->  GET /feed/:id.ics  -->  feed store  -->  AniList (cached)  -->  .ics
Claude        --MCP -->  POST /mcp          -->  tools        -->  feed store / AniList
                         create_feed         -->  returns webcal://host/feed/{id}.ics
```

The "add to calendar" step does not write a file. It persists a feed definition
(which shows) under a random id and returns a `webcal://` URL. Subscribe once; the
calendar app polls from then on.

## Setup

```bash
npm install
cp .env.example .env   # set PUBLIC_URL to your real origin when deploying
npm run dev            # or: npm run build && npm start
```

## Connect to Claude

Add as a custom connector pointing at the Streamable HTTP endpoint:

```
http://localhost:1337/mcp
```

Then ask Claude things like "what new anime aired this spring", "make me a calendar for One
Piece and Frieren", "build a feed of popular action TV anime this season", or "turn my AniList
watchlist (username X) into a calendar". The feed tools return a `webcal` URL.

### Register in your MCP clients automatically

`npm run setup` scans for installed MCP clients and writes the AniMCP server entry into each
one's config, with the correct transport shape per client (backs up every file first,
idempotent):

```bash
npm run setup                          # interactive: pick from detected clients
npm run setup -- --no-interactive      # configure all detected clients
npm run setup -- --tool cursor         # one client only
npm run setup -- --dry-run             # show changes, write nothing
npm run setup -- --remove              # unregister
npm run setup -- --url https://host/mcp --name animcp-prod
```

Supported: Claude Code (`claude` CLI or `~/.claude.json`), Claude Desktop (HTTP via an
`mcp-remote` shim), Cursor, Windsurf, and VS Code. Restart the client after registering.

## Run it permanently (auto-start, survive reboot)

On macOS, `service.sh` installs a per-user **LaunchAgent** so AniMCP starts at login, restarts
if it crashes (`KeepAlive`), and comes back after a reboot — no sudo:

```bash
npm run service:install     # build if needed, write the LaunchAgent, start it
npm run service:status      # launchd state + /health probe
npm run service:logs        # tail the service log (./animcp.log)
npm run service:restart     # reload after a new build or .env change
npm run service:uninstall   # stop and remove it
```

Port and public URL come from `.env` (or `--port` / `--public-url`). The agent is written to
`~/Library/LaunchAgents/com.animcp.server.plist`.

A LaunchAgent starts at **login**. For a headless box that must serve *before* anyone logs in,
put the same plist in `/Library/LaunchDaemons` (root-owned, `sudo launchctl load`). On Linux,
use a `systemd --user` unit (`WantedBy=default.target` + `loginctl enable-linger`); on Windows,
NSSM or Task Scheduler. For a remote/always-on deploy, a container with
`--restart=unless-stopped` (or any PaaS) is usually simpler than a login-bound agent.

## Tools

- `search_anime(query, perPage?)` find shows and their ids
- `get_seasonal_anime(season, year, perPage?)` browse new additions
- `get_airing_schedule(mediaIds[], daysAhead?)` preview upcoming episodes
- `create_feed(name, mediaIds[])` returns the subscription URL
- `create_seasonal_feed(name, season?, year?, genre?, format?)` self-updating feed from a
  filter; newly scheduled shows that match join on their own
- `import_watchlist(name, username, statuses?)` self-updating feed from a public AniList
  user's list (defaults to their "Watching" list), re-synced on each poll
- `list_feeds()`, `update_feed(id, add?, remove?)`, `delete_feed(id)`

### Dynamic feeds

`create_feed` pins an explicit list of ids. `create_seasonal_feed` and `import_watchlist`
instead store a *query* (filter or AniList username) that is re-resolved against AniList on
every poll, so the feed's membership tracks new additions automatically. A feed can carry
both: explicit ids are unioned with whatever the query resolves to. If a refresh fails (an
AniList blip or outage), the route serves the last good `.ics` rather than breaking a
subscribed calendar.

Two caps to know about: a filtered feed pulls the **top ~50 shows by popularity** for the
filter (not literally every match), and a watchlist whose username is private, misspelled, or
empty resolves to **zero shows** — AniList returns no error in that case, so the feed is a
valid-but-empty calendar. `import_watchlist` reports the resolved show count at create time so
a typo'd username is obvious immediately.

### Event detail

Each episode event carries a `VALARM` reminder (`REMINDER_MINUTES` before air, default 10),
a `CATEGORIES` tag of the show title (some clients color-code by it; per-event `COLOR` is not
emitted — RFC 7986 support is too thin to be useful), and any AniList streaming links
(Crunchyroll, Netflix, …) in the description.

## Subscribe

Paste the `webcal` URL into Google Calendar ("Other calendars" > "From URL"),
Apple Calendar ("File" > "New Calendar Subscription"), or any client. New episodes
show up as AniList confirms them.

## Design notes

- **Caching is the rate-limit guard.** The feed route serves a cached `.ics` and
  only regenerates every `FEED_CACHE_TTL_MS` (default 12h). `ETag` plus conditional
  GET means most client polls return `304`.
- **Stable event UIDs** (`{mediaId}-{episode}@host`) so re-syncs update events
  instead of duplicating them.
- **Stateless MCP.** A fresh transport per request, no sessions. All persistence
  lives in the feed store, which is the only stateful component.
- **Feed ids are capabilities.** Unguessable 12-char ids, no auth. Fine for public
  anime schedules.

## Known tradeoffs and upgrade paths

- **Reschedules.** Events use `SEQUENCE:0` and rely on a changing `DTSTART` to
  update, which works on Google and Apple in practice. For strict semantics,
  persist the prior `airingAt` and bump `SEQUENCE` when it changes.
- **Feed store.** Backed by a JSON file. The four functions in `src/feeds.ts` are
  the seam: swap them for SQLite or KV without touching callers.
- **Snapshot mode.** If you ever want a downloadable `.ics` instead of a live feed,
  the renderer in `src/ics.ts` already produces a complete file; just return it
  from a tool.
