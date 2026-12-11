/**
 * Human labels, help text and layout for every settings group. The API sends each group's JSON
 * schema (pydantic is the source of truth); this file only makes it read like a product.
 * Unknown fields still render — labels fall back to a humanised key.
 */
export interface FieldMeta {
  label?: string;
  help?: string;
  placeholder?: string;
  /** money in minor units of the store currency */
  money?: boolean;
  /** render as multi-line text */
  multiline?: boolean;
  /** bytes → shown in MB */
  bytes?: boolean;
  /** JSON editor (map styles etc.) */
  json?: boolean;
  hidden?: boolean;
  /** values for enums: label per option */
  options?: Record<string, string>;
  suffix?: string;
}

export interface LayoutSection {
  title: string;
  description?: string;
  fields: string[];
  /** Only shown while `field` holds one of `equals` (e.g. provider-specific credentials). */
  showWhen?: { field: string; equals: string[] };
  /** Numbered setup checklist shown above the fields. */
  steps?: string[];
  /** A read-only value to copy into the provider console; `{field}` placeholders are filled from the form. */
  copy?: { label: string; template: string; help?: string; missing?: string };
}

export interface GroupMeta {
  title: string;
  description: string;
  section: 'Integrations' | 'Store' | 'Delivery' | 'Content';
  /** Ordered field groups; fields not listed land in "More". */
  layout?: LayoutSection[];
  fields?: Record<string, FieldMeta>;
  test?: { label: string; inputs?: { key: string; label: string; placeholder?: string; help?: string }[] };
}

export const SETTINGS_META: Record<string, GroupMeta> = {
  legal: {
    title: 'Legal',
    section: 'Content',
    description: 'Privacy Policy, Terms, Rider terms, Delivery & returns and the cookie notice: the public pages on the web shop and the links in both apps. English and Swahili, versioned. Drafts until a lawyer in Tanzania has reviewed them.',
  },
  'storage.s3': {
    title: 'Media storage',
    section: 'Integrations',
    description: 'All product images, videos and audio live in a private S3 bucket and are served through your CDN.',
    layout: [
      { title: 'Bucket', fields: ['provider', 'bucket', 'region', 'endpoint', 'forcePathStyle', 'keyPrefix'] },
      { title: 'Credentials', description: 'An IAM user limited to this bucket (see docs/CONFIGURATION.md for the policy).', fields: ['accessKeyId', 'secretAccessKey'] },
      { title: 'Delivery', fields: ['cdnBaseUrl', 'presignTtlSeconds'] },
      { title: 'Upload limits', fields: ['maxImageBytes', 'maxVideoBytes', 'maxAudioBytes'] },
    ],
    fields: {
      provider: { label: 'Provider', options: { aws: 'Amazon S3', s3_compatible: 'S3-compatible (MinIO, R2, RustFS…)' } },
      bucket: { label: 'Bucket name', placeholder: 'smartwear-media' },
      region: { label: 'Region', placeholder: 'eu-west-1' },
      endpoint: { label: 'Custom endpoint', help: 'Only for S3-compatible storage. Leave empty for AWS.', placeholder: 'https://…' },
      forcePathStyle: { label: 'Path-style URLs', help: 'Needed by most S3-compatible servers.' },
      keyPrefix: { label: 'Key prefix', help: 'Folder all store objects are stored under.' },
      accessKeyId: { label: 'Access key ID' },
      secretAccessKey: { label: 'Secret access key' },
      cdnBaseUrl: { label: 'CloudFront / CDN URL', help: 'Public files are served from here. Leave empty to use short-lived signed links.', placeholder: 'https://d123.cloudfront.net' },
      presignTtlSeconds: { label: 'Signed link lifetime', suffix: 'seconds' },
      maxImageBytes: { label: 'Max image size', bytes: true, suffix: 'MB' },
      maxVideoBytes: { label: 'Max video size', bytes: true, suffix: 'MB' },
      maxAudioBytes: { label: 'Max audio size', bytes: true, suffix: 'MB' },
    },
    test: { label: 'Puts, reads and deletes a test object, checks browser-upload CORS and that the CDN resolves.' },
  },
  'sms.beem': {
    title: 'SMS & OTP — Beem',
    section: 'Integrations',
    description: 'Sign-in codes, rider invites and SMS campaigns are sent through Beem Africa.',
    layout: [
      { title: 'Account', fields: ['apiKey', 'secretKey', 'senderId', 'useStaging'] },
      { title: 'One-time codes', fields: ['otpMode', 'otpAppId', 'otpTemplate', 'androidAppHash'] },
      { title: 'Messages', fields: ['riderInviteTemplate'] },
    ],
    fields: {
      apiKey: { label: 'API key' },
      secretKey: { label: 'Secret key' },
      senderId: { label: 'Sender ID', help: 'Your approved sender name (max 11 characters), e.g. SMARTWEAR.' },
      useStaging: { label: 'Use Beem sandbox' },
      otpMode: { label: 'Code delivery', options: { beem_sms: 'SmartWear generates the code, Beem SMS delivers it', beem_otp: 'Beem OTP service (request/verify with an App ID)' } },
      otpAppId: { label: 'Beem OTP App ID', help: 'Only for the Beem OTP service.' },
      otpTemplate: { label: 'Code message', multiline: true, help: 'Variables: {{code}}, {{minutes}}, {{appHash}} (keep {{appHash}} on its own last line so Android can auto-fill).' },
      androidAppHash: { label: 'Android app hash', help: '11-character hash for the SMS Retriever API (from your release signing key).' },
      riderInviteTemplate: { label: 'Rider invite', multiline: true, help: 'Variables: {{name}}, {{appLink}}.' },
    },
    test: { label: 'Checks your Beem balance, then optionally sends a test SMS.', inputs: [{ key: 'testPhone', label: 'Send a test SMS to', placeholder: '+255 7XX XXX XXX', help: 'Optional.' }, { key: 'testMessage', label: 'Test message', placeholder: 'Leave blank to send an automatic test message', help: 'Optional. Sent as plain text: emoji and special characters are removed.' }] },
  },
  auth: {
    title: 'Sign-in & sessions',
    section: 'Integrations',
    description: 'Google Sign-In client IDs, phone code rules and session lifetimes.',
    layout: [
      { title: 'Google Sign-In', description: 'From Google Cloud → APIs & Services → Credentials. The app fetches the web client ID at launch.', fields: ['googleWebClientId', 'googleIosClientId', 'googleAndroidClientId'] },
      { title: 'Phone codes', fields: ['otpLength', 'otpExpiryMinutes', 'otpMaxAttempts', 'otpResendCooldownSeconds', 'otpMaxPerPhonePerHour', 'otpMaxPerDevicePerHour', 'otpMaxPerIpPerHour'] },
      { title: 'Phone numbers', fields: ['defaultCountry', 'defaultDialCode', 'requirePhoneForCheckout'] },
      { title: 'Sessions', fields: ['accessTokenTtlMinutes', 'refreshTokenTtlDays', 'adminSessionHours'] },
    ],
    fields: {
      googleWebClientId: { label: 'Web client ID', placeholder: '…apps.googleusercontent.com' },
      googleIosClientId: { label: 'iOS client ID' },
      googleAndroidClientId: { label: 'Android client ID' },
      otpLength: { label: 'Code length', suffix: 'digits' },
      otpExpiryMinutes: { label: 'Code expires after', suffix: 'minutes' },
      otpMaxAttempts: { label: 'Wrong attempts allowed' },
      otpResendCooldownSeconds: { label: 'Resend countdown', suffix: 'seconds' },
      otpMaxPerPhonePerHour: { label: 'Codes per phone / hour' },
      otpMaxPerDevicePerHour: { label: 'Codes per device / hour' },
      otpMaxPerIpPerHour: { label: 'Codes per IP / hour' },
      defaultCountry: { label: 'Default country', help: 'ISO code, e.g. TZ.' },
      defaultDialCode: { label: 'Default dial code' },
      requirePhoneForCheckout: { label: 'Ask Google users for a phone at first checkout', help: 'Riders need a number to call.' },
      accessTokenTtlMinutes: { label: 'App access token', suffix: 'minutes' },
      refreshTokenTtlDays: { label: 'App stays signed in for', suffix: 'days', help: 'Counted from the last time the app was used — active users never have to sign in again.' },
      adminSessionHours: { label: 'Admin session', suffix: 'hours' },
      jwtSecret: { hidden: true },
    },
    test: { label: 'Validates the client ID format and, if you paste one, verifies a Google ID token.', inputs: [{ key: 'idToken', label: 'Test ID token', placeholder: 'eyJhbGciOi…', help: 'Optional — from a test sign-in.' }] },
  },
  'maps.google': {
    title: 'Google Maps Platform',
    section: 'Integrations',
    description: 'Place search, geocoding and routes are proxied through the API with this server key. The app binary only holds a display-only key.',
    layout: [
      { title: 'Provider', description: 'Simulation works with no key: real Dar es Salaam places, believable routes, nothing billed. Add the server key, save, then Test connection — when every check passes the provider switches to Google by itself.', fields: ['provider'] },
      { title: 'Keys', fields: ['serverApiKey', 'browserApiKey', 'mapId'] },
      { title: 'Search & routing', fields: ['regionCode', 'language', 'autocompleteRadiusMeters', 'routesTravelMode', 'routeCacheSeconds'] },
      { title: 'Map style', description: 'Google map style JSON for light and dark — the minimal silver look by default.', fields: ['mapStyleLight', 'mapStyleDark'] },
    ],
    fields: {
      provider: { label: 'Maps provider', options: { simulation: 'Simulation — fake places and straight-ish routes (no key)', google: 'Google Maps Platform' } },
      serverApiKey: { label: 'Server API key', help: 'Restrict to Places API (New), Geocoding API and Routes API, by server IP.' },
      browserApiKey: { label: 'Admin map key', help: 'Maps JavaScript API, restricted to your admin domain.' },
      mapId: { label: 'Map ID', help: 'Brand styling for admin maps. Without it the admin uses Google’s demo Map ID (default Google colours). In Cloud Console → Map management, create a JavaScript vector Map ID and attach a style made from the Light/Dark JSON below.' },
      regionCode: { label: 'Region bias' },
      language: { label: 'Result language' },
      autocompleteRadiusMeters: { label: 'Search bias radius', suffix: 'metres' },
      routesTravelMode: { label: 'Rider travel mode', options: { TWO_WHEELER: 'Motorbike', DRIVE: 'Car', BICYCLE: 'Bicycle', WALK: 'On foot' } },
      routeCacheSeconds: { label: 'Route cache', suffix: 'seconds' },
      mapStyleLight: { label: 'Light style JSON', json: true },
      mapStyleDark: { label: 'Dark style JSON', json: true },
    },
    test: { label: 'Makes a Geocoding, Places Autocomplete and Routes call and reports which APIs are enabled. Passing switches the provider from simulation to Google.' },
  },
  push: {
    title: 'Push notifications',
    section: 'Integrations',
    description: 'Order milestones, rider alerts and campaigns. The Room Of Jeans apps receive push through Firebase Cloud Messaging on Android and iPhone.',
    layout: [
      { title: 'Sending', description: 'Sandbox sends nothing: every notification is written to Marketing → Push outbox with a phone preview, so campaigns, product pushes and delivery alerts can be checked before real credentials exist. Paste the Firebase JSON below and press Test connection — when it passes, sending switches to Live by itself.', fields: ['provider'] },
      { title: 'Firebase Cloud Messaging', description: 'Firebase console → Project settings → Service accounts → Generate new private key. Paste the whole JSON file. For iPhones, also upload your APNs auth key in Firebase (Cloud Messaging tab).', fields: ['fcmServiceAccountJson'] },
      { title: 'Direct APNs (older iPhone builds)', description: 'Only for iPhone builds that registered direct-APNs tokens. Current apps use Firebase for iPhone too. Devices from old Expo builds are skipped until they reopen the app.', fields: ['apnsKeyP8', 'apnsKeyId', 'apnsTeamId', 'apnsBundleId', 'apnsSandbox'] },
      { title: 'Marketing', description: 'For campaigns and product pushes only — order, delivery, chat and call alerts always go out. People who switched off offers never get marketing pushes.', fields: ['quietHoursEnabled', 'quietHoursStart', 'quietHoursEnd', 'timezone', 'marketingMaxPerDay', 'marketingMaxPerWeek'] },
    ],
    fields: {
      provider: { label: 'Mode', options: { sandbox: 'Sandbox — write to the Push outbox, send nothing', fcm_apns: 'Live — Firebase Cloud Messaging (+ direct APNs for older iPhones)' } },
      fcmServiceAccountJson: { label: 'FCM service account JSON', multiline: true },
      apnsKeyP8: { label: 'APNs key (.p8)', multiline: true },
      apnsKeyId: { label: 'APNs key ID' },
      apnsTeamId: { label: 'Apple team ID' },
      apnsBundleId: { label: 'Bundle ID' },
      apnsSandbox: { label: 'APNs sandbox' },
      quietHoursEnabled: { label: 'Quiet hours', help: 'A push due inside them waits until they end.' },
      quietHoursStart: { label: 'From', placeholder: '21:00' },
      quietHoursEnd: { label: 'Until', placeholder: '08:00' },
      timezone: { label: 'Time zone', placeholder: 'Africa/Dar_es_Salaam' },
      marketingMaxPerDay: { label: 'At most', suffix: 'a day per person (0 = no limit)' },
      marketingMaxPerWeek: { label: 'At most', suffix: 'a week per person (0 = no limit)' },
    },
    test: { label: 'Checks the Firebase service account (and APNs key, if set) with Google and Apple without a device. Passing switches Sandbox to Live; your own devices then get a test push.' },
  },
  calls: {
    title: 'In-app calls',
    section: 'Integrations',
    description: 'Voice calls between the customer, the rider and Room Of Jeans about an active order — free over data or Wi-Fi. Every call button also offers a normal phone call, and when calls are disabled it opens the phone’s dialer straight away. Every call is logged on the order.',
    layout: [
      { title: 'Provider', description: 'LiveKit (cloud or self-hosted) carries the audio. Calls stay Disabled until you paste the project URL, API key and secret and Test connection passes.', fields: ['provider'] },
      { title: 'LiveKit project', description: 'LiveKit Cloud → your project → Settings → Keys: create a key, then paste the WebSocket URL (wss://…livekit.cloud), the key and the secret.', fields: ['apiUrl', 'apiKey', 'apiSecret', 'regionHint'] },
      { title: 'Ringing', fields: ['ringTimeoutSeconds', 'tokenTtlMinutes'] },
    ],
    fields: {
      provider: { label: 'Calls', options: { disabled: 'Disabled — call buttons open the phone’s dialer', livekit: 'LiveKit — in-app voice calls', agora: 'Agora (not available yet)' } },
      apiUrl: { label: 'Project URL', placeholder: 'wss://your-project.livekit.cloud' },
      apiKey: { label: 'API key' },
      apiSecret: { label: 'API secret' },
      regionHint: { label: 'Region hint', help: 'Optional. Shown to the apps; LiveKit Cloud picks the nearest edge by itself.', placeholder: 'eu-central' },
      ringTimeoutSeconds: { label: 'Ring for', suffix: 'seconds before it counts as missed' },
      tokenTtlMinutes: { label: 'Call tokens last', suffix: 'minutes' },
    },
    test: { label: 'Creates a test room on your LiveKit project and deletes it again.' },
  },
  payments: {
    title: 'Payments',
    section: 'Integrations',
    description: 'Cash on delivery and mobile money — M-Pesa, Airtel Money, Mixx by Yas and Halotel — collected by USSD push through Snippe.',
    layout: [
      { title: 'Cash on delivery', fields: ['cashOnDeliveryEnabled', 'cashOnDeliveryMaxAmount'] },
      { title: 'Mobile money', description: 'The shopper approves a USSD prompt on their phone; the order confirms itself the moment the provider reports the payment.', fields: ['mobileMoneyProvider', 'publicApiBaseUrl'] },
      {
        title: 'Snippe',
        description: 'Collections in TZS from 500 upwards. Payments expire after 4 hours if not approved.',
        showWhen: { field: 'mobileMoneyProvider', equals: ['snippe'] },
        steps: [
          'In the Snippe dashboard open Settings → API Keys → Create API Key with the collection:read and collection:create scopes. The key starts with snp_ and is shown once.',
          'Copy Settings → Webhook Secret from the same dashboard. Every payment result is signed with it (HMAC-SHA256); unsigned or forged results are rejected.',
          'Paste both below, save, then press Test connection — it reads your Snippe balance.',
        ],
        copy: { label: 'Webhook URL', template: '{publicApiBaseUrl}/v1/webhooks/snippe', help: 'Sent with every payment request, so Snippe needs no extra setup. It must be public HTTPS.', missing: 'Set the public API URL above first.' },
        fields: ['snippeApiKey', 'snippeWebhookSecret', 'snippeBaseUrl'],
      },
      {
        title: 'Rider payouts',
        description: 'Pay riders their delivery earnings from Admin → Rider payouts. With Snippe, money goes straight to the rider\'s M-Pesa, Airtel Money, Mixx by Yas or HaloPesa wallet; otherwise you record cash or bank payments by hand.',
        steps: [
          'For Snippe payouts, edit the same API key in the Snippe dashboard and add the disbursement:read and disbursement:create scopes.',
          'Keep enough balance in your Snippe wallet — payouts are taken from collections. Failed payouts are refunded to it automatically.',
        ],
        fields: ['riderPayoutsProvider', 'riderPayoutMinimum', 'riderPayoutNarration'],
      },
      {
        title: 'Beem Checkout',
        showWhen: { field: 'mobileMoneyProvider', equals: ['beem_checkout'] },
        copy: { label: 'Callback URL', template: '{publicApiBaseUrl}/v1/webhooks/beem/checkout', missing: 'Set the public API URL above first.' },
        fields: ['beemCheckoutApiKey', 'beemCheckoutSecretKey', 'beemCheckoutCallbackSecret', 'beemCheckoutReferencePrefix'],
      },
    ],
    fields: {
      cashOnDeliveryEnabled: { label: 'Accept cash on delivery' },
      cashOnDeliveryMaxAmount: { label: 'Cash limit per order', money: true, help: 'Leave empty for no limit.' },
      mobileMoneyProvider: { label: 'Mobile money provider', options: { none: 'Off', snippe: 'Snippe — M-Pesa, Airtel Money, Mixx by Yas, Halotel', beem_checkout: 'Beem Checkout (legacy)' } },
      snippeApiKey: { label: 'API key', placeholder: 'snp_…', help: 'Needs the collection:read and collection:create scopes.' },
      snippeWebhookSecret: { label: 'Webhook secret', help: 'Snippe → Settings → Webhook Secret. Rotating it there stops the old one immediately — paste the new one here straight away.' },
      snippeBaseUrl: { label: 'API base URL', help: 'Leave as https://api.snippe.sh unless Snippe support gives you another.' },
      beemCheckoutApiKey: { label: 'Checkout API key' },
      beemCheckoutSecretKey: { label: 'Checkout secret key' },
      beemCheckoutCallbackSecret: { label: 'Callback secure token', help: 'Beem sends it in the beem-secure-token header; callbacks without it are rejected.' },
      beemCheckoutReferencePrefix: { label: 'Reference prefix', help: 'Leave empty to use the order number prefix (Settings → Orders). References already issued keep working.', placeholder: 'RJ' },
      publicApiBaseUrl: { label: 'Public API URL', help: 'The internet address of this API. Payment providers post results to it.', placeholder: 'https://api.smartwear.co.tz' },
      cardProvider: { hidden: true },
      riderPayoutsProvider: { label: 'Pay riders by', options: { manual: 'Recording them by hand', snippe: 'Snippe mobile-money payouts' } },
      riderPayoutMinimum: { label: 'Smallest payout', money: true, help: 'Snippe payouts below this are refused, to keep fees in proportion.' },
      riderPayoutNarration: { label: 'Payout description', help: 'Shown on the rider\'s mobile-money statement.' },
    },
    test: { label: 'Checks the API key against your Snippe balance, the webhook secret, the public webhook URL and (if on) the payout scope.' },
  },
  'delivery.pricing': {
    title: 'Delivery fees',
    section: 'Delivery',
    description: 'How the delivery fee is calculated from the distance to the nearest store that has the items. Zone overrides are drawn on the map under Delivery zones.',
    layout: [
      { title: 'Formula', fields: ['baseFee', 'perKm', 'includedMeters', 'minimumFee', 'roundTo', 'freeDeliveryThreshold', 'maxDistanceMeters'] },
      { title: 'Delivery options', description: 'Shown as cards at checkout.', fields: ['options'] },
      { title: 'Peak hours', fields: ['peakWindows'] },
      { title: 'Rider earnings', fields: ['riderEarning'] },
    ],
    fields: {
      baseFee: { label: 'Base fee', money: true },
      perKm: { label: 'Per km', money: true },
      includedMeters: { label: 'Included distance', suffix: 'metres' },
      minimumFee: { label: 'Minimum fee', money: true },
      roundTo: { label: 'Round to nearest', money: true },
      freeDeliveryThreshold: { label: 'Free delivery over', money: true, help: 'Leave empty to always charge.' },
      maxDistanceMeters: { label: 'Furthest delivery', suffix: 'metres' },
      currency: { hidden: true },
      feeMultiplier: { label: 'Fee multiplier', suffix: '×' },
      surcharge: { label: 'Surcharge', money: true },
      etaMinMinutes: { label: 'ETA from', suffix: 'min' },
      etaMaxMinutes: { label: 'ETA to', suffix: 'min' },
      multiplier: { label: 'Multiplier', suffix: '×' },
      shareOfFeeBps: { label: 'Share of delivery fee', help: 'Basis points (10000 = 100%). 0 uses the formula above.' },
    },
  },
  'delivery.dispatch': {
    title: 'Dispatch rules',
    section: 'Delivery',
    description: 'How orders find a rider: who is offered first, how long they have, and how far the search widens.',
    layout: [
      { title: 'Mode', fields: ['mode', 'strategy', 'batchSize', 'offerTimeoutSeconds'] },
      { title: 'Search radius', fields: ['initialRadiusMeters', 'radiusStepMeters', 'maxRadiusMeters', 'maxRounds', 'noRiderAlertMinutes'] },
      { title: 'Eligibility', fields: ['eligibleVehicleTypes', 'maxConcurrentJobsPerRider', 'heartbeatTtlSeconds', 'workingHours'] },
      { title: 'Start and arrival', description: 'The rider presses Start near the store — the customer sees them live from then on. The server marks the order arrived when the rider stays within the radius for the dwell time.', fields: ['startRequiresNearStore', 'startMaxDistanceFromStoreMeters', 'arrivalRadiusMeters', 'arrivalDwellSeconds'] },
      { title: 'Completing a delivery', fields: ['deliveryPinEnabled', 'deliveryPinLength', 'proofPhotoRequired', 'codRequiresCashConfirm'] },
      { title: 'Live operations problems', description: 'When an order moves to the Problems queue (with a sound). "No rider" uses the alert time above.', fields: ['problemStuckMinutes', 'problemRiderSilentMinutes', 'problemEtaGraceMinutes'] },
      { title: 'Rider app', fields: ['assignmentSound', 'locationIntervalMovingSeconds', 'locationIntervalIdleSeconds', 'chatReadOnlyAfterHours'] },
      { title: 'Ranking weights', fields: ['weights'] },
    ],
    fields: {
      mode: { label: 'Dispatch mode', options: { manual: 'Manual — a dispatcher assigns (new orders wait in “To assign”)', auto: 'Automatic — offered to nearby riders', hybrid: 'Automatic with dispatcher override' } },
      strategy: { label: 'Offer strategy', options: { sequential: 'One rider at a time (nearest first)', batch: 'Several riders at once — first to accept wins' } },
      batchSize: { label: 'Riders per batch' },
      offerTimeoutSeconds: { label: 'Time to accept', suffix: 'seconds' },
      initialRadiusMeters: { label: 'Start searching within', suffix: 'metres' },
      radiusStepMeters: { label: 'Widen by', suffix: 'metres per round' },
      maxRadiusMeters: { label: 'Never search beyond', suffix: 'metres' },
      maxRounds: { label: 'Rounds before alerting' },
      noRiderAlertMinutes: { label: 'Alert dispatchers after', suffix: 'minutes' },
      problemStuckMinutes: { label: 'Stuck when no step for', suffix: 'minutes', help: 'Assigned, at the store or picked up without moving on.' },
      problemRiderSilentMinutes: { label: 'Rider offline after', suffix: 'minutes without location', help: 'Only for riders holding a delivery.' },
      problemEtaGraceMinutes: { label: 'ETA blown after', suffix: 'minutes past the promise' },
      eligibleVehicleTypes: { label: 'Vehicles allowed', options: { MOTORBIKE: 'Motorbike', BICYCLE: 'Bicycle', CAR: 'Car', ON_FOOT: 'On foot' } },
      maxConcurrentJobsPerRider: { label: 'Orders per rider at once' },
      heartbeatTtlSeconds: { label: 'Treat rider as offline after', suffix: 'seconds without location' },
      deliveryPinEnabled: { label: 'Require a delivery PIN', help: 'The customer reads a code to the rider at the door.' },
      deliveryPinLength: { label: 'PIN length', suffix: 'digits' },
      startRequiresNearStore: { label: 'Start only near the store', help: 'Riders need a recent location within the distance below to press Start.' },
      startMaxDistanceFromStoreMeters: { label: 'Start within', suffix: 'metres of the store' },
      arrivalRadiusMeters: { label: 'Arrived within', suffix: 'metres of the customer', help: 'GPS accuracy (up to 30 m) is taken into account, so a jumpy fix never arrives early.' },
      arrivalDwellSeconds: { label: 'For at least', suffix: 'seconds' },
      proofPhotoRequired: { label: 'Require a photo at the door' },
      codRequiresCashConfirm: { label: 'Pay on delivery: rider confirms the cash', help: 'The rider ticks “Cash collected” before completing.' },
      assignmentSound: { label: 'Play a sound on a new assignment', help: 'Which sound: Settings → Rider app.' },
      locationIntervalMovingSeconds: { label: 'Location every', suffix: 'seconds while moving' },
      locationIntervalIdleSeconds: { label: 'Location every', suffix: 'seconds while stopped' },
      chatReadOnlyAfterHours: { label: 'Order chat closes', suffix: 'hours after delivery' },
    },
  },
  riderApp: {
    title: 'Rider app',
    section: 'Delivery',
    description: 'Room Of Jeans Rider is a separate app with its own store listing. These links power the “Get the Rider app” pages in the shopping app and on the website.',
    layout: [
      { title: 'Store listings', fields: ['playStoreUrl', 'appStoreUrl'] },
      { title: 'Versions', description: 'Riders on a build older than the minimum see a full-screen “Update the app” page until they update.', fields: ['minVersion', 'latestVersion'] },
      { title: 'Assignments', description: 'Turn the sound on or off in Dispatch rules → Rider app.', fields: ['assignmentSound'] },
      { title: 'Support', fields: ['supportPhone'] },
    ],
    fields: {
      playStoreUrl: { label: 'Google Play link' },
      appStoreUrl: { label: 'App Store link', help: 'Leave empty until the iPhone app is published.' },
      minVersion: { label: 'Minimum version', placeholder: '1.0.0' },
      latestVersion: { label: 'Latest version', placeholder: '1.0.0' },
      assignmentSound: { label: 'Assignment sound', options: { chime: 'Chime', bell: 'Bell', horn: 'Scooter horn' } },
      supportPhone: { label: 'Rider support phone', help: 'Shown to riders waiting for approval and to numbers that aren\'t registered.', placeholder: '+255…' },
    },
  },
  commerce: {
    title: 'Orders',
    section: 'Store',
    description: 'How orders are numbered for customers, riders and receipts.',
    layout: [
      {
        title: 'Order numbers',
        description: 'Only orders placed after a change use the new prefix. Existing orders keep their number, and old numbers (for example SW-7K3M-Q9) are still found by search, support and payments — with either prefix.',
        fields: ['orderNumberPrefix'],
      },
    ],
    fields: {
      orderNumberPrefix: { label: 'Order number prefix', help: '1–6 capital letters. RJ → RJ-7K3M-Q9.', placeholder: 'RJ' },
    },
  },
  checkout: {
    title: 'Checkout',
    section: 'Store',
    description: 'Checkout has no forms by default. Add optional fields here only if you need them.',
    layout: [
      {
        title: 'Delivery location',
        description: 'How shoppers tell you where to deliver. The app reads this before it shows any map, so a change applies on the next checkout.',
        fields: ['locationMode'],
      },
      {
        title: 'Detecting the location',
        description: 'Map mode: the app takes a quick fix, then refines it. A fix at the auto-confirm accuracy or better fills the address on its own (the shopper can still edit it). A worse fix opens the drag-the-map pin with an accuracy ring.',
        fields: ['autoConfirmAccuracyMeters', 'locateTargetAccuracyMeters', 'locateTimeoutSeconds', 'savedPlaceNearMeters'],
        showWhen: { field: 'locationMode', equals: ['automatic'] },
      },
      {
        title: 'Manual location form',
        description: 'Shown instead of the map. The app still detects the location quietly when the shopper allows it, but never requires it.',
        fields: ['manualDetailFields', 'manualDeliveryFee'],
        showWhen: { field: 'locationMode', equals: ['manual'] },
      },
      { title: 'Behaviour', fields: ['slideToConfirm', 'minOrderAmount', 'prepTimeMinutes', 'showDeliveryEstimateOnPdp', 'allowGuestCheckout'] },
      {
        title: 'Promo codes',
        description: 'A visible code box sends shoppers off to hunt for codes. Share promo links instead (Marketing → Promos): they apply the code on their own.',
        fields: ['promoCodeEntry'],
      },
      { title: 'Extra fields', description: 'Shown collapsed and optional unless marked required.', fields: ['extraFields'] },
    ],
    fields: {
      autoConfirmAccuracyMeters: { label: 'Auto-confirm at (m)', help: 'GPS accuracy needed to confirm the address without asking. Default 50 m.' },
      locateTargetAccuracyMeters: { label: 'Refine until (m)', help: 'Stop refining once the fix is this accurate. Default 30 m.' },
      locateTimeoutSeconds: { label: 'Refine for at most (s)', help: 'Default 8 s.' },
      savedPlaceNearMeters: { label: 'Offer saved places within (m)', help: 'Home or Work this close to the fix is suggested first. 0 = never.' },
      locationMode: {
        label: 'Delivery location',
        options: { automatic: 'Automatic (map) — pin on a map, GPS', manual: 'Manual (form) — no map, written location + instructions' },
        help: 'Automatic gives riders an exact pin and distance-based fees. Manual suits areas with poor maps or GPS: riders read the details and call the customer.',
      },
      manualDetailFields: { label: 'Form fields', help: 'Labels in English and Swahili, and whether each field is required.' },
      location: { label: 'Location field' },
      notes: { label: 'Instructions field' },
      manualDeliveryFee: { label: 'Fee when there is no GPS', money: true, help: 'Leave empty to charge the base fee from Delivery pricing.' },
      slideToConfirm: { label: 'Slide to place order', help: 'Instead of a tap — prevents accidental orders.' },
      minOrderAmount: { label: 'Minimum order', money: true },
      prepTimeMinutes: { label: 'Store preparation time', suffix: 'minutes' },
      showDeliveryEstimateOnPdp: { label: 'Show “Arrives today by…” on product pages' },
      allowGuestCheckout: { label: 'Allow checkout without an account' },
      promoCodeEntry: {
        label: 'Where customers can type a promo code',
        options: { hidden: 'Nowhere — codes arrive by link (recommended)', bag: 'In the Bag', checkout: 'In Checkout, behind “Have a code?”' },
        help: 'Applied promos always show in the summary, and promo links (/bag?promo=CODE) always work.',
      },
    },
  },
  'pricing.wholesale': {
    title: 'Retail & wholesale pricing',
    section: 'Store',
    description: 'Who sees bulk prices, how they apply, and how prices are rounded and taxed.',
    fields: {
      visibility: { label: 'Who sees wholesale prices', options: { everyone: 'Everyone', approved_only: 'Approved wholesale accounts only', hidden: 'Nobody (hidden)' } },
      autoTiersForRetail: { label: 'Apply bulk tiers automatically by quantity', help: 'Retail customers who add enough units get the tier price.' },
      rounding: { label: 'Rounding', options: { none: 'None', nearest_10: 'Nearest 10', nearest_50: 'Nearest 50', nearest_100: 'Nearest 100', nearest_500: 'Nearest 500', nearest_1000: 'Nearest 1,000', up_100: 'Up to 100', down_100: 'Down to 100' } },
      taxInclusive: { label: 'Prices include tax' },
      taxRateBps: { label: 'Tax rate', help: 'Basis points (1800 = 18% VAT).' },
      currency: { label: 'Store currency' },
    },
  },
  branding: {
    title: 'Business & branding',
    section: 'Store',
    description: 'Store name, contact details and links the apps show.',
    fields: {
      storeName: { label: 'Store name' },
      tagline: { label: 'Tagline (English)' },
      taglineSw: { label: 'Tagline (Swahili)' },
      supportPhone: { label: 'Support phone' },
      supportEmail: { label: 'Support email' },
      supportWhatsApp: { label: 'WhatsApp' },
      // Brand version and its media overrides have their own panel (components/settings/brand-version.tsx).
      brandVersion: { hidden: true },
      brandIntroMediaId: { hidden: true },
      brandLoaderMediaId: { hidden: true },
      brandLogoMediaId: { hidden: true },
      logoMediaId: { hidden: true },
      welcomeVideoMediaId: { hidden: true },
      welcomeImageMediaId: { hidden: true },
      accentLight: { label: 'Accent (light)', help: 'Within the champagne family only.' },
      accentDark: { label: 'Accent (dark)' },
    },
  },
  features: {
    title: 'Feature flags',
    section: 'Store',
    description: 'Switch app features on and off instantly — no release needed.',
    fields: {
      guestBrowsing: { label: 'Browse without signing in' },
      looksFeed: { label: 'Discover / Looks feed' },
      stories: { label: 'Stories row' },
      wishlistBoards: { label: 'Wishlist boards' },
      loyalty: { label: 'Loyalty points' },
      reviews: { label: 'Product reviews' },
      returns: { label: 'Return & exchange requests' },
      chatSupport: { label: 'In-app support chat' },
      wholesaleApplications: { label: 'Wholesale applications' },
      styleQuiz: { label: 'Style quiz for new customers' },
      shareTracking: { label: 'Share live tracking link' },
      minAppVersionIos: { label: 'Minimum iOS version' },
      minAppVersionAndroid: { label: 'Minimum Android version' },
      maintenanceMode: { label: 'Maintenance mode', help: 'The app shows a calm “back soon” screen.' },
      maintenanceMessage: { label: 'Maintenance message', multiline: true },
    },
  },
  media: {
    title: 'Media pipeline',
    section: 'Content',
    description: 'How uploads are optimised: sizes, quality, video and audio processing.',
    fields: {
      imageMasterMaxEdge: { label: 'Master image long edge', suffix: 'px' },
      imageWidths: { label: 'Rendition widths', suffix: 'px' },
      avifQuality: { label: 'AVIF quality' },
      webpQuality: { label: 'WebP quality' },
      jpegQuality: { label: 'JPEG quality' },
      smartCropAspect: { label: 'Product crop', help: 'Always 4:5 for a consistent grid.' },
      videoResolutions: { label: 'Video heights', suffix: 'p' },
      videoMaxBitrateKbps: { label: 'Max video bitrate', suffix: 'kbps' },
      hlsMinDurationSeconds: { label: 'Use HLS for videos longer than', suffix: 'seconds' },
      previewLoopSeconds: { label: 'Feed preview loop', suffix: 'seconds' },
      audioBitrateKbps: { label: 'Audio bitrate', suffix: 'kbps' },
      audioLoudnessLufs: { label: 'Audio loudness target', suffix: 'LUFS' },
      autoEnhanceDefault: { label: 'Auto-enhance new images' },
      orphanCleanupHours: { label: 'Delete abandoned uploads after', suffix: 'hours' },
    },
  },
  'notifications.templates': { title: 'Notification templates', section: 'Content', description: 'SMS, push and email wording with variables — English and Swahili.' },
  localization: {
    title: 'Languages & currency',
    section: 'Content',
    description: 'English and Swahili; TZS by default.',
    fields: { defaultLocale: { label: 'Default language', options: { en: 'English', sw: 'Kiswahili' } }, enabledLocales: { label: 'Languages', options: { en: 'English', sw: 'Kiswahili' } } },
  },
  loyalty: { title: 'Loyalty', section: 'Store', description: 'Points earned per order and the tiers customers progress through.' },
  search: { title: 'Search', section: 'Content', description: 'Typo tolerance and synonyms for product search.' },
  meta: {
    title: 'Meta App',
    section: 'Integrations',
    description: 'One Meta app serves Instagram, Facebook and WhatsApp. Its App secret signs every webhook, so nothing is accepted without it.',
    layout: [
      {
        title: 'Create the app',
        steps: [
          'Open developers.facebook.com/apps → Create app → use case “Other” → type “Business”, and pick your Meta Business portfolio.',
          'App settings → Basic: copy the App ID and App secret into the fields below and Save.',
          'Add the products you use: “Instagram” (API setup with Instagram login), “Facebook Login for Business” (for the Facebook Page) and/or “WhatsApp”.',
          'Press Regenerate (above) for a webhook verify token, then paste it with the callback URLs into each product’s Webhooks / Configuration page.',
        ],
        fields: ['appId', 'appSecret'],
      },
      { title: 'Webhooks & API', fields: ['webhookVerifyToken', 'graphApiVersion'] },
    ],
    fields: {
      appId: { label: 'App ID', placeholder: '1234567890123456' },
      appSecret: { label: 'App secret', help: 'Verifies X-Hub-Signature-256 on every webhook. Never leaves the server.' },
      webhookVerifyToken: { label: 'Webhook verify token', help: 'Meta sends it back once when you save the callback URL. Use Regenerate above to create one.' },
      graphApiVersion: { label: 'Graph API version', placeholder: 'v27.0', help: 'Every Meta call uses this version. Check developers.facebook.com/docs/graph-api/changelog before raising it.' },
    },
    test: { label: 'Checks the App ID and App secret with Meta and that a verify token is set.' },
  },
  'social.instagram': {
    title: 'Instagram',
    section: 'Integrations',
    description: 'Posts appear in the Home posts rail (pink–orange ring), Reels and videos in Discover, Stories in the Stories row with a red ring. Needs an Instagram Business or Creator account.',
    layout: [
      {
        title: 'Connection',
        steps: [
          'Switch the Instagram account to Professional (Business or Creator) in the Instagram app.',
          'In the Meta app, add Instagram → “API setup with Instagram login”. Under Business login settings add the OAuth redirect URI shown above.',
          'Choose the mode: Instagram Login (no Facebook Page; posts and reels) or Facebook Login (the account linked to a Page; also imports stories).',
          'Press Connect Instagram above and approve instagram_business_basic (Facebook Login: instagram_basic, pages_show_list, pages_read_engagement). Or paste a long-lived token below.',
          'Press Test connection — it fills in the username and checks every permission.',
        ],
        fields: ['enabled', 'loginMode', 'accessToken', 'igUserId', 'pageId', 'username', 'tokenExpiresAt'],
      },
      { title: 'What to import', description: 'Clips wait for review by default (Admin → Marketing → Social).', fields: ['importPosts', 'importClips', 'importStories', 'autoPublish'] },
      { title: 'Sync', description: 'Instagram has no “new post” webhook, so the server checks on these intervals.', fields: ['pollPostsMinutes', 'pollStoriesMinutes'] },
      { title: 'Captions', fields: ['skipHashtag', 'productCodePattern', 'showSourceLink'] },
    ],
    fields: {
      enabled: { label: 'Import from Instagram' },
      loginMode: { label: 'Connection mode', options: { instagram_login: 'Instagram Login (posts + reels)', facebook_login: 'Facebook Login (posts, reels and stories)' } },
      accessToken: { label: 'Access token', help: 'Filled by Connect Instagram. Long-lived Instagram tokens are refreshed automatically before they expire.' },
      igUserId: { label: 'Instagram user ID', help: 'Filled by Connect / Test connection.' },
      pageId: { label: 'Facebook Page ID', help: 'Facebook Login only.' },
      username: { label: 'Username', help: 'Read-only — from Instagram.' },
      profilePictureUrl: { hidden: true },
      tokenExpiresAt: { label: 'Token expires', help: 'Read-only.' },
      importPosts: { label: 'Posts → Home' },
      importClips: { label: 'Reels & videos → Discover' },
      importStories: { label: 'Stories → Stories row', help: 'Needs Facebook Login mode (Meta serves stories only there).' },
      autoPublish: { label: 'Publish automatically' },
      pollPostsMinutes: { label: 'Check posts every', suffix: 'minutes' },
      pollStoriesMinutes: { label: 'Check stories every', suffix: 'minutes' },
      skipHashtag: { label: 'Never show posts tagged', placeholder: '#noapp' },
      productCodePattern: { label: 'Product code pattern', help: 'A caption like “#ROJ0142” tags the product whose SKU is ROJ0142. The code is hidden from shoppers.' },
      showSourceLink: { label: 'Show “View on Instagram”' },
    },
    test: { label: 'Reads the profile, token expiry, the latest media (posts vs clips) and stories, and names any missing permission.' },
  },
  'social.facebook': {
    title: 'Facebook Page',
    section: 'Integrations',
    description: 'The shop’s Facebook Page: photo and album posts appear in the Home posts rail (blue ring), videos and reels in Discover, Page stories in the Stories row with a blue ring. Captions follow the Instagram rules (skip hashtag, product codes).',
    layout: [
      {
        title: 'Connection',
        steps: [
          'In the Meta app add “Facebook Login for Business” (Meta App settings explain the app).',
          'Business settings → System users → add an admin system user → Assign assets → your Page (full control).',
          'Generate token for this app with pages_show_list, pages_read_engagement and pages_read_user_content, then exchange it for the Page token (Graph API Explorer → me/accounts) and paste it below.',
          'Copy the Page ID (Page → About → Page transparency, or Meta Business Suite → Settings).',
          'Save, then press Test connection — it fills in the Page name and checks posts, reels and stories.',
        ],
        fields: ['enabled', 'pageId', 'accessToken', 'pageName'],
      },
      { title: 'What to import', description: 'Videos and reels wait for review by default (Admin → Marketing → Social).', fields: ['importPosts', 'importClips', 'importStories', 'autoPublish'] },
      { title: 'Sync', description: 'The server checks the Page on these intervals.', fields: ['pollPostsMinutes', 'pollStoriesMinutes'] },
      { title: 'In the app', fields: ['showSourceLink'] },
    ],
    fields: {
      enabled: { label: 'Import from Facebook' },
      pageId: { label: 'Page ID', placeholder: '102345678901234' },
      accessToken: { label: 'Page access token', help: 'From a System User, so it does not expire. Never leaves the server.' },
      pageName: { label: 'Page name', help: 'Read-only — from Facebook.' },
      pictureUrl: { hidden: true },
      importPosts: { label: 'Photo & album posts → Home' },
      importClips: { label: 'Videos & reels → Discover' },
      importStories: { label: 'Page stories → Stories row' },
      autoPublish: { label: 'Publish automatically' },
      pollPostsMinutes: { label: 'Check posts every', suffix: 'minutes' },
      pollStoriesMinutes: { label: 'Check stories every', suffix: 'minutes' },
      showSourceLink: { label: 'Show “View on Facebook”' },
    },
    test: { label: 'Reads the Page, then counts its latest posts, reels and live stories, and names any missing permission.' },
  },
  'social.whatsapp': {
    title: 'WhatsApp Business',
    section: 'Integrations',
    description: 'Meta has no API for WhatsApp Status. Instead, staff send a photo or video to the shop’s WhatsApp Business number and it appears in the app as a WhatsApp status (green ring) for the hours you choose.',
    layout: [
      {
        title: 'Connection',
        steps: [
          'In the Meta app add WhatsApp, then add and verify the shop’s phone number (WhatsApp → API setup).',
          'Business settings → System users → add an admin system user → Generate token for this app with whatsapp_business_messaging and whatsapp_business_management. Paste it below (it does not expire).',
          'Copy the Phone number ID and WhatsApp Business Account ID from API setup.',
          'WhatsApp → Configuration → Webhook: paste the WhatsApp callback URL and the verify token (Meta App settings), then subscribe the “messages” field.',
          'Add the staff numbers allowed to post, Save, then press Test connection.',
        ],
        fields: ['enabled', 'phoneNumberId', 'wabaId', 'accessToken', 'displayPhone'],
      },
      {
        title: 'Posting',
        description: 'Send a photo or video to the shop’s number. Add #discover to post it to Discover instead, #draft to review it first, or a product code (#ROJ0142) to tag a product.',
        fields: ['staffNumbers', 'defaultKind', 'statusHours', 'autoPublish', 'replyConfirmations'],
      },
    ],
    fields: {
      enabled: { label: 'Accept posts from WhatsApp' },
      phoneNumberId: { label: 'Phone number ID' },
      wabaId: { label: 'WhatsApp Business Account ID' },
      accessToken: { label: 'System User access token' },
      displayPhone: { label: 'Shop number', help: 'Read-only — from WhatsApp.' },
      staffNumbers: { label: 'Staff allowed to post', help: 'International format (+255712345678). Messages from anyone else are ignored before anything is downloaded.' },
      defaultKind: { label: 'Without a command, post as', options: { status: 'WhatsApp status (Stories row)', discover: 'Clip in Discover' } },
      statusHours: { label: 'Status lasts', suffix: 'hours' },
      autoPublish: { label: 'Publish automatically', help: 'Off: every post waits in Admin → Social → Review.' },
      replyConfirmations: { label: 'Reply to staff', help: '“Added to Stories · expires 18:04”, or why it failed.' },
    },
    test: { label: 'Reads the phone number and quality rating, checks the webhook subscription and can send the hello_world template.', inputs: [{ key: 'to', label: 'Send a test message to', placeholder: '+255712345678', help: 'Optional — uses the approved hello_world template.' }] },
  },
};

export const humanize = (k: string) =>
  k
    .replace(/([a-z0-9])([A-Z])/g, '$1 $2')
    .replace(/[._]/g, ' ')
    .replace(/\bbps\b/i, '(bps)')
    .replace(/^./, (c) => c.toUpperCase());
