from django.urls import path

from . import views as v
from . import views_launch as lv

urlpatterns = [
    path("health", v.HealthView.as_view()),
    path("healthz", v.HealthView.as_view()),  # liveness: the process answers (no DB, no Redis)
    path("ready", v.ReadyView.as_view()),
    path("v1/config/public", v.PublicConfigView.as_view()),
    path("v1/admin/maps/config", v.AdminMapsConfigView.as_view()),
    path("v1/telemetry/map", v.MapTelemetryView.as_view()),
    path("v1/admin/telemetry/map", v.AdminMapTelemetryView.as_view()),
    path("v1/admin/settings", v.SettingsGroupsView.as_view()),
    path("v1/admin/settings/status", v.IntegrationStatusView.as_view()),
    path("v1/admin/settings/<str:group>", v.SettingsGroupView.as_view()),
    path("v1/admin/settings/<str:group>/reveal", v.SettingsRevealView.as_view()),
    path("v1/admin/settings/<str:group>/test", v.SettingsTestView.as_view()),
    path("v1/admin/audit", v.AuditLogView.as_view()),
    path("v1/analytics/events", lv.AnalyticsEventsView.as_view()),
    path("v1/launch/notify", lv.LaunchNotifyView.as_view()),
    path("v1/admin/launch", lv.AdminLaunchView.as_view()),
    path("v1/admin/launch/clean-demo", lv.AdminCleanDemoView.as_view()),
    path("v1/admin/launch/waitlist", lv.AdminWaitlistView.as_view()),
]
