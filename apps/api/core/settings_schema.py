"""
Every settings group is a pydantic model (server source of truth; packages/shared mirrors it in Zod for the admin forms).
Secret fields are listed in SECRET_FIELDS and encrypted at rest.
"""
from __future__ import annotations

import json
from functools import lru_cache
from pathlib import Path
from typing import Any, Literal

from pydantic import BaseModel, ConfigDict, Field, field_validator, model_validator

SECRET_PLACEHOLDER = "__SECRET_UNCHANGED__"


class StorageS3(BaseModel):
    # Keys and bucket names are often pasted with a stray space — which silently breaks every signed URL.
    model_config = ConfigDict(str_strip_whitespace=True)

    provider: Literal["aws", "s3_compatible"] = "aws"
    bucket: str = ""
    region: str = "eu-west-1"
    accessKeyId: str = ""
    secretAccessKey: str = ""
    endpoint: str = ""
    forcePathStyle: bool = False
    cdnBaseUrl: str = ""
    keyPrefix: str = "media"
    presignTtlSeconds: int = Field(900, ge=60, le=3600)
    maxImageBytes: int = 25 * 1024 * 1024
    maxVideoBytes: int = 1024 * 1024 * 1024
    maxAudioBytes: int = 50 * 1024 * 1024


class SmsBeem(BaseModel):
    apiKey: str = ""
    secretKey: str = ""
    senderId: str = Field("", max_length=11)
    otpMode: Literal["beem_sms", "beem_otp"] = "beem_sms"
    otpAppId: str = ""
    otpTemplate: str = "{{code}} is your Room Of Jeans code. It expires in {{minutes}} minutes.\n{{appHash}}"
    androidAppHash: str = ""
    useStaging: bool = False
    riderInviteTemplate: str = "Karibu Room Of Jeans, {{name}}! You are registered as a rider. Download the app: {{appLink}} and sign in with this number."


class Auth(BaseModel):
    googleWebClientId: str = ""
    googlePickerKey: str = ""
    googleIosClientId: str = ""
    googleAndroidClientId: str = ""
    otpLength: int = Field(6, ge=4, le=8)
    otpExpiryMinutes: int = Field(5, ge=1, le=30)
    otpMaxAttempts: int = Field(5, ge=3, le=10)
    otpResendCooldownSeconds: int = Field(30, ge=15, le=300)
    otpMaxPerPhonePerHour: int = Field(5, ge=1)
    otpMaxPerIpPerHour: int = Field(30, ge=1)
    otpMaxPerDevicePerHour: int = Field(10, ge=1)
    accessTokenTtlMinutes: int = Field(15, ge=5, le=120)
    refreshTokenTtlDays: int = Field(180, ge=1, le=365)  # sliding: renewed on every refresh
    requirePhoneForCheckout: bool = True
    defaultCountry: str = Field("TZ", min_length=2, max_length=2)
    defaultDialCode: str = "+255"
    adminSessionHours: int = Field(12, ge=1, le=72)
    jwtSecret: str = ""


@lru_cache(maxsize=1)
def _map_styles() -> dict[str, list[dict[str, Any]]]:
    return json.loads((Path(__file__).with_name("map_styles.json")).read_text())


def _default_map_style(kind: str) -> list[dict[str, Any]]:
    return [dict(x) for x in _map_styles()[kind]]


class MapsGoogle(BaseModel):
    # "simulation" = fake places and straight-ish routes (core/integrations/maps_simulation.py), no key needed.
    # Unset → "google" when a server key is already saved (existing installs keep working), else "simulation";
    # a passing Test connection with a key switches it to "google".
    provider: Literal["google", "simulation"] = "simulation"
    serverApiKey: str = ""
    browserApiKey: str = ""
    # Maps §6 — cloud-based map styling. A map ID belongs to one platform (JavaScript, Android, iOS, Static), so each
    # surface has its own; each map ID carries a light and a dark style. Empty → the JSON styles below (and, on the
    # web storefront, HTML pins instead of Advanced Markers, which need a map ID).
    mapId: str = ""  # JavaScript: web storefront + admin
    mapIdAndroid: str = ""
    mapIdIos: str = ""
    mapIdStatic: str = ""
    # Branded static maps (Maps Static API) on delivery pushes and the admin order list.
    staticMaps: bool = True
    regionCode: str = Field("tz", min_length=2, max_length=2)
    language: str = "en"
    autocompleteRadiusMeters: int = Field(30000, ge=1000, le=50000)
    # DRIVE: Google doesn't offer TWO_WHEELER routing in Tanzania (docs/DECISIONS.md, Maps coverage). Kept selectable
    # for regions where it exists; an unsupported mode falls back to DRIVE per request.
    routesTravelMode: Literal["TWO_WHEELER", "DRIVE", "BICYCLE", "WALK"] = "DRIVE"
    routeCacheSeconds: int = Field(60, ge=10, le=600)
    # Maps §4 — Route Optimization API (multi-drop batching). It accepts OAuth only (no API keys): a service account
    # with the Route Optimization Editor role, in the Google Cloud project below. Empty → our local optimiser.
    routeOptimizationProjectId: str = ""
    routeOptimizationServiceAccountJson: str = ""
    # Roads API: snap recorded rider trips to the road (replays + travelled distance), and suggest moving a drop-off
    # pin that sits inside a block to the nearest road when it is more than this far from one (never moved silently).
    snapToRoads: bool = True
    nearestRoadSuggestMeters: int = Field(30, ge=10, le=200)
    # Landmarks and areas on reverse geocoding ("Near Shoppers Plaza"), pre-filling the landmark note. Experimental
    # outside India per Google (docs/MAPS.md); empty results are normal in sparse areas.
    addressDescriptors: bool = True
    # Digital signature secret for the Static Maps / Street View Static APIs (Google Cloud → Keys & Credentials →
    # URL signing secret). Optional; when set, every static image request is signed (needed above 25k/day).
    urlSigningSecret: str = ""
    # Empty = the brand's minimal silver / dark styles (core/map_styles.json, exported from
    # packages/shared/src/mapStyles.ts) so native maps never fall back to Google's default look.
    mapStyleLight: list[dict[str, Any]] = Field(default_factory=lambda: _default_map_style("light"))
    mapStyleDark: list[dict[str, Any]] = Field(default_factory=lambda: _default_map_style("dark"))

    @model_validator(mode="before")
    @classmethod
    def _provider_default(cls, data: Any) -> Any:
        if isinstance(data, dict) and not data.get("provider"):
            data = {**data, "provider": "google" if data.get("serverApiKey") else "simulation"}
        return data

    @field_validator("mapStyleLight", "mapStyleDark", mode="after")
    @classmethod
    def _brand_style_when_empty(cls, v: list[dict[str, Any]], info) -> list[dict[str, Any]]:
        return v or _default_map_style("light" if info.field_name == "mapStyleLight" else "dark")


class Push(BaseModel):
    # "sandbox": nothing leaves the server — every message is written to notifications.PushOutbox
    # (Admin → Marketing → Push outbox) so campaigns, product pushes and delivery alerts can be checked visually.
    # "fcm_apns": FCM HTTP v1 (both Flutter apps register FCM tokens) + direct APNs for older iOS tokens.
    # Unset → "fcm_apns" when FCM/APNs credentials are already saved, else "sandbox"; a passing Test connection
    # switches sandbox → fcm_apns. The retired "expo" value is read the same way (Expo tokens are skipped).
    provider: Literal["fcm_apns", "sandbox"] = "sandbox"
    fcmServiceAccountJson: str = ""
    apnsKeyP8: str = ""
    apnsKeyId: str = ""
    apnsTeamId: str = ""
    apnsBundleId: str = "africa.smartwear.app"
    apnsSandbox: bool = False
    # Marketing pushes (campaigns, product pushes) only — order, delivery, chat and call alerts always go out (M8).
    # A campaign due inside quiet hours waits until they end; people who already got the cap are skipped and counted.
    quietHoursEnabled: bool = True
    quietHoursStart: str = Field("21:00", pattern=r"^([01]\d|2[0-3]):[0-5]\d$")
    quietHoursEnd: str = Field("08:00", pattern=r"^([01]\d|2[0-3]):[0-5]\d$")
    timezone: str = "Africa/Dar_es_Salaam"
    marketingMaxPerDay: int = Field(1, ge=0, le=10)  # 0 = no daily cap
    marketingMaxPerWeek: int = Field(3, ge=0, le=30)  # 0 = no weekly cap

    @model_validator(mode="before")
    @classmethod
    def _provider_default(cls, data: Any) -> Any:
        if isinstance(data, dict) and data.get("provider") in (None, "", "expo"):
            has_creds = bool(data.get("fcmServiceAccountJson") or data.get("apnsKeyP8"))
            data = {**data, "provider": "fcm_apns" if has_creds else "sandbox"}
        return data


class Calls(BaseModel):
    """In-app voice calls between the customer, the rider and staff (M7). `disabled` (the default until configured):
    every call button opens the phone's dialer. `livekit`: the server mints short-lived room tokens per order call;
    the apps and the browser join over WebRTC. `agora` is reserved (not implemented: Test connection says so)."""

    provider: Literal["disabled", "livekit", "agora"] = "disabled"
    # wss://<project>.livekit.cloud (or a self-hosted server); the server API uses the same host over https.
    apiUrl: str = ""
    apiKey: str = ""
    apiSecret: str = ""
    # Region / TURN hint shown to clients (e.g. "eu-central"); LiveKit Cloud picks the edge itself.
    regionHint: str = ""
    ringTimeoutSeconds: int = Field(30, ge=10, le=90)
    tokenTtlMinutes: int = Field(30, ge=5, le=240)


class RiderApp(BaseModel):
    """The Room Of Jeans Rider app (separate store listing). Links power the "Get the Rider app" pages in the shopping
    app and on the web; minVersion forces an update screen in older rider builds."""

    playStoreUrl: str = "https://play.google.com/store/apps/details?id=tz.co.roomofjeans.rider"
    appStoreUrl: str = ""
    minVersion: str = "1.0.0"
    latestVersion: str = "1.0.0"
    # Which sound a new assignment plays in the Rider app (delivery.dispatch.assignmentSound turns it on/off).
    assignmentSound: Literal["chime", "bell", "horn"] = "chime"
    # Shown on the "waiting for approval" / "not registered" sign-in screens and in Profile → Support.
    supportPhone: str = ""
    # Maps §5: in-app turn-by-turn (Google Navigation SDK). Off, or when the SDK can't start, "Navigate" opens
    # Google Maps / Apple Maps instead. Voice guidance can be muted by default; riders can still turn it on.
    inAppNavigation: bool = True
    navigationVoice: bool = True


class Payments(BaseModel):
    cashOnDeliveryEnabled: bool = True
    cashOnDeliveryMaxAmount: int | None = None
    mobileMoneyProvider: Literal["none", "snippe", "beem_checkout"] = "none"
    snippeApiKey: str = ""
    snippeWebhookSecret: str = ""
    snippeBaseUrl: str = "https://api.snippe.sh"
    beemCheckoutApiKey: str = ""
    beemCheckoutSecretKey: str = ""
    # Empty = the order number prefix (Settings → Orders). References already issued keep resolving.
    beemCheckoutReferencePrefix: str = ""
    beemCheckoutCallbackSecret: str = ""
    cardProvider: Literal["none"] = "none"
    publicApiBaseUrl: str = ""
    riderPayoutsProvider: Literal["manual", "snippe"] = "manual"
    riderPayoutMinimum: int = Field(5000, ge=500)
    riderPayoutNarration: str = "Room Of Jeans delivery earnings"


class DeliveryOption(BaseModel):
    id: str
    name: str
    nameSw: str | None = None
    description: str | None = None
    kind: Literal["express", "standard", "pickup"]
    enabled: bool = True
    feeMultiplier: float = Field(1, ge=0)
    surcharge: int = Field(0, ge=0)
    etaMinMinutes: int = Field(ge=0)
    etaMaxMinutes: int = Field(ge=0)
    sortOrder: int = 0


class PeakWindow(BaseModel):
    days: list[int] = []
    startHour: int = Field(ge=0, le=23)
    endHour: int = Field(ge=1, le=24)
    multiplier: float = Field(ge=1, le=5)


class RiderEarning(BaseModel):
    baseFee: int = 1500
    perKm: int = 400
    minimum: int = 2000
    shareOfFeeBps: int = Field(0, ge=0, le=10000)


class DeliveryPricing(BaseModel):
    currency: str = "TZS"
    baseFee: int = Field(2000, ge=0)
    perKm: int = Field(700, ge=0)
    minimumFee: int = Field(2500, ge=0)
    freeDeliveryThreshold: int | None = None
    roundTo: int = Field(100, ge=1)
    includedMeters: int = Field(1000, ge=0)
    maxDistanceMeters: int = Field(35000, ge=1000)
    peakWindows: list[PeakWindow] = []
    options: list[DeliveryOption] = [
        DeliveryOption(id="express", name="Express", nameSw="Haraka", kind="express", feeMultiplier=1.5, etaMinMinutes=25, etaMaxMinutes=45, sortOrder=0),
        DeliveryOption(id="standard", name="Standard", nameSw="Kawaida", kind="standard", feeMultiplier=1, etaMinMinutes=60, etaMaxMinutes=120, sortOrder=1),
        DeliveryOption(id="pickup", name="Store pickup", nameSw="Chukua dukani", kind="pickup", feeMultiplier=0, etaMinMinutes=30, etaMaxMinutes=90, sortOrder=2),
    ]
    riderEarning: RiderEarning = RiderEarning()


class DispatchWeights(BaseModel):
    distance: float = 1
    rating: float = 0.15
    recency: float = 0.05


class WorkingHours(BaseModel):
    start: str = "07:00"
    end: str = "22:00"
    timezone: str = "Africa/Dar_es_Salaam"


class DeliveryDispatch(BaseModel):
    # Auto assigns directly. Hybrid offers jobs to riders. Manual waits for a dispatcher.
    mode: Literal["auto", "manual", "hybrid"] = "auto"
    strategy: Literal["sequential", "batch"] = "sequential"
    batchSize: int = Field(3, ge=1, le=10)
    offerTimeoutSeconds: int = Field(20, ge=5, le=120)
    initialRadiusMeters: int = Field(2500, ge=200)
    radiusStepMeters: int = Field(1500, ge=100)
    maxRadiusMeters: int = Field(12000, ge=500)
    maxRounds: int = Field(6, ge=1, le=20)
    maxConcurrentJobsPerRider: int = Field(10, ge=1, le=50)
    eligibleVehicleTypes: list[Literal["MOTORBIKE", "BICYCLE", "CAR", "ON_FOOT"]] = ["MOTORBIKE", "BICYCLE", "CAR", "ON_FOOT"]
    heartbeatTtlSeconds: int = Field(45, ge=10)
    noRiderAlertMinutes: int = Field(5, ge=1)
    weights: DispatchWeights = DispatchWeights()
    deliveryPinEnabled: bool = True
    deliveryPinLength: int = Field(4, ge=4, le=6)
    workingHours: WorkingHours = WorkingHours()
    # Arrival rule: within the radius (distance − min(accuracy, 30)) for the dwell time → ARRIVED, decided by the server.
    arrivalRadiusMeters: int = Field(60, ge=20, le=500)
    arrivalDwellSeconds: int = Field(8, ge=0, le=120)
    # Start: the rider must be this close to the store (with a recent fix) to press Start.
    startRequiresNearStore: bool = True
    startMaxDistanceFromStoreMeters: int = Field(300, ge=50, le=20000)
    proofPhotoRequired: bool = False
    codRequiresCashConfirm: bool = True
    assignmentSound: bool = True
    locationIntervalMovingSeconds: int = Field(3, ge=1, le=30)
    locationIntervalIdleSeconds: int = Field(15, ge=5, le=120)
    chatReadOnlyAfterHours: int = Field(48, ge=1, le=720)
    # Live Operations → Problems: a job with no step for this long is "stuck"; a rider on a job silent this long
    # (or offline) is "rider offline"; past the promised time by this grace is "ETA blown".
    problemStuckMinutes: int = Field(20, ge=5, le=240)
    problemRiderSilentMinutes: int = Field(3, ge=1, le=60)
    problemEtaGraceMinutes: int = Field(5, ge=0, le=120)


class CheckoutExtraField(BaseModel):
    key: str = Field(pattern=r"^[a-zA-Z][a-zA-Z0-9_]*$")
    label: str
    labelSw: str | None = None
    type: Literal["text", "textarea", "phone", "select"]
    required: bool = False
    options: list[str] | None = None
    placeholder: str | None = None


class ManualDetailField(BaseModel):
    label: str
    labelSw: str | None = None
    placeholder: str | None = None
    placeholderSw: str | None = None
    required: bool = True
    maxLength: int = Field(300, ge=20, le=500)


class ManualDetailFields(BaseModel):
    """The two written fields shown instead of the map when locationMode is "manual"."""

    location: ManualDetailField = ManualDetailField(
        label="Describe your location (street, building, landmark)", labelSw="Eleza mahali ulipo (mtaa, jengo, alama maarufu)",
        placeholder="e.g. Mikocheni B, Kawawa Rd, blue gate opposite the pharmacy", placeholderSw="mf. Mikocheni B, barabara ya Kawawa, geti la bluu mkabala na duka la dawa",
    )
    notes: ManualDetailField = ManualDetailField(
        label="What do you need / delivery instructions", labelSw="Unahitaji nini / maelekezo ya kufikisha",
        placeholder="e.g. Call when you reach the gate", placeholderSw="mf. Nipigie ukifika getini", required=False,
    )


class Commerce(BaseModel):
    # Prefix of new order numbers ("RJ" → RJ-7K3M-Q9). Existing orders keep their number (old SW-… numbers and
    # payment references still resolve); only orders placed after a change use the new prefix.
    orderNumberPrefix: str = Field("RJ", pattern=r"^[A-Z]{1,6}$")


class Checkout(BaseModel):
    extraFields: list[CheckoutExtraField] = []
    slideToConfirm: bool = False
    prepTimeMinutes: int = Field(20, ge=0, le=240)
    allowGuestCheckout: bool = False
    minOrderAmount: int = Field(0, ge=0)
    showDeliveryEstimateOnPdp: bool = True
    # Delivery location: "automatic" = map + pin (GPS); "manual" = no map, two written fields. Manual still
    # detects GPS silently when allowed, but never requires it.
    locationMode: Literal["automatic", "manual"] = "automatic"
    manualDetailFields: ManualDetailFields = ManualDetailFields()
    # Delivery fee for a manual order without GPS. Empty = the base fee from Delivery pricing.
    manualDeliveryFee: int | None = Field(None, ge=0)
    # Where a shopper can type a promo code: nowhere (default — codes arrive by link), the Bag, or a collapsed
    # "Have a code?" link in Checkout's summary. Applied promos always show, and promo links always work.
    promoCodeEntry: Literal["hidden", "bag", "checkout"] = "hidden"
    # Automatic (map) mode: a fix this good confirms the address on its own (still editable); a worse one opens
    # the drag-the-map "confirm pin" sheet with an accuracy ring. Detection refines until the target accuracy or
    # the timeout. A saved place (Home/Work) this close to the fix is offered first.
    autoConfirmAccuracyMeters: int = Field(50, ge=5, le=500)
    locateTargetAccuracyMeters: int = Field(15, ge=5, le=200)
    locateTimeoutSeconds: int = Field(10, ge=2, le=30)
    savedPlaceNearMeters: int = Field(150, ge=0, le=2000)
    # Maps §2 confidence (apps/LocationRefiner): "high" = a precise, unmocked fix at this accuracy or better, backed
    # by at least `highConfidenceMinSamples` agreeing GPS fixes. High (or medium within autoConfirmAccuracyMeters)
    # confirms on its own; approximate permission, mocked fixes and Wi-Fi/cell estimates never do.
    highConfidenceAccuracyMeters: int = Field(15, ge=3, le=100)
    highConfidenceMinSamples: int = Field(2, ge=1, le=10)
    # Fixes older than this are ignored by the refiner (a cached fix from across town must not confirm an address).
    maxFixAgeSeconds: int = Field(10, ge=2, le=120)
    # Android, indoors / weak GPS: estimate from nearby Wi-Fi access points (Geolocation API) to centre the pin map.
    geolocationFallback: bool = True
    # "Is this your place?" — Street View thumbnail of the pin in the confirm-pin sheet when imagery exists.
    streetViewPreview: bool = True


class PricingWholesale(BaseModel):
    visibility: Literal["everyone", "approved_only", "hidden"] = "approved_only"
    autoTiersForRetail: bool = True
    rounding: Literal["none", "nearest_10", "nearest_50", "nearest_100", "nearest_500", "nearest_1000", "up_100", "down_100"] = "none"
    taxInclusive: bool = True
    taxRateBps: int = Field(0, ge=0, le=10000)
    currency: str = "TZS"


BrandVersion = Literal["roomofjeans", "atelier"]
DEFAULT_STORE_NAME = "Room Of Jeans"
#: The store name before the Room Of Jeans rebrand; the data migration only replaces it while it is still this default.
LEGACY_STORE_NAME = "SmartWear"


class Branding(BaseModel):
    #: Which brand every surface shows: "roomofjeans" (default) or "atelier" (the classic SmartWear Atelier A).
    brandVersion: BrandVersion = "roomofjeans"
    storeName: str = DEFAULT_STORE_NAME
    tagline: str = "Fashion & beauty, delivered."
    taglineSw: str = "Mitindo na urembo, hadi mlangoni."
    supportPhone: str = ""
    supportEmail: str = ""
    supportWhatsApp: str = ""
    logoMediaId: str | None = None
    #: Optional overrides for the bundled Room Of Jeans media (the apps fall back to the bundled files when unset).
    brandIntroMediaId: str | None = None
    brandLoaderMediaId: str | None = None
    brandLogoMediaId: str | None = None
    welcomeVideoMediaId: str | None = None
    welcomeImageMediaId: str | None = None
    accentLight: str = Field("#B8955A", pattern=r"^#[0-9a-fA-F]{6}$")
    accentDark: str = Field("#D1B07A", pattern=r"^#[0-9a-fA-F]{6}$")
    appStoreUrl: str = ""
    playStoreUrl: str = ""
    appDownloadLink: str = ""
    adminUrl: str = "http://localhost:3000"
    publicWebUrl: str = "http://localhost:3000"


class Features(BaseModel):
    guestBrowsing: bool = True
    looksFeed: bool = True
    stories: bool = True
    wishlistBoards: bool = True
    loyalty: bool = True
    reviews: bool = True
    returns: bool = True
    chatSupport: bool = True
    wholesaleApplications: bool = True
    styleQuiz: bool = True
    shareTracking: bool = True
    minAppVersionIos: str = "1.0.0"
    minAppVersionAndroid: str = "1.0.0"
    maintenanceMode: bool = False
    maintenanceMessage: str = ""
    maintenanceMessageSw: str = ""


class Launch(BaseModel):
    """M10 §6 — soft-launch switches. Maintenance itself stays in Features (maintenanceMode / maintenanceMessage)."""

    # Riders are invite-only by construction: the Rider app has no sign-up and rider sign-in refuses any number an
    # admin didn't register (accounts/serializers.py), so there is no switch to turn it off.
    # Checkout delivers only inside these zones (empty = every active zone). Outside, shoppers can leave their
    # number to hear when we arrive; pickup still works.
    serviceAreaZoneIds: list[str] = Field(default_factory=list)
    # A throttle: at most this many orders in progress at once (0 = no limit); beyond it checkout says "busy".
    maxActiveOrders: int = Field(0, ge=0, le=100000)
    # Privacy-respecting funnel counters (no user, device or IP): view product → bag → checkout → placed → paid.
    funnelAnalytics: bool = True
    # Set once by Admin → Settings → Launch → "Clean demo data" (ISO time); the action refuses to run again.
    demoCleanedAt: str = ""


class BackgroundCleanup(BaseModel):
    provider: Literal["none", "removebg", "http"] = "none"
    apiKey: str = ""
    endpoint: str = ""
    studioBackground: str = "#F5F2EC"


class MediaConvert(BaseModel):
    enabled: bool = False
    roleArn: str = ""
    queueArn: str = ""
    endpoint: str = ""


class MediaSettings(BaseModel):
    imageMasterMaxEdge: int = Field(2400, ge=1200, le=4000)
    imageWidths: list[int] = [320, 640, 960, 1280, 1920]
    avifQuality: int = Field(50, ge=30, le=90)
    webpQuality: int = Field(72, ge=40, le=95)
    jpegQuality: int = Field(78, ge=50, le=95)
    smartCropAspect: str = "4:5"
    videoResolutions: list[int] = [720, 1080]
    videoMaxBitrateKbps: int = 4500
    hlsMinDurationSeconds: int = 45
    previewLoopSeconds: int = Field(4, ge=2, le=10)
    audioBitrateKbps: int = Field(112, ge=64, le=192)
    audioLoudnessLufs: float = -16
    backgroundCleanup: BackgroundCleanup = BackgroundCleanup()
    autoEnhanceDefault: bool = False
    orphanCleanupHours: int = Field(24, ge=1)
    mediaConvert: MediaConvert = MediaConvert()


class NotificationTemplate(BaseModel):
    key: str
    channel: Literal["sms", "push", "email"]
    title: str = ""
    body: str
    bodySw: str | None = None
    enabled: bool = True


DEFAULT_TEMPLATES = [
    NotificationTemplate(key="order.confirmed", channel="push", title="Order confirmed", body="Your order {{orderNumber}} is confirmed. We are preparing it now.", bodySw="Oda yako {{orderNumber}} imethibitishwa. Tunaiandaa sasa."),
    NotificationTemplate(key="order.rider_assigned", channel="push", title="Rider on the way to the store", body="{{riderName}} will deliver your order.", bodySw="{{riderName}} ataleta oda yako."),
    NotificationTemplate(key="order.on_the_way", channel="push", title="On the way", body="Your order is on its way. ETA {{eta}}.", bodySw="Oda yako iko njiani. Inafika {{eta}}."),
    NotificationTemplate(key="order.nearby", channel="push", title="Almost there", body="Your rider is {{minutes}} min away.", bodySw="Dereva yuko dakika {{minutes}}."),
    NotificationTemplate(key="order.arrived", channel="push", title="Your rider has arrived", body="Share PIN {{pin}} with your rider to receive your order.", bodySw="Mpe dereva PIN {{pin}} kupokea oda yako."),
    NotificationTemplate(key="order.delivered", channel="push", title="Delivered", body="Enjoy! Tap to rate your experience.", bodySw="Furahia! Gusa kutoa maoni."),
    NotificationTemplate(key="order.no_rider", channel="push", title="Looking for a rider", body="Riders are busy right now. We are still searching for you.", bodySw="Madereva wana shughuli sasa. Bado tunatafuta."),
    NotificationTemplate(key="order.cancelled", channel="push", title="Order cancelled", body="Order {{orderNumber}} was cancelled.", bodySw="Oda {{orderNumber}} imeghairiwa."),
    NotificationTemplate(key="order.confirmed", channel="sms", body="Room Of Jeans: order {{orderNumber}} confirmed. Track it in the app.", enabled=False),
    NotificationTemplate(key="order.ready_pickup", channel="push", title="Ready for pickup", body="Order {{orderNumber}} is ready at {{storeName}}.", bodySw="Oda {{orderNumber}} iko tayari {{storeName}}."),
    NotificationTemplate(key="drop.live", channel="push", title="{{dropName}} is live", body="The drop you were waiting for just launched."),
    NotificationTemplate(key="wishlist.price_drop", channel="push", title="Price drop", body="{{productTitle}} is now {{price}}."),
    NotificationTemplate(key="rider.assigned", channel="push", title="New delivery assigned", body="{{orderNumber}} · pickup at {{storeName}}", bodySw="{{orderNumber}} · chukua {{storeName}}"),
    NotificationTemplate(key="rider.new_job", channel="push", title="New delivery request", body="Pickup at {{storeName}} · {{distance}} · {{earning}}"),
    NotificationTemplate(key="rider.location_lost", channel="push", title="We can't see your location", body="Order {{orderNumber}}: open the app and check Location is on.", bodySw="Oda {{orderNumber}}: fungua programu na hakikisha Location imewashwa."),
    NotificationTemplate(key="rider.payout_sent", channel="push", title="Earnings paid", body="{{amount}} is on its way to {{phone}}.", bodySw="{{amount}} zinatumwa kwa {{phone}}."),
    NotificationTemplate(key="rider.payout_failed", channel="push", title="Payout didn't go through", body="{{amount}} couldn't be sent. Support will retry.", bodySw="{{amount}} hazikuweza kutumwa. Tutajaribu tena."),
    NotificationTemplate(key="wholesale.approved", channel="push", title="Wholesale approved", body="Your wholesale account is active. Bulk prices are now shown."),
]


class NotificationTemplates(BaseModel):
    templates: list[NotificationTemplate] = DEFAULT_TEMPLATES


class Localization(BaseModel):
    defaultLocale: Literal["en", "sw"] = "en"
    enabledLocales: list[Literal["en", "sw"]] = ["en", "sw"]
    currency: str = "TZS"
    enabledCurrencies: list[str] = ["TZS"]
    timezone: str = "Africa/Dar_es_Salaam"


class LoyaltyTier(BaseModel):
    name: str
    minPoints: int = Field(ge=0)
    perk: str = ""


class Loyalty(BaseModel):
    enabled: bool = True
    pointsPerCurrencyUnit: float = 0.001
    tiers: list[LoyaltyTier] = [LoyaltyTier(name="Atelier", minPoints=0, perk="Welcome to Room Of Jeans"), LoyaltyTier(name="Maison", minPoints=500, perk="Early access to drops"), LoyaltyTier(name="Couture", minPoints=2000, perk="Free express delivery")]
    redeemRate: float = 10


class SynonymGroup(BaseModel):
    """Two-way: every term matches every other (single words or short phrases, any language)."""

    terms: list[str] = []


DEFAULT_SYNONYMS = [
    ["dress", "gauni"], ["trousers", "pants", "suruali"], ["shoes", "viatu"], ["bag", "mkoba", "handbag"], ["shirt", "shati"], ["skirt", "sketi"],
    ["kitenge", "chitenge"], ["jeans", "denim"], ["perfume", "fragrance", "manukato"], ["lipstick", "rangi ya mdomo"], ["sneakers", "trainers", "raba"],
    ["earrings", "hereni"], ["necklace", "mkufu"], ["black", "nyeusi"], ["white", "nyeupe"], ["red", "nyekundu"], ["blue", "bluu"],
]


class SearchWeights(BaseModel):
    """Relevance blend. Text and fuzzy carry the match; the rest only reorder close matches."""

    text: float = Field(1.0, ge=0, le=10, description="Full-text rank (title A, brand/category B, tags/attributes C, description D)")
    fuzzy: float = Field(0.6, ge=0, le=10, description="Typo-tolerant trigram similarity")
    phrase: float = Field(0.3, ge=0, le=10, description="The whole query appears in the title")
    popularity: float = Field(0.03, ge=0, le=10, description="log(1 + views/sales)")
    rating: float = Field(0.08, ge=0, le=10, description="Bayesian average rating")
    recency: float = Field(0.05, ge=0, le=10, description="Newer pieces first")
    inStock: float = Field(0.25, ge=0, le=10, description="Sold-out pieces stay, lower down")


class Search(BaseModel):
    trending: list[str] = Field(["linen dress", "gold hoops", "loafers", "vitamin C serum", "oud perfume"], description="Pinned first; real popular searches follow")
    typoTolerance: bool = True
    resultsPerPage: int = Field(24, ge=10, le=60)
    synonyms: list[SynonymGroup] = Field([SynonymGroup(terms=t) for t in DEFAULT_SYNONYMS], description="Groups of words that mean the same thing (English ↔ Swahili)")
    minFtResults: int = Field(12, ge=0, le=200, description="Blend in typo-tolerant matches when exact matches are fewer than this")
    weights: SearchWeights = SearchWeights()
    queryUnderstanding: bool = Field(True, description="Read colours, sizes, prices and departments written in the query as filters")
    didYouMean: bool = True
    trendingDays: int = Field(7, ge=1, le=60)
    trendingMinCount: int = Field(3, ge=1, le=1000, description="A real search must be this popular to trend")
    trendingLimit: int = Field(8, ge=1, le=20)
    blocklist: list[str] = Field([], description="Words that never appear in trending or suggestions")


class MetaApp(BaseModel):
    """One Meta App (developers.facebook.com/apps) serves Instagram, Facebook and WhatsApp."""
    model_config = ConfigDict(str_strip_whitespace=True)

    appId: str = ""
    appSecret: str = ""
    graphApiVersion: str = Field("v27.0", pattern=r"^v\d{2,3}\.\d$", description="Graph API version used for every Meta call")
    webhookVerifyToken: str = Field("", description="Paste into the Meta console webhook settings; regenerate any time")


class InstagramAutoPublish(BaseModel):
    stories: bool = True
    posts: bool = True
    clips: bool = Field(False, description="Off: new clips wait in Admin → Social → Review")


class SocialInstagram(BaseModel):
    model_config = ConfigDict(str_strip_whitespace=True)

    enabled: bool = False
    loginMode: Literal["instagram_login", "facebook_login"] = Field("instagram_login", description="Instagram Login: no Facebook Page needed (stories need Facebook Login)")
    igUserId: str = ""
    username: str = Field("", description="Filled by Test connection")
    profilePictureUrl: str = ""
    accessToken: str = ""
    tokenExpiresAt: str | None = Field(None, description="Filled when connecting or refreshing")
    pageId: str = Field("", description="Facebook Login only: the Page the Instagram account is linked to")
    importStories: bool = True
    importPosts: bool = True
    importClips: bool = True
    autoPublish: InstagramAutoPublish = InstagramAutoPublish()
    pollPostsMinutes: int = Field(10, ge=2, le=240)
    pollStoriesMinutes: int = Field(5, ge=2, le=60)
    skipHashtag: str = Field("#noapp", description="Posts with this hashtag are never shown in the app")
    productCodePattern: str = Field(r"#?ROJ-?(\d{3,6})", description="Regex; group 1 is matched to a product SKU or code")
    showSourceLink: bool = Field(True, description="Show 'View on Instagram' in the app")

    @field_validator("productCodePattern")
    @classmethod
    def _valid_regex(cls, v: str) -> str:
        import re

        try:
            re.compile(v)
        except re.error as e:
            raise ValueError(f"Not a valid pattern: {e}") from e
        return v


class SocialWhatsApp(BaseModel):
    model_config = ConfigDict(str_strip_whitespace=True)

    enabled: bool = False
    wabaId: str = ""
    phoneNumberId: str = ""
    displayPhone: str = Field("", description="Filled by Test connection")
    accessToken: str = Field("", description="Permanent System User token (whatsapp_business_messaging + whatsapp_business_management)")
    staffNumbers: list[str] = Field([], description="Only these senders can post (E.164, e.g. +255712345678, or WhatsApp user IDs)")
    defaultKind: Literal["status", "discover"] = "status"
    statusHours: int = Field(24, ge=1, le=72)
    autoPublish: bool = True
    replyConfirmations: bool = True


class FacebookAutoPublish(BaseModel):
    stories: bool = True
    posts: bool = True
    clips: bool = Field(False, description="Off: new videos and reels wait in Admin → Social → Review")


class SocialFacebook(BaseModel):
    """The shop's Facebook Page: posts → Home posts rail, videos + reels → Discover, Page stories → the Stories row
    (blue ring). The skip hashtag and product-code pattern are shared with Instagram."""
    model_config = ConfigDict(str_strip_whitespace=True)

    enabled: bool = False
    pageId: str = Field("", description="Facebook Page ID (Page → About → Page transparency, or Meta Business Suite)")
    pageName: str = Field("", description="Filled by Test connection")
    pictureUrl: str = ""
    accessToken: str = Field("", description="Page access token from a System User (pages_show_list + pages_read_engagement + pages_read_user_content)")
    importStories: bool = True
    importPosts: bool = True
    importClips: bool = True
    autoPublish: FacebookAutoPublish = FacebookAutoPublish()
    pollPostsMinutes: int = Field(10, ge=2, le=240)
    pollStoriesMinutes: int = Field(5, ge=2, le=60)
    showSourceLink: bool = Field(True, description="Show 'View on Facebook' in the app")


def _legal_doc(slug: str):
    def make() -> LegalDocument:
        from legal.drafts import draft

        return LegalDocument(en=draft(slug, "en"), sw=draft(slug, "sw"))

    return make


class LegalDocument(BaseModel):
    """One public legal document. Markdown, English and Swahili; {{brand}}, {{company}}, {{email}}, {{phone}},
    {{address}}, {{deleteUrl}}, {{pingDays}} and {{chatHours}} are filled in when the page is served."""

    version: int = Field(1, ge=1)
    updatedAt: str = Field("2026-12-11", pattern=r"^\d{4}-\d{2}-\d{2}$")
    #: While true, every page shows "Draft — have this reviewed by a lawyer in Tanzania before launch".
    draft: bool = True
    en: str = Field("", max_length=60000)
    sw: str = Field("", max_length=60000)


class Legal(BaseModel):
    """Settings → Legal (M10 §2): the public Privacy Policy, Terms, Rider terms, Delivery & returns and the cookie
    notice. Publishing a new version of the Terms, the Privacy Policy or the Rider terms asks people to accept again."""

    companyName: str = ""  # the registered company, e.g. "Room Of Jeans Company Limited"; empty → the store name
    address: str = "Dar es Salaam, Tanzania"
    privacyEmail: str = ""  # empty → Branding → support email
    privacyPolicy: LegalDocument = Field(default_factory=_legal_doc("privacy"))
    termsOfService: LegalDocument = Field(default_factory=_legal_doc("terms"))
    riderTerms: LegalDocument = Field(default_factory=_legal_doc("rider-terms"))
    deliveryAndReturnsPolicy: LegalDocument = Field(default_factory=_legal_doc("delivery-returns"))
    cookieNotice: LegalDocument = Field(default_factory=_legal_doc("cookies"))

    @model_validator(mode="before")
    @classmethod
    def _keep_draft_text(cls, data):
        """A partial document (say, only a new version number) keeps the draft text for any language it doesn't
        give, or gives blank: the stored group may never have been saved, so a merge alone would leave it empty, and
        a published legal page must never be empty."""
        if not isinstance(data, dict):
            return data
        from legal.drafts import draft

        slugs = {"privacyPolicy": "privacy", "termsOfService": "terms", "riderTerms": "rider-terms", "deliveryAndReturnsPolicy": "delivery-returns", "cookieNotice": "cookies"}
        for key, slug in slugs.items():
            d = data.get(key)
            if isinstance(d, dict):
                data[key] = {**d, **{lang: draft(slug, lang) for lang in ("en", "sw") if not str(d.get(lang) or "").strip()}}
        return data


class MonitoringClientDsns(BaseModel):
    """Sentry DSNs for the clients. DSNs are not secrets (they only allow sending events); they reach the apps
    through /config/public so a DSN can change without a new build."""

    web: str = ""
    admin: str = ""
    mobile: str = ""
    rider: str = ""


class MonitoringThresholds(BaseModel):
    beatStaleSeconds: int = Field(120, ge=30, le=3600)
    queueBacklog: int = Field(200, ge=10, le=100000)
    fcmFailureRate: float = Field(0.2, ge=0.01, le=1)
    fcmMinFailures: int = Field(20, ge=1, le=10000)
    riderSilentMinutes: int = Field(2, ge=1, le=60)
    paymentReconcileFailuresPerHour: int = Field(5, ge=1, le=1000)
    dbSizeGb: float = Field(20, ge=0.1, le=10000)
    diskPercent: int = Field(85, ge=50, le=99)
    # Maps §7: a Google API's calls in the last hour above this many times its 7-day hourly average (and at least
    # mapsSpikeMinCalls) look like a bug or abuse.
    mapsSpikeFactor: float = Field(5, ge=1.5, le=100)
    mapsSpikeMinCalls: int = Field(500, ge=10, le=1_000_000)


class Monitoring(BaseModel):
    """M10 §4: error tracking (Sentry), operational alerts and who hears about them."""

    enabled: bool = False
    environment: str = Field("production", max_length=32)
    apiDsn: str = ""  # Django API + Celery
    clientDsns: MonitoringClientDsns = Field(default_factory=MonitoringClientDsns)
    errorSampleRate: float = Field(1.0, ge=0, le=1)
    tracesSampleRate: float = Field(0.0, ge=0, le=1)
    # Alerts: email to everyone in alertEmails; SMS (Beem) to alertPhones for the severities in smsSeverities.
    alertEmails: list[str] = Field(default_factory=list)
    alertPhones: list[str] = Field(default_factory=list)
    smsSeverities: list[Literal["warning", "critical"]] = Field(default_factory=lambda: ["critical"])
    repeatHours: int = Field(6, ge=1, le=72)
    smtpHost: str = ""
    smtpPort: int = Field(587, ge=1, le=65535)
    smtpUsername: str = ""
    smtpPassword: str = ""
    smtpUseTls: bool = True
    smtpFrom: str = ""
    thresholds: MonitoringThresholds = Field(default_factory=MonitoringThresholds)
    integrationCheckMinutes: int = Field(15, ge=5, le=1440)
    # Synthetic checks from the API's own network (the external monitor in docs/MONITORING.md is the real uptime check).
    syntheticChecks: bool = True
    # Written by the backup job (infra/backup); shown in System health and alerted when older than backupMaxAgeHours.
    lastBackupAt: str = ""
    backupMaxAgeHours: int = Field(30, ge=1, le=24 * 14)


SETTINGS_GROUPS: dict[str, type[BaseModel]] = {
    "storage.s3": StorageS3,
    "sms.beem": SmsBeem,
    "auth": Auth,
    "maps.google": MapsGoogle,
    "push": Push,
    "payments": Payments,
    "riderApp": RiderApp,
    "calls": Calls,
    "delivery.pricing": DeliveryPricing,
    "delivery.dispatch": DeliveryDispatch,
    "checkout": Checkout,
    "commerce": Commerce,
    "pricing.wholesale": PricingWholesale,
    "branding": Branding,
    "features": Features,
    "launch": Launch,
    "media": MediaSettings,
    "notifications.templates": NotificationTemplates,
    "localization": Localization,
    "loyalty": Loyalty,
    "search": Search,
    "meta": MetaApp,
    "social.instagram": SocialInstagram,
    "social.whatsapp": SocialWhatsApp,
    "social.facebook": SocialFacebook,
    "legal": Legal,
    "monitoring": Monitoring,
}

SECRET_FIELDS: dict[str, list[str]] = {
    "storage.s3": ["accessKeyId", "secretAccessKey"],
    "sms.beem": ["apiKey", "secretKey"],
    "auth": ["jwtSecret"],
    "maps.google": ["serverApiKey", "urlSigningSecret", "routeOptimizationServiceAccountJson"],
    "push": ["fcmServiceAccountJson", "apnsKeyP8"],
    "payments": ["snippeApiKey", "snippeWebhookSecret", "beemCheckoutApiKey", "beemCheckoutSecretKey", "beemCheckoutCallbackSecret"],
    "media": ["backgroundCleanup.apiKey"],
    "meta": ["appSecret", "webhookVerifyToken"],
    "social.instagram": ["accessToken"],
    "social.whatsapp": ["accessToken"],
    "social.facebook": ["accessToken"],
    "calls": ["apiSecret"],
    "monitoring": ["smtpPassword"],
}

PUBLIC_CONFIG_PICK: dict[str, list[str] | str] = {
    "branding": ["brandVersion", "brandIntroMediaId", "brandLoaderMediaId", "brandLogoMediaId", "storeName", "tagline", "taglineSw", "supportPhone", "supportEmail", "supportWhatsApp", "accentLight", "accentDark", "logoMediaId", "welcomeVideoMediaId", "welcomeImageMediaId", "appDownloadLink"],
    "features": "*",
    "checkout": ["extraFields", "slideToConfirm", "allowGuestCheckout", "minOrderAmount", "showDeliveryEstimateOnPdp", "locationMode", "manualDetailFields", "promoCodeEntry", "autoConfirmAccuracyMeters", "locateTargetAccuracyMeters", "locateTimeoutSeconds", "savedPlaceNearMeters", "highConfidenceAccuracyMeters", "highConfidenceMinSamples", "maxFixAgeSeconds", "geolocationFallback", "streetViewPreview"],
    "localization": "*",
    "auth": ["googleWebClientId", "googleIosClientId", "googleAndroidClientId", "otpLength", "otpResendCooldownSeconds", "requirePhoneForCheckout", "defaultCountry", "defaultDialCode"],
    "maps.google": ["mapStyleLight", "mapStyleDark", "regionCode", "provider", "mapIdAndroid", "mapIdIos"],
    "pricing.wholesale": ["visibility", "autoTiersForRetail", "currency", "taxInclusive"],
    "delivery.pricing": ["options", "currency", "freeDeliveryThreshold"],
    "delivery.dispatch": ["deliveryPinEnabled", "offerTimeoutSeconds", "arrivalRadiusMeters", "arrivalDwellSeconds", "startRequiresNearStore", "startMaxDistanceFromStoreMeters", "proofPhotoRequired", "codRequiresCashConfirm", "assignmentSound", "locationIntervalMovingSeconds", "locationIntervalIdleSeconds", "chatReadOnlyAfterHours"],
    "payments": ["cashOnDeliveryEnabled", "cashOnDeliveryMaxAmount", "mobileMoneyProvider", "cardProvider"],
    "loyalty": "*",
    "riderApp": "*",
    "launch": ["funnelAnalytics"],
    "calls": ["provider", "regionHint", "ringTimeoutSeconds"],
    "search": ["trending"],
    "social.instagram": ["enabled", "username", "showSourceLink"],
    "social.whatsapp": ["enabled"],
    "social.facebook": ["enabled", "pageName", "showSourceLink"],
    # Sentry for the apps and websites (never the API DSN, SMTP or who gets alerts).
    "monitoring": ["enabled", "environment", "clientDsns", "errorSampleRate", "tracesSampleRate"],
}


class IntegrationMeta(BaseModel):
    group: str
    title: str
    description: str
    consoleUrl: str = ""
    docsUrl: str = ""
    requiredFields: list[str]
    testable: bool = True


INTEGRATIONS = [
    IntegrationMeta(group="storage.s3", title="Media storage (S3)", description="Private bucket for all product media, served through a CDN.", consoleUrl="https://s3.console.aws.amazon.com/s3/home", docsUrl="https://docs.aws.amazon.com/AmazonS3/latest/userguide/Welcome.html", requiredFields=["bucket", "region", "accessKeyId", "secretAccessKey"]),
    IntegrationMeta(group="sms.beem", title="SMS & OTP (Beem)", description="Phone verification codes, rider invites and SMS campaigns.", consoleUrl="https://login.beem.africa/", docsUrl="https://docs.beem.africa", requiredFields=["apiKey", "secretKey", "senderId"]),
    IntegrationMeta(group="auth", title="Google Sign-In", description="Client IDs used to verify Google ID tokens from the mobile app.", consoleUrl="https://console.cloud.google.com/apis/credentials", docsUrl="https://developers.google.com/identity", requiredFields=["googleWebClientId"]),
    IntegrationMeta(group="maps.google", title="Google Maps Platform", description="Places Autocomplete (New), Geocoding and Routes — all proxied by the API.", consoleUrl="https://console.cloud.google.com/google/maps-apis", docsUrl="https://developers.google.com/maps/documentation", requiredFields=["serverApiKey"]),
    IntegrationMeta(group="push", title="Push notifications", description="Firebase Cloud Messaging for both apps (Android + iPhone). Sandbox until Test connection passes.", consoleUrl="https://console.firebase.google.com/", docsUrl="https://firebase.google.com/docs/cloud-messaging/send/v1-api", requiredFields=["provider"]),
    IntegrationMeta(group="calls", title="In-app calls", description="Voice calls between customer, rider and Room Of Jeans (LiveKit). Disabled → every call button opens the phone's dialer.", consoleUrl="https://cloud.livekit.io/", docsUrl="https://docs.livekit.io/frontends/reference/tokens-grants/", requiredFields=["apiUrl", "apiKey", "apiSecret"]),
    IntegrationMeta(group="payments", title="Payments", description="Cash on delivery and mobile money (M-Pesa, Airtel Money, Mixx by Yas, Halotel) via Snippe.", consoleUrl="https://snippe.sh/dashboard/payments/transactions", docsUrl="https://docs.snippe.sh/docs/2026-01-25/payments", requiredFields=[]),
    IntegrationMeta(group="meta", title="Meta App", description="One app for Instagram, Facebook and WhatsApp: App ID, App secret (signs webhooks) and the webhook verify token.", consoleUrl="https://developers.facebook.com/apps", docsUrl="https://business.facebook.com/settings", requiredFields=["appId", "appSecret"]),
    IntegrationMeta(group="social.instagram", title="Instagram", description="Posts → the Home posts rail (pink–orange frame), Reels → Discover, Stories → the Stories row (red ring).", consoleUrl="https://developers.facebook.com/apps", docsUrl="https://developers.facebook.com/docs/instagram-platform", requiredFields=["igUserId", "accessToken"]),
    IntegrationMeta(group="social.facebook", title="Facebook Page", description="Page posts → the Home posts rail, videos and reels → Discover, Page stories → the Stories row (blue ring).", consoleUrl="https://business.facebook.com/settings/system-users", docsUrl="https://developers.facebook.com/docs/pages-api", requiredFields=["pageId", "accessToken"]),
    IntegrationMeta(group="social.whatsapp", title="WhatsApp Business", description="Photos and videos staff send to the shop's number become WhatsApp status (green ring) or Discover clips.", consoleUrl="https://business.facebook.com/settings/system-users", docsUrl="https://developers.facebook.com/docs/whatsapp/cloud-api", requiredFields=["phoneNumberId", "accessToken"]),
    IntegrationMeta(group="monitoring", title="Monitoring & alerts", description="Error tracking (Sentry) for the API, websites and both apps, plus email and SMS alerts when something breaks. See Admin → System health.", consoleUrl="https://sentry.io/", docsUrl="https://docs.sentry.io/", requiredFields=["alertEmails", "smtpHost", "smtpFrom"]),
]
