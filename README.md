<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/animcp-logo-dark.svg">
    <img alt="AniMCP" src="assets/animcp-logo-light.svg" width="440">
  </picture>
</p>

Turn AniList airing schedules into calendar feeds you can actually subscribe to. Ask Claude
what's airing this season, pick the shows you care about, and get a `webcal://` link that drops
each new episode onto your calendar as AniList schedules it. Subscribe once. It keeps itself
current.

One Express process serves both the MCP endpoint and the `.ics` feed.

## How it works

```
Calendar app  --poll-->  GET /feed/:id.ics  -->  feed store  -->  AniList (cached)  -->  .ics
Claude        --MCP -->  POST /mcp          -->  tools        -->  feed store / AniList
                         create_feed         -->  returns webcal://host/feed/{id}.ics
```

Adding a feed to your calendar never writes a file. It saves a feed definition (just which
shows) under a random id and hands back a `webcal://` URL. You subscribe one time, and your
calendar app polls it from then on.

## Setup

```bash
npm install
cp .env.example .env   # set PUBLIC_URL to your real origin when deploying
npm run dev            # or: npm run build && npm start
```

## Connect to Claude

Point a custom connector at the Streamable HTTP endpoint:

```
http://localhost:1337/mcp
```

Then ask Claude things like "what new anime aired this spring", "make me a calendar for One
Piece and Frieren", "build a feed of popular action TV anime this season", or "turn my AniList
watchlist (username X) into a calendar". The feed tools hand back a `webcal` URL.

### Register in your MCP clients automatically

Don't hand-edit config files. `npm run setup` scans for the MCP clients you have installed and
writes the AniMCP entry into each one with the right transport shape per client. It backs up
every file first and is safe to run twice.

```bash
npm run setup                          # interactive: pick from detected clients
npm run setup -- --no-interactive      # configure all detected clients
npm run setup -- --tool cursor         # one client only
npm run setup -- --dry-run             # show changes, write nothing
npm run setup -- --remove              # unregister
npm run setup -- --url https://host/mcp --name animcp-prod
```

Supported clients: Claude Code (`claude` CLI or `~/.claude.json`), Claude Desktop (HTTP through
an `mcp-remote` shim), Cursor, Windsurf, and VS Code. Restart the client after you register.

## Run it permanently (auto-start, survives reboot)

Want AniMCP always on? On macOS, `service.sh` installs a per-user LaunchAgent that starts it at
login, restarts it if it crashes (`KeepAlive`), and brings it back after a reboot. No sudo.

```bash
npm run service:install     # build if needed, write the LaunchAgent, start it
npm run service:status      # launchd state + /health probe
npm run service:logs        # tail the service log (./animcp.log)
npm run service:restart     # reload after a new build or .env change
npm run service:uninstall   # stop and remove it
```

Port and public URL come from `.env`, or pass `--port` / `--public-url`. The agent file lands
at `~/Library/LaunchAgents/com.animcp.server.plist`.

One thing to know: a LaunchAgent starts at login, not at boot. If you need a headless box to
serve before anyone logs in, drop the same plist in `/Library/LaunchDaemons` (root-owned,
`sudo launchctl load`). On Linux, use a `systemd --user` unit (`WantedBy=default.target` plus
`loginctl enable-linger`). On Windows, reach for NSSM or Task Scheduler. For an always-on remote
deploy, a container with `--restart=unless-stopped` (or any PaaS) is usually simpler than a
login-bound agent.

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

`create_feed` pins an explicit list of ids. `create_seasonal_feed` and `import_watchlist` work
differently: they store a query (a filter, or an AniList username) and re-resolve it against
AniList on every poll, so the feed's membership tracks new additions on its own. A feed can
carry both. Explicit ids get unioned with whatever the query resolves to. If a refresh fails (an
AniList blip or outage), the route serves the last good `.ics` instead of breaking a calendar
someone already subscribed to.

Two caps to keep in mind. A filtered feed pulls the top ~50 shows by popularity for that filter,
not literally every match. And a watchlist whose username is private, misspelled, or empty
resolves to zero shows: AniList returns no error in that case, so you get a valid-but-empty
calendar. `import_watchlist` reports the resolved show count the moment you create it, so a typo
is obvious right away.

### Event detail

Every episode event carries a `VALARM` reminder (`REMINDER_MINUTES` before air, default 10) and
a `CATEGORIES` tag with the show title (some clients color-code by it). It skips per-event
`COLOR` on purpose: RFC 7986 support is too thin to be worth it. Any AniList streaming links
(Crunchyroll, Netflix, and the rest) go in the description.

## Subscribe

Paste the `webcal` URL into Google Calendar ("Other calendars" > "From URL"), Apple Calendar
("File" > "New Calendar Subscription"), or any client. New episodes show up as AniList confirms
them.

## Design notes

- Caching is the rate-limit guard. The feed route serves a cached `.ics` and only regenerates
  every `FEED_CACHE_TTL_MS` (12h by default). `ETag` plus conditional GET means most client
  polls come back `304`.
- Stable event UIDs (`{mediaId}-{episode}@host`), so re-syncs update events instead of
  duplicating them.
- Stateless MCP. A fresh transport per request, no sessions. All persistence lives in the feed
  store, the only stateful piece.
- Feed ids are capabilities. Unguessable 12-char ids, no auth. Fine for public anime schedules.

## Known tradeoffs and upgrade paths

- Reschedules. Events use `SEQUENCE:0` and lean on a changing `DTSTART` to update, which works
  on Google and Apple in practice. For strict semantics, store the prior `airingAt` and bump
  `SEQUENCE` when it changes.
- Feed store. It's a JSON file. The four functions in `src/feeds.ts` are the seam: swap them for
  SQLite or KV without touching callers.
- Snapshot mode. Want a downloadable `.ics` instead of a live feed? The renderer in
  `src/ics.ts` already produces a complete file. Just return it from a tool.
