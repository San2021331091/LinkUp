import { createClient } from 'npm:@supabase/supabase-js@2';

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers':
    'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};

const linkUpKnowledge = `
LINKUP APP GUIDE

LinkUp is a mobile app for short videos, status posts, creator profiles, and
live streams. It is called LinkUp in the app. Give practical, step-by-step
directions using the exact screen and button names below.

NAVIGATION
The bottom navigation has these tabs:
- Home opens the For You video feed.
- Status opens community text and image posts.
- Discover searches for people and opens their profiles.
- Upload opens video upload and live-stream actions.
- Following opens videos from creators the user follows.
- Downloads contains videos saved for offline viewing on this device.
- Me opens the signed-in user's profile and own posts.
- About links to the app's Terms of Service and Privacy Policy.
A sparkle/AI button opens LinkUp AI. In the video feeds, the header switches
between For You and Following.

WATCHING AND DISCOVERING
For You is a vertical video feed; swipe to move between videos. Following shows
videos from followed creators. Video actions include like, open comments, share
the video, and download it. Tapping a creator opens their profile, where the
user can follow them. Discover searches user profiles; it is not the web search
tool. If Following is empty, follow creators from For You or Discover.

STATUS POSTS
Status posts can contain text and/or an image. In Status, use the compose
button to write a post, choose an image, or ask LinkUp AI to draft status text
or generate an image. Review generated text or images before posting. Users can
like statuses; the owner can edit or delete their own status.

VIDEOS AND EDITING
In Upload, choose a video from device storage, the gallery, or record one with
the camera. The video editor can trim the clip, change crop/aspect ratio and
speed, apply a filter, add music from Jamendo or the device, and place text or
emoji stickers on the video. The upload form has title and description fields;
its AI button drafts both from clip notes, and the user can edit them before
uploading. Uploading publishes a video post to LinkUp. The Upload screen also
has an Open Flow in LinkUp option for the separate Google Flow workflow.

LIVE STREAMS
In Upload, Go live now asks for a stream title and uses the device camera and
microphone. Live now lists streams people can join; Join by code accepts an
8-character code. During a live, viewers can watch, send text comments, send
stickers, and share the stream's join code. The host can mute/unmute the
microphone, turn the camera off/on, switch cameras, and end the stream. After a
stream ends, the creator's profile shows its title and date under Live history.
That history is metadata only: LinkUp does not save a live replay.

PROFILES AND SAVED VIDEOS
Me shows the user's profile, follower and like totals, uploaded video grid, and
ended live history when available. The owner can edit their profile and edit or
delete their own video posts. Profiles can be shared. Downloads lists videos
saved locally and lets the user play or remove those downloads.

LINKUP AI AND ITS LIMITS
LinkUp AI can chat, use web search when the user selects Search, create an
image for a status, and generate a short vertical video from a prompt. The
generated video can be sent to the normal upload form. The AI chat also keeps
recent conversation history locally on this device and uses recent messages as
context; it cannot see another device's history. The chat has no direct access
to the user's account, current feeds, profile records, active live list, or
other private app data. Do not claim to inspect or change those things. Guide
the user to the relevant LinkUp screen instead.

ACCURACY RULES
Do not invent buttons, settings, privacy rules, prices, account data, or
features that are not described here. In particular, do not promise live
recordings/replays or claim that LinkUp AI can publish content without the
user's review. For terms or privacy questions, direct the user to About. If a
LinkUp detail is unknown, say that clearly and ask which screen or action they
mean. Conversation messages are also supplied as context; use them to remember
what this user has already told you.
`;

const jsonResponse = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, 'Content-Type': 'application/json' },
  });

function defaultKeyFromEnvironment(name: string): string | undefined {
  const value = Deno.env.get(name);
  if (!value) return undefined;
  try {
    const keys = JSON.parse(value);
    return typeof keys.default === 'string' ? keys.default : undefined;
  } catch {
    return undefined;
  }
}

async function authenticate(request: Request) {
  const token = request.headers.get('Authorization')?.match(/^Bearer (.+)$/i)?.[1];
  const supabaseUrl = Deno.env.get('SUPABASE_URL');
  const publishableKey = Deno.env.get('SUPABASE_ANON_KEY') ??
    defaultKeyFromEnvironment('SUPABASE_PUBLISHABLE_KEYS');
  if (!token || !supabaseUrl || !publishableKey) return false;
  const client = createClient(supabaseUrl, publishableKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { data, error } = await client.auth.getUser(token);
  return !error && data.user != null;
}

async function searchWeb(query: string, apiKey: string) {
  if (query.length < 1 || query.length > 400) {
    return jsonResponse({ error: 'Enter a web search query under 400 characters.' }, 400);
  }
  const response = await fetch('https://api.tavily.com/search', {
    method: 'POST',
    headers: {
      Authorization: `Bearer ${apiKey}`,
      'Content-Type': 'application/json',
    },
    body: JSON.stringify({
      query,
      search_depth: 'basic',
      topic: 'general',
      max_results: 5,
      include_answer: false,
      include_raw_content: false,
      include_favicon: false,
    }),
    signal: AbortSignal.timeout(30_000),
  });
  if (!response.ok) {
    console.error('Tavily search failed with status', response.status);
    return jsonResponse({ error: 'Web search is temporarily unavailable.' }, 502);
  }
  const data = await response.json();
  const results = Array.isArray(data?.results)
    ? data.results.slice(0, 5).flatMap((item: Record<string, unknown>) => {
      const url = typeof item.url === 'string' ? item.url : '';
      try {
        const parsed = new URL(url);
        if (parsed.protocol !== 'https:' && parsed.protocol !== 'http:') return [];
      } catch {
        return [];
      }
      return [{
        title: typeof item.title === 'string' ? item.title : 'Web result',
        url,
        content: typeof item.content === 'string' ? item.content : '',
      }];
    })
    : [];
  return jsonResponse({ results });
}

async function chat(messages: unknown, apiKey: string, model: string) {
  if (!Array.isArray(messages) || messages.length < 1 || messages.length > 32) {
    return jsonResponse({ error: 'The chat request has an invalid message list.' }, 400);
  }
  const cleaned = messages.flatMap((item) => {
    if (typeof item !== 'object' || item === null) return [];
    const message = item as Record<string, unknown>;
    const role = message.role;
    const content = message.content;
    if ((role !== 'user' && role !== 'assistant') ||
        typeof content !== 'string' || content.trim().length === 0 ||
        content.length > 8000) return [];
    return [{ role, content: content.trim() }];
  });
  if (cleaned.length === 0) {
    return jsonResponse({ error: 'Enter a message for LinkUp AI.' }, 400);
  }

  const response = await fetch('https://openrouter.ai/api/v1/chat/completions', {
    method: 'POST',
    headers: {
      Authorization: `Bearer ${apiKey}`,
      'Content-Type': 'application/json',
      'X-Title': 'LinkUp AI',
    },
    body: JSON.stringify({
      model,
      messages: [
        {
          role: 'system',
          content: `You are LinkUp AI, the in-app guide and creative assistant for LinkUp. Use the app guide as authoritative product knowledge. For LinkUp questions, give clear steps with the exact screen names and button labels. Do not pretend you can inspect or control the user's account. Use concise Markdown. For current external facts, only use supplied search results and cite their URLs.\n\n${linkUpKnowledge}`,
        },
        ...cleaned,
      ],
      max_tokens: 1400,
      temperature: 0.7,
    }),
    signal: AbortSignal.timeout(90_000),
  });
  if (!response.ok) {
    console.error('OpenRouter chat failed with status', response.status);
    if (response.status === 429) {
      return jsonResponse({ error: 'AI is busy. Please try again shortly.' }, 429);
    }
    return jsonResponse({ error: 'LinkUp AI is temporarily unavailable.' }, 502);
  }
  const data = await response.json();
  const reply = data?.choices?.[0]?.message?.content;
  if (typeof reply !== 'string' || reply.trim().length === 0) {
    return jsonResponse({ error: 'LinkUp AI returned an empty response.' }, 502);
  }
  return jsonResponse({ reply: reply.trim() });
}

Deno.serve(async (request) => {
  if (request.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders });
  }
  if (request.method !== 'POST') {
    return jsonResponse({ error: 'Method not allowed' }, 405);
  }

  try {
    if (!await authenticate(request)) {
      return jsonResponse({ error: 'Sign in to use LinkUp AI.' }, 401);
    }
    const body = await request.json().catch(() => null);
    if (!body || typeof body !== 'object') {
      return jsonResponse({ error: 'The AI request is invalid.' }, 400);
    }

    const action = body.action;
    if (action === 'search') {
      const apiKey = Deno.env.get('TAVILY_API_KEY');
      if (!apiKey) return jsonResponse({ error: 'Web search is not configured.' }, 503);
      const query = typeof body.query === 'string' ? body.query.trim() : '';
      return await searchWeb(query, apiKey);
    }
    if (action === 'chat') {
      const apiKey = Deno.env.get('OPENROUTER_API_KEY');
      if (!apiKey) return jsonResponse({ error: 'Text AI is not configured.' }, 503);
      const model = Deno.env.get('OPENROUTER_MODEL') ?? 'deepseek/deepseek-v4.1-flash-1017';
      return await chat(body.messages, apiKey, model);
    }
    return jsonResponse({ error: 'Unknown LinkUp AI action.' }, 400);
  } catch (error) {
    console.error('LinkUp AI request failed:', error);
    return jsonResponse({ error: 'LinkUp AI is temporarily unavailable.' }, 502);
  }
});
