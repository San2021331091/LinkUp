import { createClient } from 'npm:@supabase/supabase-js@2';

type AdMobKey = { keyId: number; base64: string };
type AdMobKeyResponse = { keys?: AdMobKey[] };

let cachedKeys: AdMobKey[] = [];
let cachedKeysAt = 0;
const keyCacheDurationMs = 23 * 60 * 60 * 1000;

function decodeBase64Url(value: string): Uint8Array {
  const base64 = value.replaceAll('-', '+').replaceAll('_', '/')
    .padEnd(Math.ceil(value.length / 4) * 4, '=');
  return Uint8Array.from(atob(base64), (char) => char.charCodeAt(0));
}

function ecdsaSignatureForWebCrypto(signature: Uint8Array): Uint8Array {
  if (signature.length === 64) return signature;
  if (signature[0] !== 0x30) throw new Error('Invalid AdMob signature format');

  let offset = 1;
  let sequenceLength = signature[offset++];
  if ((sequenceLength & 0x80) !== 0) {
    const lengthBytes = sequenceLength & 0x7f;
    if (lengthBytes < 1 || lengthBytes > 2) {
      throw new Error('Invalid AdMob signature length');
    }
    sequenceLength = 0;
    for (let index = 0; index < lengthBytes; index++) {
      sequenceLength = (sequenceLength << 8) | signature[offset++];
    }
  }
  if (offset + sequenceLength !== signature.length) {
    throw new Error('Invalid AdMob signature sequence');
  }

  const readInteger = (): Uint8Array => {
    if (signature[offset++] !== 0x02) throw new Error('Invalid ECDSA integer');
    const length = signature[offset++];
    let value = signature.slice(offset, offset + length);
    offset += length;
    while (value.length > 32 && value[0] === 0) value = value.slice(1);
    if (value.length > 32) throw new Error('Invalid ECDSA integer size');
    const padded = new Uint8Array(32);
    padded.set(value, 32 - value.length);
    return padded;
  };

  const r = readInteger();
  const s = readInteger();
  if (offset !== signature.length) throw new Error('Invalid ECDSA signature');
  const raw = new Uint8Array(64);
  raw.set(r, 0);
  raw.set(s, 32);
  return raw;
}

async function getVerificationKeys(): Promise<AdMobKey[]> {
  if (cachedKeys.length > 0 && Date.now() - cachedKeysAt < keyCacheDurationMs) {
    return cachedKeys;
  }

  const response = await fetch(
    'https://www.gstatic.com/admob/reward/verifier-keys.json',
  );
  if (!response.ok) throw new Error('Could not load AdMob verification keys');
  const body = await response.json() as AdMobKeyResponse;
  if (!Array.isArray(body.keys) || body.keys.length === 0) {
    throw new Error('AdMob verification keys are unavailable');
  }
  cachedKeys = body.keys;
  cachedKeysAt = Date.now();
  return cachedKeys;
}

async function verifyCallback(url: URL): Promise<boolean> {
  const rawQuery = url.search.startsWith('?') ? url.search.slice(1) : '';
  const signatureMarker = '&signature=';
  const signatureIndex = rawQuery.lastIndexOf(signatureMarker);
  if (signatureIndex < 0) return false;

  const keyIdMarker = '&key_id=';
  const keyIdIndex = rawQuery.indexOf(keyIdMarker, signatureIndex);
  if (keyIdIndex < 0 || rawQuery.indexOf('&', keyIdIndex + keyIdMarker.length) >= 0) {
    return false;
  }

  const signature = rawQuery.slice(
    signatureIndex + signatureMarker.length,
    keyIdIndex,
  );
  const keyId = Number(rawQuery.slice(keyIdIndex + keyIdMarker.length));
  const signedContent = new TextEncoder().encode(
    rawQuery.slice(0, signatureIndex),
  );
  const key = (await getVerificationKeys()).find((item) => item.keyId === keyId);
  if (!key || !signature) return false;

  const publicKey = await crypto.subtle.importKey(
    'spki',
    decodeBase64Url(key.base64),
    { name: 'ECDSA', namedCurve: 'P-256' },
    false,
    ['verify'],
  );
  return crypto.subtle.verify(
    { name: 'ECDSA', hash: 'SHA-256' },
    publicKey,
    ecdsaSignatureForWebCrypto(decodeBase64Url(signature)),
    signedContent,
  );
}

Deno.serve(async (request) => {
  if (request.method !== 'GET') {
    return new Response('Method not allowed', { status: 405 });
  }

  try {
    const callbackUrl = new URL(request.url);
    if (!await verifyCallback(callbackUrl)) {
      return new Response('Invalid AdMob signature', { status: 401 });
    }

    const userId = callbackUrl.searchParams.get('user_id') ?? '';
    const transactionId = callbackUrl.searchParams.get('transaction_id') ?? '';
    const rewardAmount = Number(
      callbackUrl.searchParams.get('reward_amount') ?? '0',
    );
    const rewardItem = callbackUrl.searchParams.get('reward_item') ?? '';
    const expectedAdUnit = Deno.env.get('ADMOB_REWARDED_AD_UNIT_ID')?.trim();
    const adUnit = callbackUrl.searchParams.get('ad_unit') ?? '';

    if (
      !/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i
        .test(userId) ||
      transactionId.length < 8 || transactionId.length > 256 ||
      !Number.isFinite(rewardAmount) || rewardAmount <= 0 ||
      rewardItem.trim().length === 0 ||
      (expectedAdUnit != null && expectedAdUnit.length > 0 && adUnit !== expectedAdUnit)
    ) {
      return new Response('Reward details are invalid', { status: 400 });
    }

    const supabaseUrl = Deno.env.get('SUPABASE_URL');
    const serviceRoleKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? (() => {
      const value = Deno.env.get('SUPABASE_SECRET_KEYS');
      if (!value) return undefined;
      try {
        const keys = JSON.parse(value);
        return typeof keys.default === 'string' ? keys.default : undefined;
      } catch {
        return undefined;
      }
    })();
    if (!supabaseUrl || !serviceRoleKey) {
      throw new Error('Required Supabase secrets are missing');
    }

    const admin = createClient(supabaseUrl, serviceRoleKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const { error } = await admin.rpc('credit_ad_reward', {
      p_user_id: userId,
      p_transaction_id: transactionId,
      p_amount: 1,
    });
    if (error) throw error;

    return new Response('OK', { status: 200 });
  } catch (error) {
    console.error('AdMob reward callback failed:', error);
    return new Response('Could not record reward', { status: 500 });
  }
});
