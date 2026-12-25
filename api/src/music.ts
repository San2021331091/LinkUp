import { Hono } from 'hono';
import type { Api } from './shared.ts';

// Music search for the video editor:
//   GET /v1/music/search?source=jamendo&q=...   (licensed catalog;
//        client ID stays on the server, not in the app)
//   GET /v1/music/search?source=jiosaavn&q=...
//
// JioSaavn has no official public API. The publicapi.dev page the
// project referenced does not serve a working JSON API, so this uses
// JioSaavn's web autocomplete endpoint and returns metadata plus a
// preview URL when one is present. It is unofficial and can break or
// be blocked at any time, and full-song use in user videos is a
// licensing question Jamendo does not have. Treat JioSaavn results as
// search/preview; Jamendo remains the safe source for editor audio.

export const music = new Hono<Api>();

type Track = {
  id: string;
  source: 'jamendo' | 'jiosaavn';
  title: string;
  artist: string;
  duration_seconds: number;
  image_url: string | null;
  preview_url: string | null;
  permalink: string;
  license: string | null;
  downloadable: boolean;
};

function httpsUrl(value: unknown): string | null {
  if (typeof value !== 'string' || !value) return null;
  // Preview/image URLs sometimes come back as http://, which Android
  // blocks as cleartext; always hand the app https.
  return value.replace(/^http:\/\//, 'https://');
}

async function searchJamendo(query: string, clientId: string): Promise<Track[]> {
  const url = new URL('https://api.jamendo.com/v3.0/tracks');
  url.searchParams.set('client_id', clientId);
  url.searchParams.set('format', 'json');
  if (query) {
    url.searchParams.set('search', query);
  } else {
    // No query: trending/popular tracks, shown as soon as the picker
    // opens (Facebook-style), before the user searches anything.
    url.searchParams.set('order', 'popularity_total');
  }
  url.searchParams.set('limit', '30');
  url.searchParams.set('audioformat', 'mp31');
  url.searchParams.set('audiodlformat', 'mp32');
  const response = await fetch(url, { signal: AbortSignal.timeout(20_000) });
  if (!response.ok) throw new Error(`Jamendo ${response.status}`);
  const data = (await response.json()) as { results?: Array<Record<string, unknown>> };
  return (data.results ?? []).map((item) => ({
    id: String(item.id ?? ''),
    source: 'jamendo' as const,
    title: String(item.name ?? ''),
    artist: String(item.artist_name ?? 'Unknown artist'),
    duration_seconds: typeof item.duration === 'number' ? item.duration : 0,
    image_url: httpsUrl(item.image),
    preview_url: httpsUrl(item.audio),
    permalink: String(item.shareurl ?? ''),
    license: typeof item.license_ccurl === 'string' ? item.license_ccurl : null,
    downloadable: item.audiodownload_allowed === true,
  }));
}

function jioText(value: unknown): string {
  return typeof value === 'string'
    ? value
        .replaceAll('&quot;', '"')
        .replaceAll('&#039;', "'")
        .replaceAll('&amp;', '&')
        .trim()
    : '';
}

function jioTrack(item: Record<string, unknown>): Track {
  const moreInfo = (item.more_info ?? {}) as Record<string, unknown>;
  // The playable preview clip is in `vlink` (on the item in trending /
  // search results, inside more_info in autocomplete). The old code
  // only looked for media_preview_url, which JioSaavn no longer
  // returns, so every track arrived with no preview and could not
  // play or be added. That was the "music ase na" bug; it is not an
  // Android cleartext problem (the app already allows cleartext and
  // these URLs are https anyway).
  const preview =
    jioText(item.vlink) ||
    jioText(moreInfo.vlink) ||
    jioText(moreInfo.media_preview_url) ||
    jioText(item.media_preview_url) ||
    null;
  const artistMap = (moreInfo.artistMap ?? {}) as Record<string, unknown>;
  const primaryArtists = Array.isArray(artistMap.primary_artists)
    ? artistMap.primary_artists
        .map((artist) =>
          jioText((artist as Record<string, unknown>)?.name),
        )
        .filter(Boolean)
        .join(', ')
    : '';
  const duration =
    typeof moreInfo.duration === 'number'
      ? moreInfo.duration
      : Number.parseInt(jioText(moreInfo.duration), 10) || 0;
  return {
    id: String(item.id ?? ''),
    source: 'jiosaavn' as const,
    title: jioText(item.title),
    artist:
      primaryArtists ||
      jioText(moreInfo.primary_artists) ||
      jioText(item.subtitle).split(' - ')[0] ||
      'Unknown artist',
    duration_seconds: duration,
    image_url: httpsUrl(item.image),
    preview_url: httpsUrl(preview),
    permalink: jioText(item.perma_url) || jioText(item.url),
    license: null,
    downloadable: false,
  };
}

async function jioFetch(params: Record<string, string>): Promise<unknown> {
  const url = new URL('https://www.jiosaavn.com/api.php');
  url.searchParams.set('_format', 'json');
  url.searchParams.set('_marker', '0');
  url.searchParams.set('api_version', '4');
  url.searchParams.set('ctx', 'web6dot0');
  for (const [key, value] of Object.entries(params)) {
    url.searchParams.set(key, value);
  }
  const response = await fetch(url, {
    headers: {
      'User-Agent':
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 ' +
        '(KHTML, like Gecko) Chrome/124.0 Safari/537.36',
      Accept: 'application/json',
      Referer: 'https://www.jiosaavn.com/',
    },
    signal: AbortSignal.timeout(20_000),
  });
  if (!response.ok) throw new Error(`JioSaavn ${response.status}`);
  return response.json();
}

async function searchJioSaavn(query: string): Promise<Track[]> {
  // No query: real trending songs, shown as soon as the picker opens
  // (Facebook-style). With a query: full song search results. Both
  // return many tracks with preview clips, unlike autocomplete,
  // which returns only about three songs.
  const data = query
    ? ((await jioFetch({
        __call: 'search.getResults',
        q: query,
        p: '1',
        n: '20',
      })) as { results?: Array<Record<string, unknown>> })
    : ((await jioFetch({
        __call: 'content.getTrending',
        entity_type: 'song',
        entity_language: 'hindi',
      })) as Array<Record<string, unknown>>);
  const rows = Array.isArray(data) ? data : (data.results ?? []);
  const tracks = rows
    .map(jioTrack)
    .filter((track) => track.id && track.title);
  // Only hand the app tracks it can actually play/add. If none have a
  // preview, return everything so the picker can say so honestly.
  const playable = tracks.filter((track) => track.preview_url);
  return playable.length > 0 ? playable : tracks;
}

// Jamendo audio file proxy: keeps the client ID on the server and
// redirects to Jamendo's CDN URL for preview/download.
music.get('/jamendo/:id/file', async (c) => {
  if (!c.env.JAMENDO_CLIENT_ID) {
    return c.json({ error: 'LinkUp Audio is not configured.' }, 503);
  }
  const id = c.req.param('id');
  const action = c.req.query('action') === 'download' ? 'download' : 'stream';
  if (!/^[0-9]{1,20}$/.test(id)) {
    return c.json({ error: 'Invalid track ID.' }, 400);
  }
  const url = new URL('https://api.jamendo.com/v3.0/tracks/file');
  url.searchParams.set('client_id', c.env.JAMENDO_CLIENT_ID);
  url.searchParams.set('id', id);
  url.searchParams.set('action', action);
  url.searchParams.set('audioformat', action === 'download' ? 'mp32' : 'mp31');
  const response = await fetch(url, {
    redirect: 'manual',
    signal: AbortSignal.timeout(20_000),
  });
  const location = response.headers.get('location');
  if (location) return c.redirect(location, 302);
  return c.json({ error: 'LinkUp Audio did not return an audio file.' }, 502);
});

// Pixabay stock images for the editor (overlay / background).
// Key stays on the server. Empty q returns popular editor's-choice
// images so the picker shows pictures as soon as it opens.
music.get('/pixabay', async (c) => {
  if (!c.env.PIXABAY_API_KEY) {
    return c.json({ error: 'LinkUp Image is not configured.' }, 503);
  }
  const query = (c.req.query('q') ?? '').trim().slice(0, 100);
  const url = new URL('https://pixabay.com/api/');
  url.searchParams.set('key', c.env.PIXABAY_API_KEY);
  url.searchParams.set('image_type', 'photo');
  url.searchParams.set('per_page', '30');
  url.searchParams.set('safesearch', 'true');
  if (query) {
    url.searchParams.set('q', query);
  } else {
    url.searchParams.set('editors_choice', 'true');
    url.searchParams.set('order', 'popular');
  }
  try {
    const response = await fetch(url, { signal: AbortSignal.timeout(20_000) });
    if (!response.ok) throw new Error(`Pixabay ${response.status}`);
    const data = (await response.json()) as {
      hits?: Array<Record<string, unknown>>;
    };
    const images = (data.hits ?? []).map((hit) => ({
      id: String(hit.id ?? ''),
      preview_url: httpsUrl(hit.previewURL),
      image_url: httpsUrl(hit.largeImageURL) ?? httpsUrl(hit.webformatURL),
      page_url: String(hit.pageURL ?? ''),
      author: String(hit.user ?? 'Pixabay'),
      tags: String(hit.tags ?? ''),
    })).filter((image) => image.id && image.image_url);
    return c.json({ source: 'pixabay', images });
  } catch {
    return c.json({ error: 'LinkUp Image is temporarily unavailable.' }, 502);
  }
});

music.get('/search', async (c) => {
  const query = (c.req.query('q') ?? '').trim();
  const source = c.req.query('source') ?? 'jamendo';
  // Empty q is allowed: it returns trending tracks for the picker.
  if (query.length > 120) {
    return c.json({ error: 'Enter a music search query.' }, 400);
  }
  try {
    if (source === 'jiosaavn') {
      return c.json({ source, tracks: await searchJioSaavn(query) });
    }
    if (source !== 'jamendo') {
      return c.json({ error: 'Unknown music source.' }, 400);
    }
    if (!c.env.JAMENDO_CLIENT_ID) {
      return c.json({ error: 'LinkUp Audio is not configured.' }, 503);
    }
    return c.json({
      source,
      tracks: await searchJamendo(query, c.env.JAMENDO_CLIENT_ID),
    });
  } catch {
    return c.json({ error: 'Music search is temporarily unavailable.' }, 502);
  }
});
