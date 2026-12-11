from django.urls import path

from . import views as v

urlpatterns = [
    path("push-tokens", v.PushTokenView.as_view()),
    path("me/notifications", v.InboxView.as_view()),
    path("me/notifications/unread-count", v.UnreadCountView.as_view()),
    path("notifications/unread-count", v.UnreadCountView.as_view()),
    path("chat/threads", v.ThreadsView.as_view()),
    path("chat/support", v.SupportHubView.as_view()),
    path("chat/threads/<uuid:tid>/messages", v.ThreadMessagesView.as_view()),
    path("chat/threads/<uuid:tid>/read", v.ThreadReadView.as_view()),
    path("admin/support", v.AdminSupportInboxView.as_view()),
    path("admin/support/<uuid:tid>", v.AdminThreadView.as_view()),
    path("admin/orders/<uuid:oid>/chat", v.AdminOrderChatView.as_view()),
    path("calls", v.CallsView.as_view()),
    path("calls/<uuid:cid>/<str:action>", v.CallActionView.as_view()),
    path("admin/push-devices", v.AdminPushTokenStatusView.as_view()),
    path("admin/push/outbox", v.AdminPushOutboxView.as_view()),
]
