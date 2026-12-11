from django.urls import path

from . import views as v

urlpatterns = [
    path("legal", v.LegalIndexView.as_view()),
    path("legal/<slug:slug>", v.LegalDocumentView.as_view()),
    path("me/legal", v.MyLegalView.as_view()),
    path("account/delete/request", v.AccountDeletionRequestView.as_view()),
    path("account/delete/confirm", v.AccountDeletionConfirmView.as_view()),
    path("admin/legal/preview", v.AdminLegalPreviewView.as_view()),
]
