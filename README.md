# AD Scout

**Does this movie or show have audio description — and where can I watch it with AD?**

AD Scout answers that question in one place. Search any movie or TV show and you get a single verdict screen:

- **Streaming services** that carry it with audio description, from the Audio Description Project (maintained by the American Council of the Blind)
- **Audio Vault** download links, per season for shows, when a described copy exists there
- **The best AD-tagged release** your own Stremio setup (AIOStreams) can find, when you connect one
- A **Popular with audio description** browse list — the current most-watched movies and shows that are confirmed to have AD, and where
- A **watchlist** that keeps an eye on titles for you, plus a **watched list** with a per-episode tracker for shows
- A **Best way to watch** ranking — tell AD Scout which streaming services you have, and title pages put yours first, ahead of free services, Audio Vault, and Stremio
- **Regional availability** — pick a region (US, UK, Japan, Germany, Canada, Australia) and see where a title can be watched there, from TMDB. Availability only: TMDB can't confirm audio description in a region, so the AD verdict itself always comes from the US listings
- **New-season alerts** for shows you are partway through, and a **Recently viewed** history that keeps the last 20 verdicts on the phone, readable even when your bridge is off

AD Scout was designed VoiceOver-first by a blind user, for blind users. Every screen is built to be read, not looked at.

## How it works

AD Scout is two pieces:

1. **The app** — a native iOS app (this repo, top level) and a web version that runs in any browser.
2. **A small bridge server you run yourself** — it does the looking-up (TMDB for titles and artwork data, the Audio Description Project for AD listings, Audio Vault for downloads) and answers the app. Your bridge, your keys, your data. Nothing is sent to the developer or anyone else.

You need a bridge because the AD sources don't offer an API the app can use directly. Running one is easier than it sounds — there are three ways, pick yours:

### Option A: Run the bridge on a computer you own (easiest setup)

For a Windows, Mac, or Linux machine (a Raspberry Pi works too). One setup script does nearly everything: it checks Docker, creates your settings, invents your bridge key, and starts the bridge.

Full guide: [bridge/README.md](bridge/README.md)

### Option B: Run the bridge free in the cloud (no computer needed)

A Cloudflare Workers version of the bridge lives in [bridge/cloud](bridge/cloud/README.md). Free tier, no credit card, and the whole setup can be done from a phone browser.

[Deploy to Cloudflare](https://deploy.workers.cloudflare.com/?url=https://github.com/ASticker4Trying/AD-Scout)

### Option C: Use a bridge someone you trust already runs

The app only needs a bridge address and its key. If a friend, a blindness organization, or a community group runs a bridge and shares its key with you, just enter both in the app's Settings — or open their web version and type the key once. You don't need to run anything.

## Getting the iOS app

The app is open source and builds with the GitHub Actions workflow in this repo:

1. Fork this repo (or clone it).
2. The workflow builds an unsigned IPA on every push.
3. Download the IPA from the workflow run's artifacts and install it with your usual sideloading tool (iloader, AltStore, SideStore, or a signing service).

Then open Settings in the app and enter your bridge address and key.

The web version needs no install at all: open your bridge's address in any browser and enter your key once. On Android, "Add to Home Screen" in Chrome makes it feel like an app.

## Screenshots

Screenshots live in the [screenshots](screenshots/) folder, each with a written description — this project describes its pictures.

- **Popular with audio description** — the browse list of movies and shows confirmed to have AD, with the services that carry them.
- **A title's verdict screen** — Ghosts (US): described on Paramount+, Pluto, and Prime Video, with all five seasons on Audio Vault.
- **The episode tracker** — the same title page, scrolled long: every season with its watched progress and controls for marking episodes as you go.

## Privacy

Your watchlist, your watched history, and your searches live on your own devices and your own bridge. The bridge talks only to TMDB, the Audio Description Project, and Audio Vault. There are no accounts, no analytics, and no tracking in the app, the web version, or the bridge.

## Data sources and thanks

- [TMDB](https://www.themoviedb.org) — titles, seasons, episodes, popularity. This product uses the TMDB API but is not endorsed or certified by TMDB.
- [The Audio Description Project](https://adp.acb.org) — the AD listings, an American Council of the Blind project.
- [Audio Vault](https://audiovault.net) — described downloads.
- Optional: your own [AIOStreams](https://github.com/Viren070/AIOStreams) instance, for the "best release in your Stremio" check.

## License

MIT — see [LICENSE](LICENSE). Use it, fork it, improve it, share it.

## Who made this

AD Scout was created by Kita, a blind iOS user who wanted one honest answer to "can I actually watch this, described?" — built together with Momo, his AI assistant. It was made for the blind community, and it is free forever.
