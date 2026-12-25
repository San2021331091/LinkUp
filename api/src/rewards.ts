import type { Context } from 'hono';
import { adminClient, uuid, type Api } from './shared.ts';

// Replaces the admob-reward-callback Edge Function.
// Google signs the exact query string; verification is unchanged.
// After deploying, point the AdMob SSV callback URL to:
//   https://<worker>/webhooks/admob/reward

type AdMobKey = { keyId: number; base64: string };

let cachedKeys: AdMobKey[] = [];
let cachedKeysAt = 0;
const KEY_CACHE_MS = 23 * 60 * 60 * 1000;

function decodeBase64Url(value: string): Uint8Array {
  const base64 = value
    .replaceAll('-', '+')
    .replaceAll('_', '/')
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
  const raw = new Uint8Array(64);
  raw.set(readInteger(), 0);
  raw.set(readInteger(), 32);
  if (offset !== signature.length) throw new Error('Invalid ECDSA signature');
  return raw;
}

async function getVerificationKeys(): Promise<AdMobKey[]> {
  if (cachedKeys.length > 0 && Date.now() - cachedKeysAt < KEY_CACHE_MS) {
    return cachedKeys;
  }
  const response = await fetch(
    'https://www.gstatic.com/admob/reward/verifier-keys.json',
  );
  if (!response.ok) throw new Error('Could not load AdMob verification keys');
  const body = (await response.json()) as { keys?: AdMobKey[] };
  if (!Array.isArray(body.keys) || body.keys.length === 0) {
    throw new Error('AdMob verification keys are unavailable');
  }
  cachedKeys = body.keys;
  cachedKeysAt = Date.now();
  return cachedKeys;
}

async function verifyCallback(url: URL): Promise<boolean> {
  const rawQuery = url.search.startsWith('?') ? url.search.slice(1) : '';
  const signatureIndex = rawQuery.lastIndexOf('&signature=');
  if (signatureIndex < 0) return false;
  const keyIdIndex = rawQuery.indexOf('&key_id=', signatureIndex);
  if (
    keyIdIndex < 0 ||
    rawQuery.indexOf('&', keyIdIndex + '&key_id='.length) >= 0
  ) {
    return false;
  }
  const signature = rawQuery.slice(signatureIndex + '&signature='.length, keyIdIndex);
  const keyId = Number(rawQuery.slice(keyIdIndex + '&key_id='.length));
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
    new TextEncoder().encode(rawQuery.slice(0, signatureIndex)),
  );
}

export async function rewardCallback(c: Context<Api>) {
  try {
    const callbackUrl = new URL(c.req.url);
    if (!(await verifyCallback(callbackUrl))) {
      return c.text('Invalid AdMob signature', 401);
    }
    const userId = callbackUrl.searchParams.get('user_id') ?? '';
    const transactionId = callbackUrl.searchParams.get('transaction_id') ?? '';
    const rewardAmount = Number(callbackUrl.searchParams.get('reward_amount') ?? '0');
    const rewardItem = callbackUrl.searchParams.get('reward_item') ?? '';
    const expectedAdUnit = c.env.ADMOB_REWARDED_AD_UNIT_ID?.trim();
    const adUnit = callbackUrl.searchParams.get('ad_unit') ?? '';
    if (
      !uuid.test(userId) ||
      transactionId.length < 8 ||
      transactionId.length > 256 ||
      !Number.isFinite(rewardAmount) ||
      rewardAmount <= 0 ||
      rewardItem.trim().length === 0 ||
      (expectedAdUnit != null && expectedAdUnit.length > 0 && adUnit !== expectedAdUnit)
    ) {
      return c.text('Reward details are invalid', 400);
    }
    const { error } = await adminClient(c.env).rpc('record_verified_rewarded_ad', {
      p_user_id: userId,
      p_transaction_id: transactionId,
    });
    if (error) throw error;
    return c.text('OK', 200);
  } catch (error) {
    console.error('AdMob reward callback failed', (error as Error).name);
    return c.text('Could not record reward', 500);
  }
}
