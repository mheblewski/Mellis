export type PushPlatform = 'ios';

/**
 * Origin of the in-app links pushes carry (`universalLink`, next to `routePath`). The app routes them itself, so no
 * domain is needed; the reserved .invalid name never resolves. To open them as real universal links, set your own
 * domain here and in the iOS app (AppLink.host), add `applinks:<domain>` to the app's entitlements and serve an
 * apple-app-site-association file there (apps/ios/apple-app-site-association.example.json).
 */
export const APP_LINK_ORIGIN = 'https://app.mellis.invalid';

export type PushNotificationType = 'situation_check' | 'conversation_question' | 'wbt_reminder' | 'planned_bolus' | 'rescue_carbs' | 'care_reminder' | 'conversation_answer' | 'meal_chat_answer' | 'dose_given' | 'reservoir_low' | 'remote_settings_handoff' | 'battery_low' | 'site_change' | 'glucose_alert' | 'app_update' | 'meal_plan' | 'prediction_comparison' | 'therapy_pattern' | 'meal_time';

export interface ConversationQuestionPushPayload {
  type: 'conversation_question';
  patientId: string;
  conversationId: string;
  questionId: string;
  routePath: string;
  universalLink: string;
}

/** Reminds about insulin for fat and protein (WBT) 2.5 h after a meal; opens /patients/{patientId}/meals/{mealId}/wbt. */
export interface WbtReminderPushPayload {
  type: 'wbt_reminder';
  patientId: string;
  mealId: string;
  routePath: string;
  universalLink: string;
}

/**
 * The second part of a split meal bolus is due; opens /patients/{patientId}/meals/{mealId}/planned-bolus (the card with
 * the part already given and the dose to give now).
 */
export interface PlannedBolusPushPayload {
  type: 'planned_bolus';
  patientId: string;
  mealId: string;
  plannedBolusId: string;
  routePath: string;
  universalLink: string;
}

/**
 * Glucose may drop below 70 mg/dL (or already did): rescue carbs with a proposed dose (rescue-carbs.v1); opens the
 * alert's conversation /patients/{patientId}/conversations/{conversationId}.
 */
export interface RescueCarbsPushPayload {
  type: 'rescue_carbs';
  patientId: string;
  /** Kept while older builds exist: they open this conversation. */
  conversationId: string;
  alertId: string;
  /** Set behind NOW_SITUATION_ENABLED: newer builds open Teraz, and can say the alert passed or show it offline. */
  situationAlertAt?: string;
  situationGlucose?: string;
  situationGrams?: string;
  routePath: string;
  universalLink: string;
}

/**
 * A reminder the chat set (care-reminders.v1); opens the conversation it was set in, or the patient without one. A
 * Bolus tab meal's second dose (bolus-reminders.v1) has mealId and opens /patients/{patientId}/meals/{mealId}.
 */
export interface CareReminderPushPayload {
  type: 'care_reminder';
  patientId: string;
  conversationId?: string;
  mealId?: string;
  reminderId: string;
  routePath: string;
  universalLink: string;
}

/** Before a planned meal or about one with no dose (meal-plan.v1); opens /patients/{patientId}/meal-plan/{entryId}. */
export interface MealPlanPushPayload {
  type: 'meal_plan';
  patientId: string;
  entryId: string;
  routePath: string;
  universalLink: string;
}

/**
 * GlucoMind's answer to the caregiver's question is ready (answer-ready-push.v1); opens the conversation
 * /patients/{patientId}/conversations/{conversationId}. The app shows no banner while it is open.
 */
export interface ConversationAnswerPushPayload {
  type: 'conversation_answer';
  patientId: string;
  conversationId: string;
  routePath: string;
  universalLink: string;
}

/** The meal chat's answer is ready (answer-ready-push.v1); opens the meal /patients/{patientId}/meals/{mealId}. */
export interface MealChatAnswerPushPayload {
  type: 'meal_chat_answer';
  patientId: string;
  mealId: string;
  routePath: string;
  universalLink: string;
}

/**
 * Another caregiver gave the dose a meal's reminder asked for (a second dose or WBT); opens the meal
 * /patients/{patientId}/meals/{mealId}.
 */
export interface DoseGivenPushPayload {
  type: 'dose_given';
  patientId: string;
  mealId: string;
  routePath: string;
  universalLink: string;
}

/**
 * Little insulin left in the reservoir (reservoir-alerts.v1): level 'warning' (under 24 h at the average use) or
 * 'alarm' (under 8 h). routePath is the patient (/patients/{patientId}, what older apps open); universalLink is the
 * patient's equipment list (/patients/{patientId}/equipment), which newer apps open.
 */
/** After a check on Teraz ("Mellis powiadomi"); opens /patients/{patientId}, which is Teraz. */
export interface SituationCheckPushPayload {
  type: 'situation_check';
  patientId: string;
  routePath: string;
  universalLink: string;
}

export interface ReservoirLowPushPayload {
  type: 'reservoir_low';
  patientId: string;
  level: 'warning' | 'alarm';
  routePath: string;
  universalLink: string;
}

/**
 * An owner handed over their Trio / Loop remote settings to this person (1.0.5); opens /patients/{patientId}, where the
 * app offers the waiting package. Only the recipient's phones get it.
 */
export interface RemoteSettingsHandoffPushPayload {
  type: 'remote_settings_handoff';
  patientId: string;
  handoffId: string;
  routePath: string;
  universalLink: string;
}

/**
 * The pump battery is low (battery-alerts.v1): level 'warning' (under 25%) or 'critical' (under 15%). Opens the
 * patient's equipment list, like the reservoir push.
 */
export interface BatteryLowPushPayload {
  type: 'battery_low';
  patientId: string;
  level: 'warning' | 'critical';
  routePath: string;
  universalLink: string;
}

/**
 * The infusion site is due soon or past 72 hours (site-alerts.v2); opens the patient's equipment list.
 */
export interface SiteChangePushPayload {
  type: 'site_change';
  patientId: string;
  routePath: string;
  universalLink: string;
}

/**
 * A glucose push from "Powiadomienia o glikemii" (glucose-alerts.v1): low, falling, high, a very fast change or no
 * readings; opens the patient /patients/{patientId} (the dashboard).
 */
export interface GlucoseAlertPushPayload {
  type: 'glucose_alert';
  patientId: string;
  kind: string;
  routePath: string;
  universalLink: string;
}

/** A newer release holds a safety fix (release-check.v1); opens Ustawienia → O aplikacji. Not about one patient: patientId only picks a patient the phone can open. */
/** The comparison of the two ways of warning about a low is ready (low-comparison.v1); opens the patient. */
export interface PredictionComparisonPushPayload {
  type: 'prediction_comparison';
  patientId: string;
  routePath: string;
  universalLink: string;
}

export interface AppUpdatePushPayload {
  type: 'app_update';
  patientId: string;
  routePath: string;
  universalLink: string;
}

/**
 * "Wzorce" (therapy-patterns.v1): a new pattern in the last 14 days, to the owners' phones, at most once a week.
 * Opens /patients/{patientId}/patterns/{patternKey}; older apps open the patient.
 */
export interface TherapyPatternPushPayload {
  type: 'therapy_pattern';
  patientId: string;
  patternKey: string;
  routePath: string;
  universalLink: string;
}

/**
 * "Pora na posiłek" (meal-time.v1): the meal of a "Za 15 min" bolus is due. Opens /patients/{patientId} (Teraz).
 */
export interface MealTimePushPayload {
  type: 'meal_time';
  patientId: string;
  remoteCommandId: string;
  routePath: string;
  universalLink: string;
}

export type PushNotificationPayload = MealTimePushPayload | TherapyPatternPushPayload | PredictionComparisonPushPayload | SituationCheckPushPayload | MealPlanPushPayload | AppUpdatePushPayload | RemoteSettingsHandoffPushPayload | ConversationQuestionPushPayload | WbtReminderPushPayload | PlannedBolusPushPayload | RescueCarbsPushPayload | CareReminderPushPayload | ConversationAnswerPushPayload | MealChatAnswerPushPayload | DoseGivenPushPayload | ReservoirLowPushPayload | BatteryLowPushPayload | SiteChangePushPayload | GlucoseAlertPushPayload;

export interface PushNotificationEnvelope {
  platform: PushPlatform;
  pushToken: string;
  title: string;
  body: string;
  payload: PushNotificationPayload;
  /** APNs interruption level; time-sensitive breaks through Focus (the app has the entitlement). */
  interruptionLevel?: 'time-sensitive';
  /** apns-collapse-id: a second push with the same id replaces the first on the phone instead of adding another. */
  collapseId?: string;
  /** aps thread-id: the phone stacks pushes with the same id into one group; each still alerts on its own. */
  threadId?: string;
  /** APNs alert subtitle: the second bold line under the title. */
  subtitle?: string;
  /**
   * Where the patient's name goes on a phone with several patients: 'start' ("Zosia · Możliwe niedocukrzenie", the
   * default), 'subtitle' (glucose pushes: the reading alone on the first line, the name on the second) or 'none' (not about one patient).
   */
  patientLabelAt?: 'start' | 'subtitle' | 'none';
}
