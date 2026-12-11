import os

from celery import Celery
from celery.schedules import crontab
from celery.signals import beat_init, worker_process_init

os.environ.setdefault("DJANGO_SETTINGS_MODULE", "smartwear.settings")
app = Celery("smartwear")
app.config_from_object("django.conf:settings", namespace="CELERY")
app.autodiscover_tasks()

app.conf.beat_schedule = {
    "dispatch-watchdog": {"task": "delivery.tasks.dispatch_watchdog", "schedule": 30.0},
    "publish-scheduled": {"task": "catalog.tasks.publish_scheduled", "schedule": 60.0},
    "apply-scheduled-prices": {"task": "catalog.tasks.apply_scheduled_prices", "schedule": 60.0},
    "drops-live": {"task": "marketing.tasks.notify_live_drops", "schedule": 60.0},
    "wishlist-price-drops": {"task": "marketing.tasks.wishlist_price_drops", "schedule": crontab(minute=15, hour="*/3")},
    "media-orphans": {"task": "media.tasks.cleanup_orphans", "schedule": crontab(minute=40, hour="*/6")},
    "category-counts": {"task": "catalog.tasks.refresh_category_counts", "schedule": crontab(minute="*/15")},
    "prune-pings": {"task": "delivery.tasks.prune_location_pings", "schedule": crontab(minute=5, hour=3)},
    "rider-offboarding": {"task": "delivery.tasks.finish_rider_offboarding", "schedule": crontab(minute=20, hour=3)},
    "abandoned-payments": {"task": "commerce.tasks.expire_unpaid_orders", "schedule": 300.0},
    "reconcile-snippe": {"task": "commerce.tasks.reconcile_snippe_payments", "schedule": 120.0},
    "reconcile-snippe-payouts": {"task": "commerce.tasks.reconcile_snippe_payouts", "schedule": 300.0},
    # Instagram / WhatsApp: the dispatcher runs each sync when its admin-set interval has passed, and expires stories.
    "social-dispatch": {"task": "social.tasks.dispatch", "schedule": 60.0},
    "social-deleted": {"task": "social.tasks.detect_deleted", "schedule": crontab(minute=25)},
    "social-tokens": {"task": "social.tasks.refresh_tokens", "schedule": crontab(minute=10, hour=4)},
    # Monitoring (M10 §4): the heartbeat proves beat + workers are alive; checks raise alerts.
    "monitoring-heartbeat": {"task": "monitoring.tasks.heartbeat", "schedule": 30.0},
    "monitoring-checks": {"task": "monitoring.tasks.run_checks", "schedule": 60.0},
    "monitoring-integrations": {"task": "monitoring.tasks.run_integration_checks", "schedule": 300.0},
}


@worker_process_init.connect
def _sentry_worker(**_):
    from monitoring.sentry import init

    init("celery-worker")


@beat_init.connect
def _sentry_beat(**_):
    from monitoring.sentry import init

    init("celery-beat")
