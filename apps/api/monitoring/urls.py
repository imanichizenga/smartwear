from django.urls import path

from . import views as v

urlpatterns = [
    path("readyz", v.ReadyzView.as_view()),
    path("readyz/scheduler", v.SchedulerHealthView.as_view()),
    path("v1/admin/system", v.SystemHealthView.as_view()),
    path("v1/admin/system/alerts", v.AlertListView.as_view()),
    path("v1/admin/system/alerts/<int:aid>/acknowledge", v.AlertAcknowledgeView.as_view()),
    path("v1/admin/system/check", v.RunChecksView.as_view()),
]
