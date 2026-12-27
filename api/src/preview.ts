import type { Context } from 'hono';
import { adminClient, type Api } from './shared.ts';

// Public share-preview page for a video post: GET /v/:id
//
// Facebook/WhatsApp/Telegram crawlers read the Open Graph tags below and
// show the video thumbnail + caption in the post preview, TikTok-style.
// Human visitors are sent into the app via the linkup:// scheme.
// The Netlify share domain proxies /v/* here (see leafy-tulumba-d38c23
// _redirects), so shared links keep the Netlify address.

const CRAWLER =
  /facebookexternalhit|facebot|twitterbot|whatsapp|telegrambot|discordbot|slackbot|linkedinbot|pinterest|googlebot|bingbot/i;

function escapeHtml(value: string): string {
  return value
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');
}

function cleanCaption(raw: string): string {
  return raw
    .split('\n')
    .filter((line) => !/^Music:/i.test(line.trim()))
    .join(' ')
    .replace(/https?:\/\/\S+/g, '')
    .replace(/\s+/g, ' ')
    .trim()
    .slice(0, 200);
}

function thumbnailFor(thumbnailUrl: string, videoUrl: string): string {
  if (thumbnailUrl.startsWith('https://')) return thumbnailUrl;
  // Cloudinary can render a poster frame from the video URL itself.
  if (/^https:\/\/res\.cloudinary\.com\//.test(videoUrl)) {
    return videoUrl.replace(/\.(mp4|mov|webm)(\?.*)?$/i, '.jpg');
  }
  return '';
}

export async function videoPreview(c: Context<Api>) {
  const id = c.req.param('id') ?? '';
  let title = 'Watch this video on LinkUp';
  let description = 'Open this video in the LinkUp app.';
  let image = '';
  let videoUrl = '';

  if (/^[A-Za-z0-9_-]{1,128}$/.test(id)) {
    try {
      const db = adminClient(c.env);
      const { data: video } = await db
        .from('videos')
        .select('id, user_id, description_tags, video_url, thumbnail_url')
        .eq('id', id)
        .maybeSingle();
      if (video) {
        videoUrl = String(video.video_url ?? '');
        image = thumbnailFor(
          String(video.thumbnail_url ?? ''),
          videoUrl,
        );
        const caption = cleanCaption(String(video.description_tags ?? ''));
        let creator = '';
        if (video.user_id) {
          const { data: user } = await db
            .from('users')
            .select('name')
            .eq('uid', video.user_id)
            .maybeSingle();
          creator = String(user?.name ?? '').trim();
        }
        title = caption
          ? caption.slice(0, 90)
          : creator
            ? `${creator} on LinkUp`
            : title;
        description = creator
          ? `${creator} shared a video on LinkUp. Tap to watch.`
          : 'Tap to watch this video on LinkUp.';
      }
    } catch {
      // Preview is best-effort; fall through to the generic page.
    }
  }

  const pageUrl = `https://linkupreels.netlify.app/v/${encodeURIComponent(id)}`;
  const appUrl = `linkup://video/${encodeURIComponent(id)}`;
  const isCrawler = CRAWLER.test(c.req.header('User-Agent') ?? '');

  const html = `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${escapeHtml(title)} | LinkUp</title>
<meta property="og:site_name" content="LinkUp">
<meta property="og:type" content="video.other">
<meta property="og:title" content="${escapeHtml(title)}">
<meta property="og:description" content="${escapeHtml(description)}">
<meta property="og:url" content="${escapeHtml(pageUrl)}">
${image ? `<meta property="og:image" content="${escapeHtml(image)}">` : ''}
${videoUrl.startsWith('https://') ? `<meta property="og:video" content="${escapeHtml(videoUrl)}">\n<meta property="og:video:type" content="video/mp4">` : ''}
<meta name="twitter:card" content="summary_large_image">
<meta name="twitter:title" content="${escapeHtml(title)}">
<meta name="twitter:description" content="${escapeHtml(description)}">
${image ? `<meta name="twitter:image" content="${escapeHtml(image)}">` : ''}
<style>
body{margin:0;font-family:system-ui,sans-serif;background:#0b1120;color:#fff;
display:flex;flex-direction:column;align-items:center;padding:24px;text-align:center}
img{max-width:min(420px,92vw);border-radius:16px}
a.btn{margin-top:20px;background:#2563eb;color:#fff;padding:14px 28px;
border-radius:999px;text-decoration:none;font-weight:600}
p{color:#cbd5e1;max-width:420px}
</style>
</head>
<body>
${image ? `<img src="${escapeHtml(image)}" alt="Video thumbnail">` : ''}
<h1>${escapeHtml(title)}</h1>
<p>${escapeHtml(description)}</p>
<a class="btn" href="${escapeHtml(appUrl)}">Open in LinkUp</a>
${isCrawler ? '' : `<script>setTimeout(function(){location.href=${JSON.stringify(appUrl)};},600);</script>`}
</body>
</html>`;

  return c.html(html, 200, {
    'Cache-Control': 'public, max-age=300',
  });
}
