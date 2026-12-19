import type { TrafficInterval } from '@smartwear/shared';
import type { Tone } from '@/components/ui/primitives';
import type { MediaOut } from './types';
import type { LatLng } from './geo';

export type OrderStatus =
  | 'PENDING_PAYMENT' | 'CONFIRMED' | 'PREPARING' | 'READY_FOR_PICKUP' | 'ASSIGNED' | 'PICKED_UP' | 'ON_THE_WAY' | 'ARRIVED' | 'DELIVERED' | 'CANCELLED' | 'REFUNDED' | 'FAILED';
export type JobStatus = 'SEARCHING' | 'OFFERED' | 'ACCEPTED' | 'STARTED' | 'AT_STORE' | 'PICKED_UP' | 'EN_ROUTE' | 'ARRIVED' | 'COMPLETED' | 'CANCELLED' | 'NO_RIDER';
export type Presence = 'OFFLINE' | 'IDLE' | 'ASSIGNED' | 'EN_ROUTE';

export interface Sla {
  level: 'ok' | 'warning' | 'danger';
  label: string | null;
}

export interface OrderRow {
  id: string;
  number: string;
  status: OrderStatus;
  statusLabel: string;
  placedAt: string;
  customer: { id: string; name: string; phone: string; type: string };
  store: string;
  total: number;
  currency: string;
  items: number;
  payment: { method: string; status: string };
  fulfilment: 'delivery' | 'pickup';
  area: string | null;
  delivery: { status: JobStatus; rider: string | null } | null;
  sla: Sla;
  promisedBy: string | null;
  ready: boolean;
  /** Maps §6: signed link to a small branded static map (store → drop-off, live route while delivering). */
  mapThumb?: string | null;
}

export interface RiderPublic {
  id: string;
  name: string;
  firstName: string;
  photo: MediaOut | null;
  rating: number;
  deliveries: number;
  vehicle: { type: string; plate: string; color: string; make: string } | null;
  phone?: string;
}

export interface OrderDetail {
  id: string;
  number: string;
  status: OrderStatus;
  statusLabel: string;
  placedAt: string;
  currency: string;
  subtotal: number;
  discount: number;
  deliveryFee: number;
  tax: number;
  total: number;
  savings: number;
  promoCode: string | null;
  fulfilment: 'delivery' | 'pickup';
  deliveryOption: { id: string; kind: string; name: string; etaMinMinutes: number; etaMaxMinutes: number } | null;
  store: { id: string; name: string; address: string; location: LatLng; phone: string | null };
  destination: { location: LatLng; label: string; area: string | null; landmark: string | null } | null;
  /** How the shopper gave the location; manual orders carry written details (and may have no coordinates). */
  location?: { mode: 'automatic' | 'manual'; details: string | null; notes: string | null; hasCoordinates: boolean; accuracyMeters: number | null };
  eta: { minMinutes: number | null; maxMinutes: number | null; promisedBy: string | null; liveSeconds: number | null };
  payment: { method: string; status: string; checkoutUrl: string | null };
  items: { id: number; productId: string | null; title: string; brand: string | null; options: string; sku: string; image: MediaOut | null; qty: number; unitPrice: number; retailUnitPrice: number; basis: string; tier: { minQty: number } | null; lineTotal: number; savings: number }[];
  delivery: {
    status: JobStatus;
    rider: RiderPublic | null;
    riderLocation: (LatLng & { heading: number | null; at: string | null }) | null;
    route: string | null;
    routeLeg: string | null;
    distanceMeters: number | null;
    searchingSince: string | null;
    timeline: Record<'accepted' | 'at_store' | 'picked_up' | 'en_route' | 'arrived' | 'completed', string | null>;
  } | null;
  pin: string | null;
  customer: { id: string; name: string; phone: string; email: string | null; customerType: string };
  contact: { name: string; phone: string };
  extraFields: Record<string, string>;
  feeBreakdown: Record<string, unknown>;
  adminNotes: string;
  cancelReason: string | null;
  events: { type: string; from: string | null; to: string | null; actor: string; actorId: string; data: Record<string, unknown>; at: string }[];
  payments: { id: string; method: string; provider: string; status: string; amount: number; reference: string; providerRef: string; paidAt: string | null; refunded: number }[];
  allowedTransitions: OrderStatus[];
  sla: Sla;
}

export interface RiderDeletion {
  requestedAt: string | null;
  source: 'app' | 'web' | 'admin' | null;
  erasedAt: string | null;
  unpaid: number;
  pendingPayouts: number;
  ready: boolean;
}

export interface RiderAdmin {
  /** Maps §4: optimised stops while holding two or more orders (Live Operations board only). */
  plan?: RiderPlan | null;
  deletion: RiderDeletion | null;
  id: string;
  userId: string;
  name: string;
  phone: string;
  status: 'PENDING' | 'ACTIVE' | 'SUSPENDED' | 'OFFBOARDED';
  presence: Presence;
  photo: MediaOut | null;
  rating: number;
  ratingCount: number;
  deliveries: number;
  vehicle: { type: string; plate: string; color: string; make: string } | null;
  zone: { id: string; name: string } | null;
  homeStore: { id: string; name: string } | null;
  /** Every store the rider takes jobs from, home store first. Dispatch searches the job's store, then the next closest. */
  stores: { id: string; name: string }[];
  location: (LatLng & { heading: number | null; at: string | null; speed?: number | null; battery?: number | null }) | null;
  documentAlerts: { kind: string; expiresAt: string; expired: boolean }[];
  invitedAt: string | null;
  approvedAt: string | null;
  signedIn: boolean;
  /** Reported by the Room Of Jeans Rider app. */
  app: { version: string | null; platform: 'android' | 'ios' | null; pushEnabled: boolean | null; location: 'always' | 'while_in_use' | 'denied' | 'off' | null; seenAt: string | null; outdated: boolean };
}

export interface DispatchJob {
  jobId: string;
  orderId: string;
  number: string;
  status: JobStatus;
  orderStatus: OrderStatus;
  placedAt: string;
  store: { id: string; name: string; location?: LatLng };
  dropoff: LatLng & { area: string };
  customer?: { name: string };
  rider: { id: string; name: string; presence?: Presence } | null;
  etaSeconds: number | null;
  /** When the live ETA lands (ETA refresh time + seconds). */
  etaAt?: string | null;
  route: string | null;
  routeLeg?: 'to_store' | 'to_client' | null;
  /** Maps §4: Google's speed reading intervals on `route` (polyline point ranges). */
  routeTraffic?: TrafficInterval[];
  searchingSince: string | null;
  /** The latest step (accepted, started, at store…) — "stuck" counts from here. */
  lastStepAt?: string;
  promisedBy?: string | null;
  ready: boolean;
  sla: Sla;
  /** Why it needs a dispatcher (server view at snapshot time; the client re-evaluates as time passes). */
  problems?: ('no_rider' | 'stuck' | 'rider_offline' | 'location_lost' | 'eta_blown')[];
  total: number;
  currency?: string;
  paymentMethod?: string;
  paid?: boolean;
  items: number;
  pendingOffers: number;
}
export interface DispatchStore {
  id: string;
  name: string;
  code: string;
  location: LatLng;
  kind: string;
}
export interface Zone {
  id: string;
  name: string;
  polygon: [number, number][];
  flatFee: number | null;
  surcharge: number;
  serviceable: boolean;
  priority: number;
  color: string;
  isActive: boolean;
}
export interface DispatchBoard {
  mode: 'auto' | 'manual' | 'hybrid';
  stores: DispatchStore[];
  riders: RiderAdmin[];
  jobs: DispatchJob[];
  zones: Zone[];
  serverTime?: string;
  problemSettings: { stuckMinutes: number; riderSilentMinutes: number; etaGraceMinutes: number; noRiderAlertMinutes: number };
}

/** Live Operations drawer: GET /admin/dispatch/jobs/<id>. */
export interface LiveJobDetail {
  job: DispatchJob & {
    steps: Record<'accepted' | 'started' | 'at_store' | 'picked_up' | 'en_route' | 'arrived' | 'completed' | 'cancelled', string | null>;
    cancelReason: string | null;
    distanceMeters: number;
    earning: number;
    /** Delivery steps an admin may take from here (server state machine). */
    allowed: JobStatus[];
  };
  order: OrderDetail;
  client: { id: string | null; name: string; phone: string; address: string; area: string; landmark: string; location: LatLng; pastOrders: number };
  rider: (RiderAdmin & { speedMps: number | null; battery: number | null; lastSeenAt: string | null; today: { jobId: string; orderId: string; number: string; status: JobStatus; earning: number; at: string }[] }) | null;
}
export interface FinishedJob {
  jobId: string;
  orderId: string;
  number: string;
  status: JobStatus;
  store: { id: string; name: string };
  dropoff: LatLng & { area: string };
  rider: { id: string; name: string } | null;
  finishedAt: string;
  acceptedAt: string | null;
  minutes: number;
  distanceMeters: number;
  total: number;
  points: number;
}
export interface JobReplay {
  jobId: string;
  number: string;
  status: JobStatus;
  rider: { id: string; name: string } | null;
  store: { name: string; location: LatLng };
  dropoff: LatLng;
  steps: Partial<Record<'accepted' | 'started' | 'at_store' | 'picked_up' | 'en_route' | 'arrived' | 'completed' | 'cancelled', string>>;
  points: (LatLng & { heading: number | null; speed: number | null; at: string })[];
  /** Maps §4: the finished trip snapped to roads (Roads API) and its measured length. */
  snapped?: string | null;
  travelledMeters?: number | null;
}

/** Maps §4 batching: a rider's optimised stops (GET /admin/dispatch board `riders[].plan`). */
export interface RiderPlanStop {
  jobId: string;
  number: string;
  kind: 'pickup' | 'dropoff';
  etaAt: string | null;
  store?: string;
  area?: string;
}
export interface RiderPlan {
  stops: RiderPlanStop[];
  source: 'google' | 'local';
  totalSeconds: number;
  lateSeconds: number;
  at?: string;
}

/** Live Operations → assign: idle riders ranked by travel time to the store (Routes API matrix). */
export interface RiderSuggestion {
  riderId: string;
  name: string;
  presence: string;
  activeJobs: number;
  travelSeconds: number | null;
  travelMeters: number | null;
  straightMeters: number | null;
  /** "routes" = road time with traffic; "estimate" = straight-line fallback. */
  source: 'routes' | 'estimate';
}

const ORDER_TONE: Record<OrderStatus, Tone> = {
  PENDING_PAYMENT: 'warning', CONFIRMED: 'info', PREPARING: 'accent', READY_FOR_PICKUP: 'accent', ASSIGNED: 'ink', PICKED_UP: 'ink', ON_THE_WAY: 'ink', ARRIVED: 'ink',
  DELIVERED: 'success', CANCELLED: 'neutral', REFUNDED: 'neutral', FAILED: 'danger',
};
export const orderTone = (s: string): Tone => ORDER_TONE[s as OrderStatus] ?? 'neutral';

const JOB_LABEL: Record<JobStatus, string> = {
  SEARCHING: 'Finding rider', OFFERED: 'Offer out', ACCEPTED: 'Assigned — waiting to start', STARTED: 'To store', AT_STORE: 'At store', PICKED_UP: 'Picked up', EN_ROUTE: 'On the way', ARRIVED: 'Arrived', COMPLETED: 'Delivered', CANCELLED: 'Cancelled', NO_RIDER: 'No rider',
};
/** In manual dispatch (the default) a waiting job isn't searching — it is waiting for an admin: "To assign". */
export const jobLabel = (s: string, mode?: DispatchBoard['mode']) => (mode === 'manual' && s === 'SEARCHING' ? 'To assign' : JOB_LABEL[s as JobStatus] ?? s);
export const jobTone = (s: string): Tone => (s === 'NO_RIDER' ? 'danger' : s === 'SEARCHING' || s === 'OFFERED' ? 'warning' : s === 'COMPLETED' ? 'success' : s === 'CANCELLED' ? 'neutral' : 'ink');

export const presenceState = (p: Presence) => (p === 'IDLE' ? 'idle' : p === 'ASSIGNED' ? 'assigned' : p === 'EN_ROUTE' ? 'en_route' : 'offline') as 'idle' | 'assigned' | 'en_route' | 'offline';
export const presenceLabel: Record<Presence, string> = { OFFLINE: 'Offline', IDLE: 'Idle', ASSIGNED: 'Assigned', EN_ROUTE: 'On a delivery' };
export const VEHICLES: Record<string, string> = { MOTORBIKE: 'Motorbike', BICYCLE: 'Bicycle', CAR: 'Car', ON_FOOT: 'On foot' };
export const PAYMENT_LABEL: Record<string, string> = { CASH_ON_DELIVERY: 'Cash on delivery', MOBILE_MONEY: 'Mobile money', CARD: 'Card' };
export const PROVIDER_LABEL: Record<string, string> = { cash: 'Cash', snippe: 'Snippe', beem_checkout: 'Beem Checkout' };
export const paymentTone = (s: string): Tone => (s === 'PAID' ? 'success' : s === 'PENDING' ? 'warning' : s === 'FAILED' ? 'danger' : 'neutral');
