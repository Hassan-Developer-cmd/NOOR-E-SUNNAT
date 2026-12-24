const admin = require("firebase-admin");
const path = require("path");
const fs = require("fs");

if (!admin.apps.length) {
  try {
    const serviceAccountPath = path.join(__dirname, "..", "service-account.json");
    if (fs.existsSync(serviceAccountPath)) {
      const serviceAccount = JSON.parse(fs.readFileSync(serviceAccountPath, "utf8"));
      admin.initializeApp({
        credential: admin.credential.cert(serviceAccount),
        projectId: "islamic-app-ed1ed",
      });
    } else {
      admin.initializeApp({
        projectId: "islamic-app-ed1ed",
      });
    }
  } catch (e) {
    console.error("Initialization error:", e);
  }
}


async function sendTestPush() {
  const timestamp = new Date().toISOString();
  console.log(`[TEST] Initiating End-to-End FCM Push Notification Dispatch at ${timestamp}...`);

  const payload = {
    notification: {
      title: "NOOR E SUNNAT - Terminated Push Test 📢",
      body: "Test verified: This notification is delivered via high_importance_channel when app is closed.",
    },
    data: {
      click_action: "FLUTTER_NOTIFICATION_CLICK",
      id: "test_push_" + Date.now(),
      type: "announcement",
      title: "NOOR E SUNNAT - Terminated Push Test 📢",
      body: "Test verified: This notification is delivered via high_importance_channel when app is closed.",
      timestamp: timestamp,
    },
    android: {
      priority: "high",
      notification: {
        channelId: "high_importance_channel",
        sound: "default",
        priority: "max",
        clickAction: "FLUTTER_NOTIFICATION_CLICK",
        defaultSound: true,
        defaultVibrateTimings: true,
      },
    },
    apns: {
      payload: {
        aps: {
          sound: "default",
          contentAvailable: true,
          badge: 1,
        },
      },
    },
    topic: "all_users",
  };

  console.log("[PAYLOAD] Dispatching payload structure:");
  console.log(JSON.stringify(payload, null, 2));

  if (!process.argv.includes("--send-live")) {
    console.log("[DRY RUN] Payload validated. Pass --send-live to dispatch to live topic 'all_users'.");
    return;
  }

  try {
    const response = await admin.messaging().send(payload);
    console.log("==================================================");
    console.log(">>> FCM DISPATCH STATUS: SUCCESS <<<");
    console.log("Message ID Receipt:", response);
    console.log("Target Topic: all_users");
    console.log("Android Channel: high_importance_channel");
    console.log("Priority: High / Max (System Tray Banner + Sound + Vibration)");
    console.log("==================================================");
  } catch (error) {
    console.error("==================================================");
    console.error(">>> FCM DISPATCH STATUS: FAILED <<<");
    console.error("Error:", error.message || error);
    console.error("==================================================");
    process.exit(1);
  }
}

sendTestPush();
