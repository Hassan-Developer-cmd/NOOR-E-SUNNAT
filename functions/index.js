const functions = require("firebase-functions");
const admin = require("firebase-admin");

if (!admin.apps.length) {
  admin.initializeApp();
}

/**
 * HTTP / Callable Cloud Function: updateUserPasswordWithOtp
 * Verifies the 6-digit OTP token in Firestore and updates the user's password in Firebase Auth using Admin SDK.
 * Supports both direct REST HTTP requests (with CORS) and Firebase Callable SDK requests.
 */
exports.updateUserPasswordWithOtp = functions.https.onRequest(async (req, res) => {
  // Enable CORS
  res.set("Access-Control-Allow-Origin", "*");
  res.set("Access-Control-Allow-Methods", "POST, OPTIONS");
  res.set("Access-Control-Allow-Headers", "Content-Type, Authorization");

  if (req.method === "OPTIONS") {
    return res.status(204).send("");
  }

  if (req.method !== "POST") {
    return res.status(405).json({
      success: false,
      error: "Method not allowed. Use POST.",
    });
  }

  try {
    const body = (req.body && req.body.data) ? req.body.data : (req.body || {});
    const { email, otp, newPassword } = body;

    if (!email || !otp || !newPassword) {
      return res.status(400).json({
        success: false,
        error: "Missing required fields: email, otp, or newPassword.",
      });
    }

    const cleanEmail = email.toLowerCase().trim();
    const cleanOtp = otp.toString().trim();

    if (newPassword.length < 6) {
      return res.status(400).json({
        success: false,
        error: "Password must be at least 6 characters long.",
      });
    }

    // 1. Verify OTP in Firestore
    const otpDoc = await admin.firestore().collection("password_resets").doc(cleanEmail).get();
    if (!otpDoc.exists) {
      return res.status(404).json({
        success: false,
        error: "OTP reset request not found or expired.",
      });
    }

    const otpData = otpDoc.data();
    const nowMillis = Date.now();

    let expiresMillis = 0;
    if (otpData.expiresAt) {
      if (typeof otpData.expiresAt.toMillis === "function") {
        expiresMillis = otpData.expiresAt.toMillis();
      } else if (otpData.expiresAt instanceof Date) {
        expiresMillis = otpData.expiresAt.getTime();
      } else if (typeof otpData.expiresAt === "string") {
        expiresMillis = new Date(otpData.expiresAt).getTime();
      }
    }

    if (
      otpData.otp.toString().trim() !== cleanOtp ||
      !otpData.verified ||
      expiresMillis < nowMillis
    ) {
      return res.status(403).json({
        success: false,
        error: "Invalid or expired OTP verification token.",
      });
    }

    // 2. Fetch User UID by Email and Update Password in Firebase Auth
    let userRecord;
    try {
      userRecord = await admin.auth().getUserByEmail(cleanEmail);
    } catch (userErr) {
      if (userErr.code === "auth/user-not-found") {
        return res.status(404).json({
          success: false,
          error: "No Firebase Auth user account found with this email address.",
        });
      }
      throw userErr;
    }

    await admin.auth().updateUser(userRecord.uid, {
      password: newPassword,
    });

    // 3. Delete the used OTP record from Firestore
    try {
      await admin.firestore().collection("password_resets").doc(cleanEmail).delete();
    } catch (_) {}

    return res.status(200).json({
      result: {
        success: true,
        message: "Password updated successfully in Firebase Auth",
      },
      success: true,
      message: "Password updated successfully in Firebase Auth",
    });
  } catch (err) {
    console.error("updateUserPasswordWithOtp error:", err);
    return res.status(500).json({
      success: false,
      error: err.message || "Internal server error updating password.",
    });
  }
});

/**
 * Firestore Background Trigger: onNotificationCreated
 * Automatically fires whenever an Admin or system creates a document in `notifications/{notificationId}`.
 * Guarantees idempotent, single-delivery FCM dispatch and ignores empty or client-dispatched records.
 */
exports.onNotificationCreated = functions.firestore
  .document("notifications/{notificationId}")
  .onCreate(async (snap, context) => {
    const data = snap.data();
    if (!data) return null;

    // Skip if already dispatched by the client app, marked in-app-only, or already processed
    if (
      data.fcm_dispatched === true ||
      data.skip_fcm === true ||
      data.dispatch_source === "client_fcm_v1" ||
      data.dispatch_source === "in_app_only" ||
      data.status === "delivered" ||
      data.status === "client_dispatched" ||
      data.status === "sending" ||
      data.type === "question_received"
    ) {
      return null;
    }

    const title = String(data.title || data.title_en || data.titleEnglish || data.title_ur || "").trim();
    const body = String(data.body || data.body_en || data.bodyEnglish || data.body_ur || data.message || "").trim();

    // Never dispatch empty or placeholder notifications
    if (!title || !body) {
      console.warn(`Skipping empty notification doc ${context.params.notificationId}`);
      return null;
    }

    const target = String(data.target || data.targetTopic || "all_users").trim();
    const notificationType = String(data.type || "broadcast").trim();
    const directToken = data.fcm_token || data.token || data.fcmToken || null;
    const docId = String(context.params.notificationId || "").trim();

    // Atomically claim dispatch inside a Firestore transaction to prevent duplicate trigger executions
    const claimed = await admin.firestore().runTransaction(async (tx) => {
      const fresh = await tx.get(snap.ref);
      const freshData = fresh.data() || {};
      if (
        freshData.fcm_dispatched === true ||
        freshData.status === "delivered" ||
        freshData.status === "sending"
      ) {
        return false;
      }
      tx.update(snap.ref, {
        status: "sending",
        fcm_dispatched: true,
        dispatch_source: "cloud_function",
      });
      return true;
    });
    if (!claimed) return null;

    const isBroadcast =
      target === "all" ||
      target === "all_users" ||
      target === "broadcast" ||
      target === "active_today";

    const collapseId = docId.slice(0, 64);

    const payload = {
      notification: {
        title: title,
        body: body,
      },
      data: {
        click_action: "FLUTTER_NOTIFICATION_CLICK",
        id: docId,
        type: notificationType,
        title: title,
        body: body,
        route:
          notificationType === "question_answered" ||
          notificationType === "question_received"
            ? "/qna"
            : (notificationType === "event" ||
                notificationType === "event_announcement" ||
                notificationType === "event_update"
                ? "/events"
                : "/home"),
        questionId: String(data.question_id || data.questionId || ""),
        eventId: String(data.event_id || data.eventId || ""),
      },
      android: {
        priority: "high",
        notification: {
          channelId: "high_importance_channel",
          tag: collapseId || undefined,
          sound: "default",
          priority: "max",
          clickAction: "FLUTTER_NOTIFICATION_CLICK",
          defaultSound: true,
          defaultVibrateTimings: true,
        },
      },
      apns: {
        headers: collapseId ? { "apns-collapse-id": collapseId } : {},
        payload: {
          aps: {
            sound: "default",
            contentAvailable: true,
          },
        },
      },
    };

    // 1-to-1 Direct Token Target
    if (directToken) {
      payload.token = directToken;
    } else if (isBroadcast) {
      payload.topic = "all_users";
    } else {
      // User-specific topic fallback (user_<userId>)
      payload.topic = `user_${target}`;
    }

    try {
      const response = await admin.messaging().send(payload);
      console.log("Successfully sent FCM broadcast via Cloud Function:", response);
      return snap.ref.update({
        status: "delivered",
        fcmMessageId: response,
        delivered_at: admin.firestore.FieldValue.serverTimestamp(),
      });
    } catch (error) {
      console.error("Error sending FCM broadcast via Cloud Function:", error);
      return snap.ref.update({
        status: "failed",
        fcmError: error.message || String(error),
      });
    }
  });

// Single Firestore onCreate trigger exported (duplicate sendBroadcastNotification alias removed
// to avoid registering two competing triggers on notifications/{notificationId}).

/**
 * Firestore Trigger: onQuestionAnswered
 * Automatically sends targeted 1-to-1 push notification directly to the question author's FCM token
 * when an admin updates the question status to 'Answered'.
 */
exports.onQuestionAnswered = functions.firestore
  .document("user_questions/{questionId}")
  .onUpdate(async (change, context) => {
    const beforeData = change.before.data() || {};
    const afterData = change.after.data() || {};

    const wasAnswered = beforeData.status && beforeData.status.toLowerCase() === "answered";
    const isNowAnswered = afterData.status && afterData.status.toLowerCase() === "answered";

    // Only trigger when transitioned to Answered and not already dispatched by client
    if (wasAnswered || !isNowAnswered || afterData.answer_notification_sent === true) {
      return null;
    }

    const fcmToken = afterData.fcm_token || afterData.fcmToken;
    const userId = afterData.user_id || afterData.userId;

    if (!fcmToken && (!userId || userId === "guest")) {
      console.warn(`No FCM token or valid userId found for question ${context.params.questionId}. Skipping push notification.`);
      return null;
    }

    // Claim idempotently inside a transaction so concurrent triggers or client sends cannot duplicate
    const claimed = await admin.firestore().runTransaction(async (tx) => {
      const fresh = await tx.get(change.after.ref);
      const freshData = fresh.data() || {};
      if (freshData.answer_notification_sent === true) {
        return false;
      }
      tx.update(change.after.ref, { answer_notification_sent: true });
      return true;
    });
    if (!claimed) return null;

    const collapseId = `q_${context.params.questionId}`.slice(0, 64);

    const payload = {
      notification: {
        title: "آپ کے سوال کا جواب دے دیا گیا ہے / Question Answered",
        body: "علمائے کرام نے آپ کے سوال کا جواب فراہم کر دیا ہے۔ دیکھنے کے لیے ٹیپ کریں۔",
      },
      data: {
        click_action: "FLUTTER_NOTIFICATION_CLICK",
        id: collapseId,
        route: "/qna",
        questionId: context.params.questionId,
        type: "question_answered",
      },
      android: {
        priority: "high",
        notification: {
          channelId: "high_importance_channel",
          tag: collapseId,
          sound: "default",
          priority: "max",
          defaultSound: true,
          defaultVibrateTimings: true,
        },
      },
      apns: {
        headers: { "apns-collapse-id": collapseId },
        payload: {
          aps: {
            sound: "default",
            contentAvailable: true,
          },
        },
      },
    };

    if (fcmToken) {
      payload.token = fcmToken;
    } else {
      payload.topic = `user_${userId}`;
    }

    try {
      const response = await admin.messaging().send(payload);
      console.log(`1-to-1 FCM response notification sent for question ${context.params.questionId}:`, response);
      return response;
    } catch (error) {
      console.warn(`Targeted FCM delivery error for question ${context.params.questionId}:`, error);
      return null;
    }
  });

/**
 * HTTP Endpoint: sendFCMBroadcastHttp
 * Allows the Admin Panel to explicitly trigger an immediate FCM broadcast push to all_users topic
 * or direct user target without relying solely on Firestore listener delays.
 */
exports.sendFCMBroadcastHttp = functions.https.onRequest(async (req, res) => {
  res.set("Access-Control-Allow-Origin", "*");
  res.set("Access-Control-Allow-Methods", "POST, OPTIONS");
  res.set("Access-Control-Allow-Headers", "Content-Type, Authorization");

  if (req.method === "OPTIONS") {
    return res.status(204).send("");
  }

  try {
    const body = (req.body && req.body.data) ? req.body.data : (req.body || {});
    const { title, body: messageBody, target, fcmToken, type, questionId, eventId, route, id } = body;

    const resolvedTitle = String(title || "").trim();
    const resolvedBody = String(messageBody || "").trim();
    if (!resolvedTitle || !resolvedBody) {
      return res.status(400).json({
        success: false,
        error: "Both notification title and body are required.",
      });
    }

    const resolvedTarget = String(target || "all_users").trim();
    const resolvedRoute = route || (type === "question_answered" ? "/qna" : (type === "event" || type === "event_announcement" || type === "event_update" ? "/events" : "/home"));
    const collapseId = String(id || (questionId ? `q_${questionId}` : "")).trim().slice(0, 64);

    const payload = {
      notification: {
        title: resolvedTitle,
        body: resolvedBody,
      },
      data: {
        click_action: "FLUTTER_NOTIFICATION_CLICK",
        type: type || "broadcast",
        title: resolvedTitle,
        body: resolvedBody,
        route: resolvedRoute,
        id: collapseId,
        questionId: String(questionId || ""),
        eventId: String(eventId || ""),
      },
      android: {
        priority: "high",
        notification: {
          channelId: "high_importance_channel",
          tag: collapseId || undefined,
          sound: "default",
          priority: "max",
          clickAction: "FLUTTER_NOTIFICATION_CLICK",
          defaultSound: true,
          defaultVibrateTimings: true,
        },
      },
      apns: {
        headers: collapseId ? { "apns-collapse-id": collapseId } : {},
        payload: {
          aps: {
            sound: "default",
            contentAvailable: true,
          },
        },
      },
    };

    if (fcmToken) {
      payload.token = fcmToken;
    } else if (resolvedTarget === "all" || resolvedTarget === "all_users" || resolvedTarget === "broadcast") {
      payload.topic = "all_users";
    } else {
      payload.topic = `user_${resolvedTarget}`;
    }

    const response = await admin.messaging().send(payload);
    console.log("sendFCMBroadcastHttp successfully dispatched:", response);
    return res.status(200).json({ success: true, messageId: response });
  } catch (error) {
    console.error("sendFCMBroadcastHttp error:", error);
    return res.status(500).json({ success: false, error: error.message || "Failed to dispatch FCM" });
  }
});
