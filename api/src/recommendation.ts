import { Hono } from 'hono';
import { adminClient, type Api } from './shared.ts';

const initialWeights = {
  freshness: 3.0,
  new_video_boost: 0.8,
  engagement_rate: 2.0,
  comment_rate: 1.2,
  popularity: 0.6,
  following: 0.7,
  creator_affinity: 1.0,
  hashtag_affinity: 0.8,
  seen_penalty: -1.5,
  share_rate: 1.5,
  skip_rate: -1.2,
  watch_quality: 1.0,
  engagement_volume: 0.5,
} as const;

type WeightName = keyof typeof initialWeights;
type Weights = Record<WeightName, number>;

function clampedNumber(value: unknown, fallback: number): number {
  return typeof value === 'number' && Number.isFinite(value)
    ? Math.max(-10, Math.min(10, value))
    : fallback;
}

function parseModel(value: unknown): {
  weights: Weights;
  bias: number;
  trained: boolean;
  trainedAt?: string;
  heldOutAccuracy?: number;
  heldOutAuc?: number | null;
} | null {
  if (!value || typeof value !== 'object' || Array.isArray(value)) return null;
  const model = value as Record<string, unknown>;
  const rawWeights = model.weights;
  if (!rawWeights || typeof rawWeights !== 'object' || Array.isArray(rawWeights)) {
    return null;
  }
  const source = rawWeights as Record<string, unknown>;
  const weights = Object.fromEntries(
    Object.entries(initialWeights).map(([name, fallback]) => [
      name,
      clampedNumber(source[name], fallback),
    ]),
  ) as Weights;
  return {
    weights,
    bias: clampedNumber(model.bias, 0),
    trained: model.trained === true,
    trainedAt:
      typeof model.trained_at === 'string' ? model.trained_at : undefined,
    heldOutAccuracy:
      typeof model.held_out_accuracy === 'number' &&
      Number.isFinite(model.held_out_accuracy)
        ? model.held_out_accuracy
        : undefined,
    heldOutAuc:
      model.held_out_auc === null ||
      (typeof model.held_out_auc === 'number' &&
        Number.isFinite(model.held_out_auc))
        ? (model.held_out_auc as number | null)
        : undefined,
  };
}

export const recommendation = new Hono<Api>();

// The app must keep ranking even before the first training run, before
// recommendation_weights.sql is run, or if Supabase is unavailable.
// In every such case this returns the hand-set starting weights.
recommendation.get('/weights', async (c) => {
  const fallback = {
    weights: initialWeights,
    bias: 0,
    trained: false,
  };
  try {
    const { data, error } = await adminClient(c.env)
      .from('recommendation_weights')
      .select('model,updated_at')
      .eq('id', 1)
      .maybeSingle();
    if (error) throw error;
    const model = parseModel(data?.model);
    if (!model?.trained) {
      return c.json(fallback, 200, {
        'Cache-Control': 'private, max-age=300',
      });
    }
    return c.json(
      {
        weights: model.weights,
        bias: model.bias,
        trained: true,
        trained_at: model.trainedAt,
        held_out_accuracy: model.heldOutAccuracy,
        held_out_auc: model.heldOutAuc,
      },
      200,
      { 'Cache-Control': 'private, max-age=300' },
    );
  } catch (error) {
    console.error(
      'LinkUp recommendation weights unavailable',
      error instanceof Error ? error.name : 'unknown',
    );
    return c.json(fallback, 200, {
      'Cache-Control': 'private, max-age=60',
    });
  }
});
