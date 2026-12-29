/**
 * In-process hook from the rescue carb evaluation to the low-risk model (low-risk-push-fast, 2026-12-29): a reading just
 * stored is scored before the alert decision reads the score. Without it the decision saw the previous reading's score
 * and the push waited for two minute timers in turn: over 30 days half of the predicted-low pushes left 53 s or more
 * after their reading, a quarter 2 minutes or more. The minute timers stay as the fallback.
 */
export type LowRiskReadingScorer = (now: Date) => Promise<void>;

/** The alert decision never waits longer than this for the score: a low now must not hang on the model. */
export const LOW_RISK_ON_READING_MAX_WAIT_MS = 3_000;

let scorer: LowRiskReadingScorer | null = null;

export const lowRiskOnReading = {
  register(next: LowRiskReadingScorer): () => void {
    scorer = next;
    return () => { if (scorer === next) scorer = null; };
  },
  /** Never throws. DONE: scored (or nothing new to score); OFF: no model here; FAILED and TIMEOUT: the timers take over. */
  async score(now: Date, maxWaitMs = LOW_RISK_ON_READING_MAX_WAIT_MS): Promise<'DONE' | 'OFF' | 'FAILED' | 'TIMEOUT'> {
    if (!scorer) return 'OFF';
    const current = scorer;
    let timer: NodeJS.Timeout | undefined;
    const run = (async () => current(now))().then(() => 'DONE' as const, () => 'FAILED' as const);
    const timeout = new Promise<'TIMEOUT'>((resolve) => { timer = setTimeout(() => resolve('TIMEOUT'), maxWaitMs); });
    try {
      return await Promise.race([run, timeout]);
    } finally {
      clearTimeout(timer);
    }
  },
};
