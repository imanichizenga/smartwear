"""Who hears about an alert (M10 §4): email to Settings → Monitoring → alert emails (SMTP), SMS through Beem to the
alert phones for the severities chosen there. Failures are logged and never raised."""
from __future__ import annotations

import logging

from django.core.mail import EmailMessage, get_connection

from core import settings_service

logger = logging.getLogger("smartwear.monitoring")


def _admin_url() -> str:
    return (settings_service.get("branding").adminUrl or "").rstrip("/")


def email(subject: str, body: str) -> tuple[bool, str]:
    cfg = settings_service.get("monitoring")
    to = [e for e in cfg.alertEmails if "@" in e]
    if not to:
        return False, "No alert emails set"
    if not cfg.smtpHost or not cfg.smtpFrom:
        return False, "SMTP is not configured (Settings → Monitoring)"
    try:
        conn = get_connection(
            "django.core.mail.backends.smtp.EmailBackend",
            host=cfg.smtpHost, port=cfg.smtpPort, username=cfg.smtpUsername or None, password=cfg.smtpPassword or None,
            use_tls=cfg.smtpUseTls and cfg.smtpPort != 465, use_ssl=cfg.smtpPort == 465, timeout=15,
        )
        EmailMessage(subject=subject, body=body, from_email=cfg.smtpFrom, to=to, connection=conn).send()
        return True, f"Sent to {len(to)}"
    except Exception as e:  # noqa: BLE001
        logger.warning("Alert email failed: %s", e)
        return False, str(e)[:200]


def sms(text: str) -> tuple[bool, str]:
    from accounts.phone import normalize_phone
    from core.integrations.beem import BeemClient

    cfg = settings_service.get("monitoring")
    phones = []
    for p in cfg.alertPhones:
        try:
            phones.append(normalize_phone(p))
        except Exception:  # noqa: BLE001, S112
            continue
    if not phones:
        return False, "No alert phones set"
    client = BeemClient(settings_service.get("sms.beem"))
    if not client.configured:
        return False, "SMS (Beem) is not configured"
    try:
        r = client.send_sms(phones, text[:300])
        return bool(r.ok), r.message or ("Sent" if r.ok else "Not accepted")
    except Exception as e:  # noqa: BLE001
        logger.warning("Alert SMS failed: %s", e)
        return False, str(e)[:200]


def alert(a, event: str) -> dict:
    """event: opened | reminder | resolved. Email always; SMS only for opened/reminder at a chosen severity."""
    cfg = settings_service.get("monitoring")
    brand = settings_service.get("branding").storeName or "Room Of Jeans"
    word = {"opened": "", "reminder": "Still open: ", "resolved": "Resolved: "}[event]
    sev = a.severity.upper()
    link = f"{_admin_url()}/system" if _admin_url() else "Admin → System health"
    subject = f"[{brand}] {sev if event != 'resolved' else 'OK'} — {word}{a.title}"
    body = f"{a.title}\n\n{a.detail}\n\nSeverity: {a.severity}\nFirst seen: {a.opened_at:%Y-%m-%d %H:%M} UTC\n\n{link}\n"
    out = {"email": email(subject, body)}
    if event != "resolved" and a.severity in cfg.smsSeverities:
        out["sms"] = sms(f"{brand} {sev}: {word}{a.title}. {link}")
    return out
