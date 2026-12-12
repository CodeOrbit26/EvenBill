"""
EvenBill Transactional Email Delivery Service
Supports honest SMTP, Resend HTTP API, and explicit MOCK test delivery without ever
reporting delivery success when no active email transport succeeded.
"""

from __future__ import annotations

import asyncio
from dataclasses import dataclass
from datetime import datetime
from email.message import EmailMessage
import html
import logging
import smtplib
from typing import Awaitable, Callable, Optional

import httpx

from app.core.config import settings
from app.core.logging import redact_sensitive_data

logger = logging.getLogger(__name__)


@dataclass(frozen=True)
class EmailDeliveryResult:
    delivered: bool
    status: str  # SENT | MOCK_SENT | NOT_CONFIGURED | FAILED
    message: str


TestInvitationEmailSender = Callable[
    [str, str, str, str, str, Optional[datetime]],
    Awaitable[EmailDeliveryResult],
]


class EmailService:
    _test_sender: Optional[TestInvitationEmailSender] = None

    @classmethod
    def set_test_sender(cls, sender: Optional[TestInvitationEmailSender]) -> None:
        cls._test_sender = sender

    @classmethod
    def build_group_invite_url(
        cls,
        *,
        invite_code: str,
        invite_token: Optional[str] = None,
    ) -> str:
        base = (settings.APP_PUBLIC_BASE_URL or "https://evenbill-api.onrender.com").strip().rstrip("/")
        clean_code = invite_code.strip().upper()
        if invite_token and invite_token.strip():
            return f"{base}/join/{clean_code}?invite={invite_token.strip()}"
        return f"{base}/join/{clean_code}"

    @classmethod
    def _provider_name(cls) -> str:
        return (settings.EMAIL_PROVIDER or "").strip().upper()

    @classmethod
    def is_real_email_configured(cls) -> bool:
        provider = cls._provider_name()
        if provider == "RESEND":
            return bool((settings.RESEND_API_KEY or "").strip())
        if provider in ("SMTP", "MAILPIT", "SES"):
            host = (settings.SMTP_HOST or "").strip().lower()
            if not host:
                return False
            if provider in ("SMTP", "SES") and host in ("localhost", "127.0.0.1"):
                return bool((settings.SMTP_USER or "").strip())
            return True
        return False

    @classmethod
    async def send_group_invitation(
        cls,
        *,
        recipient: str,
        inviter_name: str,
        group_name: str,
        invite_code: str,
        invite_url: str,
        expires_at: Optional[datetime] = None,
    ) -> EmailDeliveryResult:
        if cls._test_sender is not None:
            return await cls._test_sender(
                recipient,
                inviter_name,
                group_name,
                invite_code,
                invite_url,
                expires_at,
            )

        provider = cls._provider_name()
        if provider == "MOCK":
            return EmailDeliveryResult(
                delivered=False,
                status="MOCK_SENT",
                message="Invitation created. Email delivery is running in mock/sandbox mode; share the link or invite code directly.",
            )

        if not cls.is_real_email_configured():
            return EmailDeliveryResult(
                delivered=False,
                status="NOT_CONFIGURED",
                message="Invitation saved. Email delivery provider is not configured on this server; share the link or invite code directly.",
            )

        safe_inviter = html.escape(inviter_name or "A friend")
        safe_group = html.escape(group_name or "EvenBill Group")
        safe_code = html.escape(invite_code.upper().strip())
        safe_url = html.escape(invite_url)
        expiry_line = (
            f"This invitation expires on {expires_at.strftime('%Y-%m-%d')}."
            if expires_at is not None
            else ""
        )
        subject = f"{inviter_name} invited you to join '{group_name}' on EvenBill"
        html_body = f"""
        <html>
          <body style="font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif; line-height: 1.6; color: #19241F; background: #F7FAF8; padding: 24px;">
            <div style="max-width: 520px; margin: 0 auto; background: #FFFFFF; border-radius: 16px; border: 1px solid #E2ECE6; padding: 24px;">
              <h2 style="margin-top: 0; color: #153C32;">You're invited to {safe_group}</h2>
              <p><strong>{safe_inviter}</strong> invited you to share and split expenses together on <strong>EvenBill</strong>.</p>
              <p style="margin: 20px 0;">
                <a href="{safe_url}" style="background-color: #153C32; color: #FFFFFF; padding: 12px 22px; text-decoration: none; border-radius: 10px; display: inline-block; font-weight: 600;">
                  Join {safe_group}
                </a>
              </p>
              <p style="font-size: 13px; color: #4A6158;">Or open EvenBill and enter invite code: <strong style="letter-spacing: 1px;">{safe_code}</strong></p>
              <p style="font-size: 12px; color: #6B8378; word-break: break-all;">Invite link: {safe_url}</p>
              <p style="font-size: 12px; color: #6B8378;">{html.escape(expiry_line)}</p>
            </div>
          </body>
        </html>
        """
        text_body = (
            f"{inviter_name} invited you to join '{group_name}' on EvenBill.\n\n"
            f"Open link: {invite_url}\n"
            f"Or enter invite code in EvenBill: {invite_code.upper().strip()}\n"
            f"{expiry_line}"
        ).strip()

        if provider == "RESEND":
            return await cls._send_via_resend(
                recipient=recipient,
                subject=subject,
                html_body=html_body,
                text_body=text_body,
            )

        return await cls._send_via_smtp(
            recipient=recipient,
            subject=subject,
            html_body=html_body,
            text_body=text_body,
        )

    @classmethod
    async def _send_via_resend(
        cls,
        *,
        recipient: str,
        subject: str,
        html_body: str,
        text_body: str,
    ) -> EmailDeliveryResult:
        api_key = (settings.RESEND_API_KEY or "").strip()
        if not api_key:
            return EmailDeliveryResult(
                delivered=False,
                status="NOT_CONFIGURED",
                message="RESEND_API_KEY is not configured on the server.",
            )
        from_header = f"{settings.EMAILS_FROM_NAME} <{settings.EMAILS_FROM_EMAIL}>"
        try:
            async with httpx.AsyncClient(timeout=8.0) as client:
                resp = await client.post(
                    "https://api.resend.com/emails",
                    headers={
                        "Authorization": f"Bearer {api_key}",
                        "Content-Type": "application/json",
                    },
                    json={
                        "from": from_header,
                        "to": [recipient],
                        "subject": subject,
                        "html": html_body,
                        "text": text_body,
                    },
                )
            if resp.status_code in (200, 201):
                return EmailDeliveryResult(
                    delivered=True,
                    status="SENT",
                    message=f"Invitation email sent to {recipient}.",
                )
            logger.warning(
                "[EmailService] Resend returned HTTP %s during invitation delivery.",
                resp.status_code,
            )
            return EmailDeliveryResult(
                delivered=False,
                status="FAILED",
                message="Invitation saved, but email delivery failed. Share the invite link or code directly.",
            )
        except Exception as exc:
            logger.warning(
                "[EmailService] Resend invitation delivery failed: %s",
                redact_sensitive_data(str(exc)),
            )
            return EmailDeliveryResult(
                delivered=False,
                status="FAILED",
                message="Invitation saved, but email delivery failed. Share the invite link or code directly.",
            )

    @classmethod
    async def _send_via_smtp(
        cls,
        *,
        recipient: str,
        subject: str,
        html_body: str,
        text_body: str,
    ) -> EmailDeliveryResult:
        def _send_sync() -> None:
            msg = EmailMessage()
            msg["Subject"] = subject
            msg["From"] = f"{settings.EMAILS_FROM_NAME} <{settings.EMAILS_FROM_EMAIL}>"
            msg["To"] = recipient
            msg.set_content(text_body)
            msg.add_alternative(html_body, subtype="html")

            if settings.SMTP_USE_SSL:
                with smtplib.SMTP_SSL(settings.SMTP_HOST, settings.SMTP_PORT, timeout=6) as server:
                    if settings.SMTP_USER and settings.SMTP_PASSWORD:
                        server.login(settings.SMTP_USER, settings.SMTP_PASSWORD)
                    server.send_message(msg)
            else:
                with smtplib.SMTP(settings.SMTP_HOST, settings.SMTP_PORT, timeout=6) as server:
                    if settings.SMTP_USE_TLS:
                        try:
                            server.starttls()
                        except smtplib.SMTPNotSupportedError:
                            if settings.ENVIRONMENT.lower() in ("production", "staging"):
                                raise
                    if settings.SMTP_USER and settings.SMTP_PASSWORD:
                        server.login(settings.SMTP_USER, settings.SMTP_PASSWORD)
                    server.send_message(msg)

        try:
            await asyncio.to_thread(_send_sync)
            return EmailDeliveryResult(
                delivered=True,
                status="SENT",
                message=f"Invitation email sent to {recipient}.",
            )
        except Exception as exc:
            logger.warning(
                "[EmailService] SMTP invitation delivery failed (%s): %s",
                type(exc).__name__,
                redact_sensitive_data(str(exc)),
            )
            return EmailDeliveryResult(
                delivered=False,
                status="FAILED",
                message="Invitation saved, but email delivery could not reach the recipient's mail server. Share the invite link or code directly.",
            )
