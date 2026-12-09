// AD Scout bridge: the data service behind the AD Scout app.
// Answers, for any movie or show: does it have audio description,
// where, and what's the best way to watch it?
// - TMDB: title identity, search, episode lists, popularity.
// - Audio Description Project (acb.org/adp): which services carry AD.
// - Audio Vault (audiovault.net): downloadable described versions.
// - Optional AIOStreams: best AD-tagged stream in your own Stremio
//   setup (only when AIOSTREAMS_UUID + AIOSTREAMS_TOKEN are set).
// Zero dependencies (node:http only). Config is all environment:
//   PORT              listen port (default 5032)
//   BRIDGE_KEY        required: the key the app must send
//   TMDB_KEY          required: your free TMDB API key (v3 or v4)
//   AIOSTREAMS_UUID   optional: your AIOStreams config UUID
//   AIOSTREAMS_TOKEN  optional: your AIOStreams manifest token
//   AIOSTREAMS_BASE   optional: where AIOStreams lives
//                     (default https://localhost:3000)
// Every source degrades to status "unavailable" on any failure —
// never a fabricated answer.
const http = require('node:http');
const fs = require('node:fs');
const path = require('node:path');

const PORT = process.env.PORT || 5032;
const BRIDGE_KEY = process.env.BRIDGE_KEY || '';
const DATA_DIR = path.join(__dirname, 'data');

if (!BRIDGE_KEY) {
  console.error('ERROR: BRIDGE_KEY is not set. Set it in your .env file (any long random password) and start again.');
  process.exit(1);
}
if (!process.env.TMDB_KEY) {
  console.error('ERROR: TMDB_KEY is not set. Get a free key at https://www.themoviedb.org/settings/api, put it in your .env file, and start again.');
  process.exit(1);
}

function sendJson(res, status, obj) {
  const body = JSON.stringify(obj);
  res.writeHead(status, { 'Content-Type': 'application/json', 'Content-Length': Buffer.byteLength(body) });
  res.end(body);
}

// ---------- TMDB ----------
let tmdbKeyCache; // undefined = not loaded yet, null = unavailable
function tmdbKey() {
  if (tmdbKeyCache !== undefined) return tmdbKeyCache;
  const raw = (process.env.TMDB_KEY || '').trim();
  const hex = (raw.match(/\b[0-9a-f]{32}\b/i) || [])[0];
  const jwt = (raw.match(/eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+/) || [])[0];
  tmdbKeyCache = hex ? { v3: hex } : jwt ? { v4: jwt } : null;
  return tmdbKeyCache;
}
async function tmdbFetch(pathQ, params) {
  const k = tmdbKey();
  if (!k) throw new Error('TMDB key not configured');
  const u = new URL('https://api.themoviedb.org/3' + pathQ);
  for (const [a, b] of Object.entries(params || {})) u.searchParams.set(a, b);
  const headers = {};
  if (k.v3) u.searchParams.set('api_key', k.v3); else headers.Authorization = 'Bearer ' + k.v4;
  const r = await fetch(u, { headers, signal: AbortSignal.timeout(15000) });
  if (!r.ok) throw new Error('TMDB returned ' + r.status);
  return r.json();
}

// ---------- AIOStreams (optional) ----------
const AIOSTREAMS_BASE = (process.env.AIOSTREAMS_BASE || 'https://localhost:3000').replace(/\/$/, '');
function aioCreds() {
  const uuid = (process.env.AIOSTREAMS_UUID || '').trim();
  const token = (process.env.AIOSTREAMS_TOKEN || '').trim();
  return uuid && token ? { uuid, token } : null;
}

// ---------- shared helpers ----------
const SCOUT_UA = { 'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0 Safari/537.36' };
function decodeEntities(s) {
  return String(s || '')
    .replace(/&#0?39;|&apos;/g, "'").replace(/&quot;/g, '"').replace(/&amp;/g, '&')
    .replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&#(\d+);/g, (_, n) => String.fromCharCode(+n));
}
function stripTags(s) { return decodeEntities(String(s || '').replace(/<[^>]*>/g, ' ')).replace(/\s+/g, ' ').trim(); }
function normTitle(s) {
  return decodeEntities(String(s || '')).toLowerCase()
    .replace(/&/g, ' and ')
    .replace(/[^a-z0-9]+/g, ' ')
    .replace(/\s+/g, ' ').trim();
}
async function fetchText(url, ms) {
  const r = await fetch(url, { headers: SCOUT_UA, signal: AbortSignal.timeout(ms || 25000) });
  if (!r.ok) throw new Error('HTTP ' + r.status + ' for ' + new URL(url).hostname);
  return r.text();
}

// ---------- ADP ----------
// Per-title lookups against the Audio Description Project
// directory search, parsed and cached (memory + JSON file) for
// ~24 h. Matching is by IMDb id first, then normalized title +
// type + year.
const ADP_CACHE_FILE = path.join(DATA_DIR, 'adp-cache.json');
const ADP_TTL_MS = 24 * 3600e3;
let adpCache = null;
async function loadAdpCache() {
  if (adpCache) return adpCache;
  try {
    const parsed = JSON.parse(await fs.promises.readFile(ADP_CACHE_FILE, 'utf8'));
    adpCache = parsed && parsed.entries ? parsed : { entries: {} };
  } catch { adpCache = { entries: {} }; }
  return adpCache;
}
async function saveAdpCache() {
  try {
    await fs.promises.mkdir(DATA_DIR, { recursive: true });
    await fs.promises.writeFile(ADP_CACHE_FILE, JSON.stringify(adpCache));
  } catch { /* cache is best-effort */ }
}
function parseAdpPage(html) {
  const blocks = String(html).split('<h3>Title ');
  const out = [];
  for (let i = 1; i < blocks.length; i++) {
    const b = blocks[i];
    const title = stripTags(b.slice(0, b.indexOf('</h3>'))).replace(/\s+More Info$/i, '').trim();
    if (!title) continue;
    const yearM = /views-field-field-release-year[\s\S]*?field-content[^>]*>\s*(\d{4})/.exec(b);
    const typeM = /views-field-type[\s\S]*?field-content[^>]*>\s*(Movie|Series)/.exec(b);
    const imdbM = /imdb\.com\/title\/(tt\d+)/.exec(b);
    let providers = [];
    const nIdx = b.indexOf('views-field-nothing');
    if (nIdx >= 0) {
      let seg = b.slice(nIdx, nIdx + 4000);
      const imdbIdx = seg.indexOf('views-field-field-imdb-reference');
      if (imdbIdx >= 0) seg = seg.slice(0, imdbIdx);
      providers = [...seg.matchAll(/<a\s[^>]*>([\s\S]*?)<\/a>/g)]
        .map((m) => stripTags(m[1]).replace(/\s*\d+$/, '').trim())
        .filter((t) => t && !/more info/i.test(t) && !/^imdb$/i.test(t));
      providers = [...new Set(providers)];
    }
    out.push({ title, year: yearM ? +yearM[1] : null, type: typeM ? typeM[1] : null, providers, imdbId: imdbM ? imdbM[1] : null });
  }
  return out;
}
async function adpLookup({ title, originalTitle, type, year, imdbId }) {
  const cache = await loadAdpCache();
  const key = imdbId || (normTitle(title) + '|' + type + '|' + (year || ''));
  const hit = cache.entries[key];
  if (hit && Date.now() - hit.at < ADP_TTL_MS) return hit.result;
  const queries = [...new Set([title, originalTitle, String(title || '').split(':')[0].trim()].filter(Boolean))];
  let fetchedOk = false;
  let result = { status: 'none', services: [] };
  outer:
  for (const q of queries) {
    for (let page = 0; page < 3; page++) {
      let html;
      try {
        html = await fetchText('https://adp.acb.org/adp-search?title=' + encodeURIComponent(q) +
          '&type_1=All&language_filter=All' + (page ? '&page=' + page : ''), 25000);
        fetchedOk = true;
      } catch { break; }
      const blocks = parseAdpPage(html);
      for (const b of blocks) {
        const imdbHit = imdbId && b.imdbId === imdbId;
        const titleHit = !imdbHit &&
          (normTitle(b.title) === normTitle(title) || (originalTitle && normTitle(b.title) === normTitle(originalTitle))) &&
          (!b.type || (type === 'tv' ? b.type === 'Series' : b.type === 'Movie')) &&
          (!year || !b.year || Math.abs(year - b.year) <= 1);
        if (imdbHit || titleHit) { result = { status: 'found', services: b.providers }; break outer; }
      }
      if (!/adp-search[^"]*page=\d+/.test(html) && !html.includes('pager')) break;
    }
  }
  if (!fetchedOk) return { status: 'unavailable', services: [] };
  if (result.status === 'found' || fetchedOk) {
    cache.entries[key] = { at: Date.now(), result };
    saveAdpCache();
  }
  return result;
}

// ---------- Audio Vault ----------
// The site's own search (per movie/show listing); rows are one
// downloadable version each. Cached ~1 h in memory.
const VAULT_TTL_MS = 3600e3;
const vaultCache = new Map();
function parseVaultRows(html) {
  const out = [];
  const re = /<tr>\s*<td>\s*(\d+)\s*<\/td>\s*<td>([\s\S]*?)<\/td>\s*<td>[\s\S]*?href="(https:\/\/audiovault\.net\/download\/\d+)"/g;
  let m;
  while ((m = re.exec(html))) out.push({ id: m[1], name: stripTags(m[2]), url: m[3] });
  return out;
}
function splitVaultName(name) {
  const tags = [...String(name).matchAll(/\[([^\]]+)\]/g)].map((x) => x[1].trim());
  const seasonM = /Season\s+(\d+)/i.exec(name);
  const yearM = /\((\d{4})\)/.exec(name);
  const clean = String(name)
    .replace(/\s*\[[^\]]*\]/g, '')
    .replace(/\s*\(\d{4}\)/g, '')
    .replace(/\s+-\s+Season\s+\d+.*$/i, '')
    .replace(/\s+/g, ' ').trim();
  return { clean, year: yearM ? +yearM[1] : null, tags, season: seasonM ? +seasonM[1] : null };
}
async function vaultLookup({ title, type, year }) {
  const key = normTitle(title) + '|' + type + '|' + (year || '');
  const hit = vaultCache.get(key);
  if (hit && Date.now() - hit.at < VAULT_TTL_MS) return hit.result;
  const kinds = type === 'tv' ? ['shows', 'movies'] : ['movies', 'shows'];
  let fetchedOk = false;
  let versions = [];
  for (const kind of kinds) {
    let rows;
    try {
      rows = parseVaultRows(await fetchText('https://audiovault.net/' + kind + '?search=' + encodeURIComponent(title), 25000));
      fetchedOk = true;
    } catch { continue; }
    const matched = rows
      .map((r) => ({ ...r, ...splitVaultName(r.name) }))
      .filter((r) => normTitle(r.clean) === normTitle(title));
    let picked = [];
    if (type === 'movie') {
      picked = matched.filter((r) => !year || !r.year || Math.abs(year - r.year) <= 1);
    } else {
      const s1Years = [...new Set(matched.filter((r) => r.season === 1 && r.year).map((r) => r.year))];
      let start = null;
      if (year) start = s1Years.find((y) => Math.abs(y - year) <= 1) ?? null;
      if (start === null && s1Years.length === 1) start = s1Years[0];
      if (start !== null) {
        picked = matched.filter((r) => {
          if (r.season && r.year) return Math.abs(r.year - (start + r.season - 1)) <= 1;
          if (r.year) return r.year >= start - 1;
          return true;
        });
      } else if (!s1Years.length) {
        picked = matched.filter((r) => !year || !r.year || Math.abs(year - r.year) <= 1);
      }
    }
    if (picked.length) {
      const seen = new Set();
      versions = picked
        .sort((a, b) => (a.season || 0) - (b.season || 0))
        .filter((r) => (seen.has(r.url) ? false : (seen.add(r.url), true)))
        .map((r) => ({
          label: r.season
            ? 'Season ' + r.season + (r.year ? ' (' + r.year + ')' : '') + (r.tags.length ? ' [' + r.tags.join(', ') + ']' : '')
            : (r.tags.length ? r.tags.join(', ') : 'Standard'),
          url: r.url,
        }));
      break;
    }
  }
  const result = versions.length ? { status: 'found', versions }
    : fetchedOk ? { status: 'none', versions: [] }
    : { status: 'unavailable', versions: [] };
  if (result.status !== 'unavailable') vaultCache.set(key, { at: Date.now(), result });
  return result;
}

// ---------- Stremio/AIOStreams (optional) ----------
// Scans your AIOStreams stream results for AD signals. A
// formatter that labels rule-matched streams "(AD: ...)" is the
// strongest signal; raw release-name patterns also count.
// Prefer TorBox-cached and 1080p among matches. Without
// AIOSTREAMS_UUID + AIOSTREAMS_TOKEN this returns "unavailable"
// and everything else still works.
function adStreamScore(s) {
  const text = ((s && s.name) || '') + ' ' + ((s && s.title) || '');
  let base = 0;
  if (/audio description/i.test(text) || /audio-described/i.test(text)) base = 10;
  else if (/\(AD[:)]/i.test(text) || /\[AD\]/i.test(text) || /\bAD:\s/i.test(text)) base = 10;
  else if (/descriptive/i.test(text) || /\bDVS\b/.test(text)) base = 8;
  if (!base) return 0;
  let score = base;
  if (/\(AD:/i.test(text)) score += 5;
  if (/⚡|\[TB|torbox/i.test(text)) score += 4;
  if (/1080p/i.test(text)) score += 3;
  else if (/720p/i.test(text)) score += 1;
  return score;
}
async function stremioLookup(imdbId, type) {
  const unavailable = { status: 'unavailable', bestName: null };
  if (!imdbId) return unavailable;
  const creds = aioCreds();
  if (!creds) return unavailable;
  const kind = type === 'tv' ? 'series' : 'movie';
  const ids = type === 'tv' ? [imdbId, imdbId + ':1:1'] : [imdbId];
  let sawStreams = false;
  for (const id of ids) {
    let j;
    try {
      const r = await fetch(`${AIOSTREAMS_BASE}/stremio/${creds.uuid}/${creds.token}/stream/${kind}/${id}.json`,
        { signal: AbortSignal.timeout(25000) });
      if (!r.ok) continue;
      j = await r.json();
    } catch { continue; }
    const streams = (j && j.streams) || [];
    if (!streams.length) continue;
    sawStreams = true;
    const scored = streams.map((s) => ({ s, score: adStreamScore(s) })).filter((x) => x.score > 0);
    if (!scored.length) return { status: 'none', bestName: null };
    scored.sort((a, b) => b.score - a.score);
    const top = scored[0].s;
    const bestName = String(top.name || String(top.title || '').split('\n')[0] || '').trim() || null;
    return { status: 'found', bestName };
  }
  return sawStreams ? { status: 'none', bestName: null } : unavailable;
}

// ---------- routes' core logic ----------
async function adscoutSearch(q) {
  const j = await tmdbFetch('/search/multi', { query: q });
  return (j.results || [])
    .filter((r) => r.media_type === 'movie' || r.media_type === 'tv')
    .slice(0, 15)
    .map((r) => {
      const date = r.release_date || r.first_air_date || '';
      return {
        tmdbId: r.id, type: r.media_type,
        title: r.title || r.name || '',
        year: /^\d{4}/.test(date) ? +date.slice(0, 4) : null,
        overview: r.overview || '',
      };
    });
}
async function adscoutTitle(tmdbId, type, region) {
  const reg = region || 'US';
  const d = await tmdbFetch('/' + type + '/' + tmdbId, { append_to_response: 'external_ids' });
  const date = d.release_date || d.first_air_date || '';
  const title = d.title || d.name || '';
  const year = /^\d{4}/.test(date) ? +date.slice(0, 4) : null;
  const imdbId = (d.external_ids && d.external_ids.imdb_id) || d.imdb_id || null;
  const seasons = type === 'tv' ? (typeof d.number_of_seasons === 'number' ? d.number_of_seasons : null) : null;
  const wrap = (p, fallback) => p.catch(() => fallback);
  const [adp, vault, stremio, providers] = await Promise.all([
    wrap(adpLookup({ title, originalTitle: d.original_title || d.original_name || '', type, year, imdbId }), { status: 'unavailable', services: [] }),
    wrap(vaultLookup({ title, type, year }), { status: 'unavailable', versions: [] }),
    wrap(stremioLookup(imdbId, type), { status: 'unavailable', bestName: null }),
    wrap(adscoutProviders(tmdbId, type, reg), { region: reg, status: 'unavailable', flatrate: [], ads: [], rent: [], buy: [] }),
  ]);
  return {
    tmdbId, type, title, year, imdbId, seasons,
    overview: d.overview || '',
    showStatus: type === 'tv' ? (d.status || null) : null,
    adp, vault, stremio, providers,
  };
}

// --- Regional watch providers (TMDB /{type}/{id}/watch/providers):
// where a title can be streamed, rented, or bought in one
// country. Availability only — TMDB does not say whether the
// audio-described track is offered there; the ADP verdict
// stays the AD verdict. Cached in memory ~24 h per
// title+type+region, like the season lists.
const providersCache = new Map();
const PROVIDERS_TTL_MS = 24 * 3600e3;
function providerNames(list) {
  const seen = new Set();
  const names = [];
  for (const p of list || []) {
    const name = String((p && p.provider_name) || '').trim();
    if (name && !seen.has(name)) { seen.add(name); names.push(name); }
  }
  return names;
}
async function adscoutProviders(tmdbId, type, region) {
  const key = tmdbId + '|' + type + '|' + region;
  const hit = providersCache.get(key);
  if (hit && Date.now() - hit.at < PROVIDERS_TTL_MS) return hit.result;
  const j = await tmdbFetch('/' + type + '/' + tmdbId + '/watch/providers', {});
  const entry = (j.results || {})[region];
  let result;
  if (!entry) {
    result = { region, status: 'none', flatrate: [], ads: [], rent: [], buy: [] };
  } else {
    result = {
      region, status: 'found',
      flatrate: providerNames(entry.flatrate),
      ads: providerNames(entry.ads),
      rent: providerNames(entry.rent),
      buy: providerNames(entry.buy),
    };
    if (!result.flatrate.length && !result.ads.length && !result.rent.length && !result.buy.length) {
      result.status = 'none';
    }
  }
  providersCache.set(key, { at: Date.now(), result });
  return result;
}

// Season episode lists (TMDB /tv/{id}/season/{n}); episode lists
// are static, so they are cached in memory for ~24 h. Season 0
// (specials) works like any other season number.
const seasonCache = new Map();
const SEASON_TTL_MS = 24 * 3600e3;
async function adscoutSeason(tmdbId, season) {
  const key = tmdbId + '|' + season;
  const hit = seasonCache.get(key);
  if (hit && Date.now() - hit.at < SEASON_TTL_MS) return hit.result;
  const d = await tmdbFetch('/tv/' + tmdbId + '/season/' + season, {});
  const episodes = (d.episodes || [])
    .map((e) => ({
      episode: e.episode_number,
      name: e.name || '',
      airDate: e.air_date || null,
      runtime: typeof e.runtime === 'number' ? e.runtime : null,
    }))
    .sort((a, b) => a.episode - b.episode);
  const result = { tmdbId, season, episodes };
  seasonCache.set(key, { at: Date.now(), result });
  return result;
}

// Popular with AD: TMDB's popular movies and shows (pages 1-2
// each, TMDB's order), filtered through the same ADP matcher the
// title route uses. The finished lists are cached on disk for
// 24 h. A cold build can run long (dozens of ADP lookups), so a
// caller waits at most ~60 s and then gets the partial lists
// while the build finishes in the background for next time.
// Single-flight: concurrent callers share one build.
const POPULAR_CACHE_FILE = path.join(DATA_DIR, 'popular-cache.json');
const POPULAR_TTL_MS = 24 * 3600e3;
const POPULAR_CAP = 25;
const POPULAR_SOFT_BUDGET_MS = 60e3;

let popularMem = null;   // { at, movies, shows }
let popularBuild = null; // in-flight build promise, with .state

async function loadPopularCache() {
  if (popularMem) return popularMem;
  try {
    const parsed = JSON.parse(await fs.promises.readFile(POPULAR_CACHE_FILE, 'utf8'));
    if (parsed && parsed.at && Array.isArray(parsed.movies) && Array.isArray(parsed.shows)) {
      popularMem = { at: parsed.at, movies: parsed.movies, shows: parsed.shows };
    }
  } catch { /* no cache yet */ }
  return popularMem;
}
async function savePopularCache(data) {
  popularMem = data;
  try {
    await fs.promises.mkdir(DATA_DIR, { recursive: true });
    await fs.promises.writeFile(POPULAR_CACHE_FILE, JSON.stringify(data));
  } catch { /* cache is best-effort */ }
}
async function tmdbPopularCandidates(type) {
  const out = [];
  for (const page of [1, 2]) {
    const j = await tmdbFetch('/' + type + '/popular', { page: String(page) });
    for (const r of j.results || []) out.push(r);
  }
  return out;
}
async function buildPopular(progress) {
  const buildType = async (type) => {
    let candidates;
    try { candidates = await tmdbPopularCandidates(type); }
    catch { return null; } // TMDB unreachable for this type
    const kept = [];
    for (const r of candidates) {
      if (kept.length >= POPULAR_CAP) break;
      const date = r.release_date || r.first_air_date || '';
      const title = r.title || r.name || '';
      const year = /^\d{4}/.test(date) ? +date.slice(0, 4) : null;
      let imdbId = null;
      try {
        const ids = await tmdbFetch('/' + type + '/' + r.id + '/external_ids', {});
        imdbId = ids && ids.imdb_id ? ids.imdb_id : null;
      } catch { /* matcher falls back to title + year */ }
      let adp;
      try {
        adp = await adpLookup({ title, originalTitle: r.original_title || r.original_name || '', type, year, imdbId });
      } catch { continue; }
      if (adp.status === 'found' && adp.services && adp.services.length) {
        kept.push({ tmdbId: r.id, title, year, services: adp.services });
        if (type === 'movie') progress.movies = kept.slice();
        else progress.shows = kept.slice();
      }
    }
    return kept;
  };
  const [movies, shows] = await Promise.all([buildType('movie'), buildType('tv')]);
  // Cache only a complete build; a type TMDB couldn't serve is
  // retried on the next call instead of freezing an empty list.
  if (movies === null || shows === null) return null;
  const data = { at: Date.now(), movies, shows };
  await savePopularCache(data);
  return data;
}
async function adscoutPopular() {
  const cached = await loadPopularCache();
  if (cached && Date.now() - cached.at < POPULAR_TTL_MS) {
    return { movies: cached.movies, shows: cached.shows };
  }
  if (!popularBuild) {
    const state = { progress: { movies: [], shows: [] }, done: false, result: undefined };
    const p = buildPopular(state.progress)
      .then((d) => { state.result = d; })
      .catch(() => { state.result = null; })
      .finally(() => { state.done = true; if (popularBuild === p) popularBuild = null; });
    p.state = state;
    popularBuild = p;
  }
  const build = popularBuild;
  const deadline = Date.now() + POPULAR_SOFT_BUDGET_MS;
  while (!build.state.done && Date.now() < deadline) {
    await new Promise((r) => setTimeout(r, 2000));
  }
  if (build.state.done) {
    if (build.state.result) {
      return { movies: build.state.result.movies, shows: build.state.result.shows };
    }
    // Build failed (e.g. TMDB unreachable): stale cache if we
    // have one, otherwise honest empty lists.
    const stale = await loadPopularCache();
    if (stale) return { movies: stale.movies, shows: stale.shows };
    return { movies: [], shows: [] };
  }
  // Soft budget exceeded: partial lists now; the build keeps
  // running and its result is cached for the next call.
  return { movies: build.state.progress.movies, shows: build.state.progress.shows };
}

// ---------- HTTP server ----------
// The web UI (public/) is served without a key: it is only the
// page shell. The page itself asks for the bridge key and sends
// it as X-Bridge-Key on every API call, like the app does.
const PUBLIC_DIR = path.join(__dirname, 'public');
const STATIC_FILES = {
  '/': ['index.html', 'text/html; charset=utf-8'],
  '/index.html': ['index.html', 'text/html; charset=utf-8'],
  '/app.js': ['app.js', 'text/javascript; charset=utf-8'],
  '/style.css': ['style.css', 'text/css; charset=utf-8'],
};
function sendStatic(res, file, contentType) {
  fs.readFile(path.join(PUBLIC_DIR, file), (err, data) => {
    if (err) return sendJson(res, 404, { error: 'Not found' });
    res.writeHead(200, { 'Content-Type': contentType, 'Content-Length': data.length });
    res.end(data);
  });
}

const server = http.createServer(async (req, res) => {
  try {
    const url = new URL(req.url, 'http://bridge');
    const p = url.pathname;
    res.on('finish', () => {
      console.log(`${new Date().toISOString()} ${req.method} ${p} -> ${res.statusCode}`);
    });

    if (p === '/health') return sendJson(res, 200, { ok: true });
    if (req.method === 'GET' && STATIC_FILES[p]) {
      const [file, contentType] = STATIC_FILES[p];
      return sendStatic(res, file, contentType);
    }
    if (req.headers['x-bridge-key'] !== BRIDGE_KEY) {
      return sendJson(res, 401, { error: 'Bad bridge key' });
    }

    if (req.method === 'GET' && p === '/adscout/search') {
      const q = (url.searchParams.get('q') || '').trim();
      if (!q) return sendJson(res, 400, { error: 'Missing q' });
      if (!tmdbKey()) return sendJson(res, 500, { error: 'TMDB key not configured on bridge' });
      try {
        return sendJson(res, 200, { results: await adscoutSearch(q) });
      } catch (e) {
        return sendJson(res, 502, { error: 'TMDB search failed: ' + e.message });
      }
    }
    if (req.method === 'GET' && p === '/adscout/title') {
      const tmdbId = parseInt(url.searchParams.get('tmdbId') || '', 10);
      const type = url.searchParams.get('type') || '';
      if (!Number.isFinite(tmdbId) || (type !== 'movie' && type !== 'tv')) {
        return sendJson(res, 400, { error: 'Need tmdbId (number) and type (movie|tv)' });
      }
      if (!tmdbKey()) return sendJson(res, 500, { error: 'TMDB key not configured on bridge' });
      // Region for the TMDB watch-providers lookup: a
      // two-letter country code, US when absent or malformed.
      const regionRaw = (url.searchParams.get('region') || 'US').toUpperCase();
      const region = /^[A-Z]{2}$/.test(regionRaw) ? regionRaw : 'US';
      try {
        return sendJson(res, 200, await adscoutTitle(tmdbId, type, region));
      } catch (e) {
        return sendJson(res, 502, { error: 'Title lookup failed: ' + e.message });
      }
    }
    if (req.method === 'GET' && p === '/adscout/season') {
      const tmdbId = parseInt(url.searchParams.get('tmdbId') || '', 10);
      const seasonRaw = url.searchParams.get('season');
      const season = seasonRaw === null || seasonRaw.trim() === '' ? NaN : Number(seasonRaw);
      if (!Number.isFinite(tmdbId) || !Number.isInteger(season) || season < 0) {
        return sendJson(res, 400, { error: 'Need tmdbId (number) and season (integer >= 0)' });
      }
      if (!tmdbKey()) return sendJson(res, 500, { error: 'TMDB key not configured on bridge' });
      try {
        return sendJson(res, 200, await adscoutSeason(tmdbId, season));
      } catch (e) {
        return sendJson(res, 502, { error: 'Season lookup failed: ' + e.message });
      }
    }
    if (req.method === 'GET' && p === '/adscout/popular') {
      if (!tmdbKey()) return sendJson(res, 500, { error: 'TMDB key not configured on bridge' });
      try {
        return sendJson(res, 200, await adscoutPopular());
      } catch (e) {
        return sendJson(res, 502, { error: 'Popular lookup failed: ' + e.message });
      }
    }
    return sendJson(res, 404, { error: 'Unknown route' });
  } catch (e) {
    return sendJson(res, e.status || 502, { error: e.message || 'Bridge error' });
  }
});

// Node's default keepAliveTimeout is 5 s: the server silently
// closes pooled connections the phone's loader still thinks are
// alive, and the next response is lost on the dead connection.
// Hold connections open far longer instead.
server.keepAliveTimeout = 120000;
server.headersTimeout = 125000;
fs.mkdirSync(DATA_DIR, { recursive: true });
server.listen(PORT, '0.0.0.0', () => {
  console.log(`adscout-bridge listening on ${PORT}, data dir ${DATA_DIR}`);
});
