import { APP_LINK_ORIGIN, PushNotificationEnvelope, type PushNotificationPayload } from '@modules/notifications/domain/push-notification';
import { PushNotificationProvider } from '@modules/notifications/infrastructure/push-notification-provider';
import type { NotificationHistoryRecorder } from './notification-history';
import { withPatientLabel, type PatientPushLabeler } from './patient-push-label';
import { heldGroup, quietDecision, quietEndsAt, type QuietHoursSettings, type QuietPushContext } from './quiet-hours';

/**
 * recordOnly: the bell entry without a push (a queued reminder, recordQueuedReminder). quiet: what the push says about
 * itself for the phone's quiet hours (quiet-hours.v1).
 */
interface SendOptions {
  recordOnly?: boolean;
  quiet?: QuietPushContext;
}

/**
 * The phone's quiet hours, found from its push token (null: none, or switched off), and where a held push waits for
 * their end (quiet-hours.v1 stage 2).
 */
export interface QuietHoursLookup {
  forPushToken(pushToken: string): Promise<QuietHoursSettings | null>;
  hold?(input: { pushToken: string; patientId: string; itemKey: string; type: string; envelope: PushNotificationEnvelope; releaseAfter: Date }): Promise<void>;
}

/** A push the phone's quiet hours kept off it, sent time-sensitive, or held until their end. */
export interface QuietHoursEvent {
  decision: 'drop' | 'time_sensitive' | 'hold';
  type: string;
  kind: string | null;
  patientId: string;
}

type QueuedReminderRequest = import('./push-outbox').PushOutboxRequest;

export class PushNotificationService {
  constructor(
    private readonly provider: PushNotificationProvider,
    private readonly history: NotificationHistoryRecorder | null = null,
    private readonly patientLabels: PatientPushLabeler | null = null,
    private readonly quietHours: QuietHoursLookup | null = null,
    private readonly onQuietHours: (event: QuietHoursEvent) => void = () => undefined,
    private readonly clock: () => Date = () => new Date(),
  ) {}

  async sendConversationQuestion(input: {
    patientId: string;
    pushToken: string;
    conversationId: string;
    questionId: string;
    title: string;
    body: string;
  }): Promise<void> {
    const envelope: PushNotificationEnvelope = {
      platform: 'ios',
      pushToken: input.pushToken,
      title: input.title,
      body: input.body,
      payload: {
        type: 'conversation_question',
        patientId: input.patientId,
        conversationId: input.conversationId,
        questionId: input.questionId,
        routePath: `/patients/${input.patientId}/conversations/${input.conversationId}?questionId=${encodeURIComponent(input.questionId)}`,
        universalLink: `${APP_LINK_ORIGIN}/patients/${input.patientId}/conversations/${input.conversationId}?questionId=${encodeURIComponent(input.questionId)}`,
      },
    };

    await this.send(envelope, `conversation-question:${input.patientId}:${input.conversationId}:${input.questionId}`);
  }

  /**
   * WBT insulin reminder; the caller decided the reminder is due (the caregiver switched it on or AUTO did). The route
   * ends in /wbt, so a tap opens the meal's WBT dose screen. The title names the meal ("WBT: Pizza", wbtReminderTitle);
   * a request queued without one keeps the old title.
   */
  async sendWbtReminder(input: { patientId: string; pushToken: string; mealId: string; title?: string; body: string }, options: SendOptions = {}): Promise<void> {
    const routePath = `${buildMealRoutePath(input.patientId, input.mealId)}/wbt`;
    await this.send({
      platform: 'ios',
      pushToken: input.pushToken,
      title: input.title ?? 'Przypomnienie o WBT',
      body: input.body,
      payload: { type: 'wbt_reminder', patientId: input.patientId, mealId: input.mealId, routePath, universalLink: `${APP_LINK_ORIGIN}${routePath}` },
    }, `wbt-reminder:${input.mealId}`, options);
  }

  /** The second part of a split meal bolus is due (once per plan in the history, whatever the number of devices). */
  async sendPlannedBolusReminder(input: { patientId: string; pushToken: string; mealId: string; plannedBolusId: string; title: string; body: string }, options: SendOptions = {}): Promise<void> {
    const routePath = `${buildMealRoutePath(input.patientId, input.mealId)}/planned-bolus`;
    await this.send({
      platform: 'ios',
      pushToken: input.pushToken,
      title: input.title,
      body: input.body,
      payload: { type: 'planned_bolus', patientId: input.patientId, mealId: input.mealId, plannedBolusId: input.plannedBolusId, routePath, universalLink: `${APP_LINK_ORIGIN}${routePath}` },
    }, `planned-bolus:${input.plannedBolusId}`, options);
  }

  /**
   * "Pora na posiłek" (meal-time.v1): the meal of a "Za 15 min" bolus is due. Opens Teraz. `quiet.ownBolus` says whether
   * this phone is the bolus giver's, the one phone it reaches in quiet hours.
   */
  async sendMealTimeReminder(input: { patientId: string; pushToken: string; commandId: string; title: string; body: string }, options: SendOptions = {}): Promise<void> {
    const routePath = `/patients/${input.patientId}`;
    await this.send({
      platform: 'ios',
      pushToken: input.pushToken,
      title: input.title,
      body: input.body,
      payload: { type: 'meal_time', patientId: input.patientId, remoteCommandId: input.commandId, routePath, universalLink: `${APP_LINK_ORIGIN}${routePath}` },
    }, `meal-time:${input.commandId}`, options);
  }

  /** Before a planned meal, or about one with no dose (meal-plan.v1): opens the planned meal. */
  async sendMealPlanReminder(input: { patientId: string; pushToken: string; entryId: string; variant: 'REMINDER' | 'MISSED' | 'EATEN' | 'EATEN_AGAIN' | 'MOVEMENT'; title: string; body: string }, options: SendOptions = {}): Promise<void> {
    const routePath = `/patients/${input.patientId}/meal-plan/${input.entryId}`;
    await this.send({
      platform: 'ios',
      pushToken: input.pushToken,
      title: input.title,
      body: input.body,
      payload: { type: 'meal_plan', patientId: input.patientId, entryId: input.entryId, routePath, universalLink: `${APP_LINK_ORIGIN}${routePath}` },
    }, `meal-plan:${input.entryId}:${input.variant}`, options);
  }

  /**
   * A reminder the chat set (care-reminders.v1): opens the conversation it was set in (the app's start without one). A
   * meal's reminder (a Bolus tab second dose, bolus-reminders.v1) opens the meal instead and carries its mealId.
   */
  async sendCareReminder(input: { patientId: string; pushToken: string; conversationId: string | null; mealId?: string | null; reminderId: string; title: string; body: string }, options: SendOptions = {}): Promise<void> {
    const routePath = input.mealId
      ? buildMealRoutePath(input.patientId, input.mealId)
      : input.conversationId ? `/patients/${input.patientId}/conversations/${input.conversationId}` : `/patients/${input.patientId}`;
    await this.send({
      platform: 'ios',
      pushToken: input.pushToken,
      title: input.title,
      body: input.body,
      payload: {
        type: 'care_reminder',
        patientId: input.patientId,
        ...(input.conversationId ? { conversationId: input.conversationId } : {}),
        ...(input.mealId ? { mealId: input.mealId } : {}),
        reminderId: input.reminderId,
        routePath,
        universalLink: `${APP_LINK_ORIGIN}${routePath}`,
      },
    }, `care-reminder:${input.reminderId}`, options);
  }

  /**
   * A reminder at a time the worker could not send within 2 h: no late push, but the bell says it was
   * missed. Opens what the reminder would have opened.
   */
  async recordMissedCareReminder(input: { patientId: string; conversationId: string | null; mealId?: string | null; reminderId: string; note: string }): Promise<void> {
    if (!this.history) return;
    const routePath = input.mealId
      ? buildMealRoutePath(input.patientId, input.mealId)
      : input.conversationId ? `/patients/${input.patientId}/conversations/${input.conversationId}` : `/patients/${input.patientId}`;
    await this.history.record({
      dedupeKey: `care-reminder:${input.reminderId}`,
      patientId: input.patientId,
      type: 'care_reminder',
      title: 'Spóźnione przypomnienie',
      body: input.note,
      payload: {
        type: 'care_reminder',
        patientId: input.patientId,
        ...(input.conversationId ? { conversationId: input.conversationId } : {}),
        ...(input.mealId ? { mealId: input.mealId } : {}),
        reminderId: input.reminderId,
        routePath,
        universalLink: `${APP_LINK_ORIGIN}${routePath}`,
      },
    });
  }

  /**
   * Another caregiver gave the dose a meal's reminder asked for: "Kolejna dawka podana" or "WBT
   * podane", who and how much; a tap opens the meal. One entry in the bell per reminder.
   */
  async sendDoseGiven(input: { patientId: string; pushToken: string; mealId: string; reminderKey: string; title: string; body: string }, options: SendOptions = {}): Promise<void> {
    const routePath = buildMealRoutePath(input.patientId, input.mealId);
    await this.send({
      platform: 'ios',
      pushToken: input.pushToken,
      title: input.title,
      body: input.body,
      payload: { type: 'dose_given', patientId: input.patientId, mealId: input.mealId, routePath, universalLink: `${APP_LINK_ORIGIN}${routePath}` },
    }, `dose-given:${input.reminderKey}`, options);
  }

  /**
   * A low may be coming (rescue-carbs.v1): opens the alert's conversation. Not time-sensitive: Mellis's pushes do not
   * stand in for the CGM's and the loop's alarms (owner 2026-11-02) — except in a phone's quiet hours, where it is the one
   * low warning let through and goes time-sensitive past the "Sen" Focus (quiet-hours.v1, owner 2026-11-22). The history keeps one entry
   * per push (the reminder is its own entry).
   */
  async sendRescueCarbAlert(input: { patientId: string; pushToken: string; conversationId: string; alertId: string; title: string; body: string; reminder: boolean; situation?: { alertAt: string; glucose: number | null; grams: number | null } }): Promise<void> {
    const routePath = `/patients/${input.patientId}/conversations/${input.conversationId}`;
    await this.send({
      platform: 'ios',
      pushToken: input.pushToken,
      title: input.title,
      body: input.body,
      ...(input.reminder ? { collapseId: `rescue-${input.alertId}-reminder` } : {}),
      payload: {
        type: 'rescue_carbs',
        patientId: input.patientId,
        conversationId: input.conversationId,
        alertId: input.alertId,
        ...(input.situation ? {
          situationAlertAt: input.situation.alertAt,
          ...(input.situation.glucose !== null ? { situationGlucose: String(input.situation.glucose) } : {}),
          ...(input.situation.grams !== null ? { situationGrams: String(input.situation.grams) } : {}),
        } : {}),
        routePath, universalLink: `${APP_LINK_ORIGIN}${routePath}` },
    }, `rescue-carbs:${input.alertId}:${input.reminder ? 'reminder' : 'alert'}`);
  }

  /** After a check on Teraz ("Mellis powiadomi"): time-sensitive, one entry in the bell per result; a tap opens Teraz. */
  async sendSituationCheck(input: { patientId: string; pushToken: string; key: string; title: string; body: string }): Promise<void> {
    const routePath = `/patients/${input.patientId}`;
    await this.send({
      platform: 'ios',
      pushToken: input.pushToken,
      title: input.title,
      body: input.body,
      interruptionLevel: 'time-sensitive',
      threadId: `situation-${input.patientId}`,
      payload: { type: 'situation_check', patientId: input.patientId, routePath, universalLink: `${APP_LINK_ORIGIN}${routePath}` },
    }, `situation-check:${input.key}`);
  }

  /**
   * Little insulin left in the reservoir (reservoir-alerts.v1): one entry in the bell per level and fill (notifiedAt
   * is when that level was first pushed), one push per phone. A tap opens the patient's equipment list.
   */
  async sendReservoirAlert(input: { patientId: string; pushToken: string; level: 'warning' | 'alarm'; notifiedAt: string; title: string; body: string }): Promise<void> {
    const routePath = `/patients/${input.patientId}`;
    await this.send({
      platform: 'ios',
      pushToken: input.pushToken,
      title: input.title,
      body: input.body,
      // No collapse id: see sendGlucoseAlert; a replacing push does not reach a paired watch.
      threadId: `equipment-${input.patientId}`,
      payload: { type: 'reservoir_low', patientId: input.patientId, level: input.level, routePath, universalLink: `${APP_LINK_ORIGIN}/patients/${input.patientId}/equipment` },
    }, `reservoir:${input.patientId}:${input.level}:${input.notifiedAt}`);
  }

  /**
   * "Wzorce" (therapy-patterns.v1): a new pattern, to the owners' phones. One entry in the bell per pattern and week;
   * a tap opens the pattern's card.
   */
  async sendTherapyPattern(input: { patientId: string; pushToken: string; patternKey: string; title: string; body: string; notifiedAt: string; openPatient?: boolean }): Promise<void> {
    // A caregiver who is not an owner has no Wzorce: the tap opens the patient.
    const routePath = input.openPatient ? `/patients/${input.patientId}` : `/patients/${input.patientId}/patterns/${encodeURIComponent(input.patternKey)}`;
    await this.send({
      platform: 'ios',
      pushToken: input.pushToken,
      title: input.title,
      body: input.body,
      collapseId: `therapy-pattern-${input.patientId}-${input.patternKey}`.slice(0, 64),
      payload: { type: 'therapy_pattern', patientId: input.patientId, patternKey: input.patternKey, routePath, universalLink: `${APP_LINK_ORIGIN}${routePath}` },
    }, `therapy-pattern:${input.patientId}:${input.patternKey}:${input.notifiedAt.slice(0, 10)}`);
  }

  /**
   * The pump battery is low (battery-alerts.v1): one entry in the bell per level and charge, one push per phone. A tap
   * opens the patient's equipment list.
   */
  async sendBatteryAlert(input: { patientId: string; pushToken: string; level: 'warning' | 'critical'; notifiedAt: string; title: string; body: string }): Promise<void> {
    const routePath = `/patients/${input.patientId}`;
    await this.send({
      platform: 'ios',
      pushToken: input.pushToken,
      title: input.title,
      body: input.body,
      // No collapse id: see sendGlucoseAlert; a replacing push does not reach a paired watch.
      threadId: `equipment-${input.patientId}`,
      payload: { type: 'battery_low', patientId: input.patientId, level: input.level, routePath, universalLink: `${APP_LINK_ORIGIN}/patients/${input.patientId}/equipment` },
    }, `battery:${input.patientId}:${input.level}:${input.notifiedAt}`);
  }

  /**
   * The infusion site is due soon, then past 72 hours (site-alerts.v2): one entry in the bell per site and push, one
   * push per phone. A tap opens the patient's equipment list.
   */
  async sendSiteAlert(input: { patientId: string; pushToken: string; siteChangedAt: string; now?: boolean; title: string; body: string }): Promise<void> {
    const routePath = `/patients/${input.patientId}`;
    await this.send({
      platform: 'ios',
      pushToken: input.pushToken,
      title: input.title,
      body: input.body,
      // No collapse id: see sendGlucoseAlert; a replacing push does not reach a paired watch.
      threadId: `equipment-${input.patientId}`,
      payload: { type: 'site_change', patientId: input.patientId, routePath, universalLink: `${APP_LINK_ORIGIN}/patients/${input.patientId}/equipment` },
    }, `site:${input.patientId}:${input.siteChangedAt}${input.now ? ':now' : ''}`);
  }

  /**
   * A release with a safety fix (release-check.v1): once per release, to the owners' phones. Not in the bell (each
   * patient's history is also read by caregivers who cannot update anything); the notice stays in Ustawienia.
   */
  async sendAppUpdateAlert(input: { patientId: string; pushToken: string; version: string; title: string; body: string }): Promise<void> {
    await this.send({
      platform: 'ios',
      pushToken: input.pushToken,
      title: input.title,
      body: input.body,
      collapseId: `app-update-${input.version}`,
      patientLabelAt: 'none',
      payload: { type: 'app_update', patientId: input.patientId, routePath: `/patients/${input.patientId}`, universalLink: `${APP_LINK_ORIGIN}/patients/${input.patientId}` },
    }, null);
  }

  /**
   * A glucose push (glucose-alerts.v1). Not kept in the bell: it would fill it. No collapse id: a push that replaces an
   * unread one shows on the phone but does not reach a paired watch (test 2026-11-07, Garmin), and a muted phone leaves
   * the watch as the only alarm. The phone stacks them per patient instead (thread id).
   */
  async sendGlucoseAlert(input: { patientId: string; pushToken: string; kind: string; title: string; body: string; quiet?: QuietPushContext }): Promise<void> {
    const routePath = `/patients/${input.patientId}`;
    await this.send({
      platform: 'ios',
      pushToken: input.pushToken,
      title: input.title,
      body: input.body,
      threadId: `glucose-${input.patientId}`,
      patientLabelAt: 'subtitle',
      payload: { type: 'glucose_alert', patientId: input.patientId, kind: input.kind, routePath, universalLink: `${APP_LINK_ORIGIN}${routePath}` },
    }, null, input.quiet ? { quiet: input.quiet } : {});
  }

  /**
   * GlucoMind's answer to the caregiver's question is ready, or failed for good (answer-ready-push.v1). Only the asking
   * caregiver's phones get it, and the app shows no banner while it is open. Not kept in the bell history: the answer
   * is in the chat. One push per question on a phone: a resend replaces it (collapse id).
   */
  async sendAnswerReady(input: {
    patientId: string;
    pushToken: string;
    target: { conversationId: string } | { mealId: string };
    questionMessageId: string;
    title: string;
    body: string;
  }): Promise<void> {
    const target = input.target;
    const routePath = 'conversationId' in target
      ? `/patients/${input.patientId}/conversations/${target.conversationId}`
      : buildMealRoutePath(input.patientId, target.mealId);
    const universalLink = `${APP_LINK_ORIGIN}${routePath}`;
    const payload: PushNotificationPayload = 'conversationId' in target
      ? { type: 'conversation_answer', patientId: input.patientId, conversationId: target.conversationId, routePath, universalLink }
      : { type: 'meal_chat_answer', patientId: input.patientId, mealId: target.mealId, routePath, universalLink };
    await this.send({
      platform: 'ios',
      pushToken: input.pushToken,
      title: input.title,
      body: input.body,
      collapseId: `answer-${input.questionMessageId}`,
      payload,
    }, null);
  }

  /**
   * An owner handed over their Trio / Loop remote settings to this person (1.0.5): only the recipient's phones get it,
   * not kept in the bell (the package waits in the app itself). routePath is the patient: a tap switches to them and
   * the app shows the waiting package ("Zapisz / Odrzuć"). One push per package batch (collapse id).
   */
  async sendRemoteSettingsHandoff(input: { patientId: string; pushToken: string; handoffId: string; title: string; body: string }): Promise<void> {
    const routePath = `/patients/${input.patientId}`;
    await this.send({
      platform: 'ios',
      pushToken: input.pushToken,
      title: input.title,
      body: input.body,
      collapseId: `handoff-${input.handoffId}`,
      payload: { type: 'remote_settings_handoff', patientId: input.patientId, handoffId: input.handoffId, routePath, universalLink: `${APP_LINK_ORIGIN}${routePath}` },
    }, null);
  }

  /**
   * Adds the notification to the bell history once per dedupe key (the other devices of the patient hit the same row),
   * then sends to one device. The bell comes first (audit 2026-10-26): a push APNs refused or that timed out is still
   * in the app. A failed history write never fails the push.
   */
  /**
   * A queued reminder push goes into the bell at once (push-outbox.v1): a push that finds no phone for a while is still
   * in the app. Its sends later add nothing (same dedupe key).
   */
  async recordQueuedReminder(request: QueuedReminderRequest): Promise<void> {
    const recordOnly = { recordOnly: true };
    switch (request.kind) {
      case 'wbt_reminder': return this.sendWbtReminder({ ...request.input, pushToken: '' }, recordOnly);
      case 'planned_bolus': return this.sendPlannedBolusReminder({ ...request.input, pushToken: '' }, recordOnly);
      case 'care_reminder': return this.sendCareReminder({ ...request.input, pushToken: '' }, recordOnly);
      case 'dose_given': return this.sendDoseGiven({ ...request.input, pushToken: '' }, recordOnly);
      case 'meal_plan': return this.sendMealPlanReminder({ ...request.input, pushToken: '' }, recordOnly);
      case 'meal_time': return this.sendMealTimeReminder({ ...request.input, pushToken: '' }, recordOnly);
      // Not in the bell: the package waits in the app.
      case 'remote_settings_handoff': return;
    }
  }

  private async send(envelope: PushNotificationEnvelope, historyDedupeKey: string | null, options: SendOptions = {}): Promise<void> {
    if (this.history && historyDedupeKey !== null) {
      try {
        await this.history.record({
          dedupeKey: historyDedupeKey,
          patientId: envelope.payload.patientId,
          type: envelope.payload.type,
          title: envelope.title,
          body: envelope.body,
          payload: envelope.payload,
        });
      } catch {
        // The bell just misses this entry; the push still goes out.
      }
    }
    if (options.recordOnly) return;
    const quieted = await this.applyQuietHours(envelope, options.quiet ?? {}, historyDedupeKey);
    if (!quieted) return;
    envelope = quieted;
    // A phone with several patients sees whose push it is; the bell (one patient's history) keeps the plain title.
    const label = this.patientLabels && envelope.patientLabelAt !== 'none' ? await this.patientLabels.labelFor(envelope.pushToken, envelope.payload.patientId).catch(() => null) : null;
    const name = label?.trim();
    const labelled = !name ? envelope
      : envelope.patientLabelAt === 'subtitle' ? { ...envelope, subtitle: name }
      : { ...envelope, title: withPatientLabel(envelope.title, name) };
    await this.provider.send(labelled);
  }

  /**
   * The phone's quiet hours (quiet-hours.v1): null keeps the push off this phone (the bell above still has it), a low
   * warning goes time-sensitive so the iOS "Sen" Focus lets it through. A failed read sends the push as before.
   */
  private async applyQuietHours(envelope: PushNotificationEnvelope, context: QuietPushContext, historyKey: string | null): Promise<PushNotificationEnvelope | null> {
    if (!this.quietHours || !envelope.pushToken) return envelope;
    const settings = await this.quietHours.forPushToken(envelope.pushToken).catch(() => null);
    if (!settings) return envelope;
    const payload = envelope.payload as { type: string; patientId: string; kind?: unknown };
    const kind = typeof payload.kind === 'string' ? payload.kind : null;
    const now = this.clock();
    const decision = quietDecision(payload.type, kind, settings, context, now);
    if (decision === 'send') return envelope;
    if (decision === 'hold') {
      // Equipment waits as one item per kind (the newest level replaces the waiting one); information per push.
      const itemKey = heldGroup(payload.type) === 'equipment' ? payload.type : `${payload.type}:${envelope.collapseId ?? historyKey ?? ''}`;
      const releaseAfter = quietEndsAt(settings, now);
      const held = releaseAfter && this.quietHours.hold
        ? await this.quietHours.hold({ pushToken: envelope.pushToken, patientId: payload.patientId, itemKey, type: payload.type, envelope, releaseAfter }).then(() => true, () => false)
        : false;
      // Nowhere to wait: it goes now, as before quiet hours.
      if (!held) return envelope;
    }
    this.onQuietHours({ decision, type: payload.type, kind, patientId: payload.patientId });
    return decision === 'time_sensitive' ? { ...envelope, interruptionLevel: 'time-sensitive' } : null;
  }

  /**
   * A push that waited for the end of quiet hours, or one the quiet-hours worker built (the summary after them, the check
   * before them): straight to the phone, past the quiet hours and without a new bell entry (the bell has the original).
   */
  async deliverQuietHoursPush(envelope: PushNotificationEnvelope): Promise<void> {
    const label = this.patientLabels && envelope.patientLabelAt !== 'none' ? await this.patientLabels.labelFor(envelope.pushToken, envelope.payload.patientId).catch(() => null) : null;
    const name = label?.trim();
    await this.provider.send(!name ? envelope : envelope.patientLabelAt === 'subtitle' ? { ...envelope, subtitle: name } : { ...envelope, title: withPatientLabel(envelope.title, name) });
  }
}

export function buildMealRoutePath(patientId: string, mealId: string): string {
  return `/patients/${patientId}/meals/${mealId}`;
}
