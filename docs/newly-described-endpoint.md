# Bridge endpoint: GET /adscout/newly-described

Contract for the bridge half of AD Scout's "Newly described" feed
(app side shipped in AD Scout 1.6). The app is built against this
contract; until a bridge serves the endpoint, the app shows an
honest "not available yet" state.

## Request

```
GET /adscout/newly-described
Header: X-Bridge-Key: <bridge key>   (same auth as every /adscout/* route)
```

No query parameters.

## Response — 200

```json
{
  "movies": [
    { "tmdbId": 603, "title": "The Matrix", "year": 1999,
      "services": ["Prime Video", "Apple TV Store"] }
  ],
  "shows": [
    { "tmdbId": 126027, "title": "Ghosts", "year": 2021,
      "services": ["Paramount+"] }
  ]
}
```

The item shape is deliberately identical to `GET /adscout/popular`'s
items (`tmdbId`, `title`, `year`, `services[]`), so the app decodes
both endpoints with the same model. Which list an item arrives in
supplies its type — the payload carries no `type` field, again like
/popular.

Field rules:

- `tmdbId` — TMDB id, integer, required.
- `title` — display title, required.
- `year` — release/first-air year, integer or null.
- `services` — names of the services whose listing carries audio
  description for this title, per the Audio Description Project.
  May be empty only if the AD confirmation came from elsewhere;
  in practice every item should have at least one service.

## Semantics

- Content: movies and shows that **most recently gained audio
  description**, sourced from the Audio Description Project's
  recent additions (the ADP "recently added" listings / newest
  entries in the ADP master list).
- **ADP-confirmed only**: every item must have an ADP listing with
  at least one service. No TMDB-popularity filtering, no
  unconfirmed titles.
- Order: most recently added first, per list.
- Suggested caps: 25 movies and 25 shows (matching /popular).
- Matching titles to TMDB follows the same rules as the rest of
  the bridge: IMDb id first, then normalized title + type + year ±1.

## Caching

- The bridge caches the built lists for **24 hours** (same TTL as
  /adscout/popular), in memory plus the on-disk cache under the
  downloads directory (e.g. `.adscout/newly-cache.json`), so the
  lists survive bridge restarts.
- A cold build may be slow (ADP fetches); the app calls this
  endpoint on a patient session (90 s request / 120 s resource),
  same as /popular. Single-flight the build; a build that exceeds
  the soft budget may return the partial lists and finish in the
  background, like /popular.

## Errors

- **404** — the endpoint is not implemented. This is the signal
  the app keys on: it shows "Newly described isn't available from
  your bridge yet" rather than an empty list. A bridge that has
  not shipped this endpoint needs no code change — the route
  simply doesn't exist.
- Other failures (ADP unreachable, no cache): the bridge should
  serve the last good cache if it has one; with no cache it may
  answer 200 with both lists empty (the app treats an empty 200
  as "nothing newly described right now" and does not evict a
  previously cached non-empty list).
- Auth failures behave like every other /adscout/* route.

## App behavior (for reference)

- The app caches the last good response in its snapshot and opens
  on it, refreshing in the background.
- Segment switches and first-load arrivals announce counts to
  VoiceOver and land focus on the first row.
- Rows open the standard title detail screen.
