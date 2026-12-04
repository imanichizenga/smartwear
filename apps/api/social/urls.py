from django.urls import path

from . import views as v

urlpatterns = [
    path("webhooks/meta/whatsapp", v.WhatsAppWebhookView.as_view()),
    path("webhooks/meta/instagram", v.InstagramWebhookView.as_view()),
    path("social/posts", v.PostsView.as_view()),
    path("social/posts/<uuid:pid>", v.PostView.as_view()),
    path("social/instagram/oauth/callback", v.InstagramOAuthCallbackView.as_view()),
    path("admin/social/instagram/connect", v.InstagramConnectView.as_view()),
    path("admin/social/meta", v.MetaInfoView.as_view()),
    path("admin/social/meta/verify-token", v.RegenerateVerifyTokenView.as_view()),
    path("admin/social/overview", v.AdminSocialOverviewView.as_view()),
    path("admin/social/items", v.AdminSocialItemsView.as_view()),
    path("admin/social/items/<uuid:iid>", v.AdminSocialItemView.as_view()),
    path("admin/social/items/<uuid:iid>/retry", v.AdminSocialRetryView.as_view()),
    path("admin/social/import", v.AdminSocialImportView.as_view()),
    path("admin/social/whatsapp", v.AdminWhatsAppView.as_view()),
    path("admin/social/whatsapp/status", v.AdminWhatsAppStatusView.as_view()),
    path("admin/social/whatsapp/test-message", v.AdminWhatsAppTestMessageView.as_view()),
]
