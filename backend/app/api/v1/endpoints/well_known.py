"""
EvenBill App Links, iOS Universal Links, and Public Web Fallback Endpoints.
Mounted at domain root (`/.well-known/*` and `/join/{invite_code}`).
"""

from __future__ import annotations

from datetime import datetime, timezone
import html
import re
from typing import Optional
from urllib.parse import quote

from fastapi import APIRouter, Depends, Query, Request, status
from fastapi.responses import HTMLResponse, JSONResponse
from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncSession

from app.core.config import settings
from app.db.session import get_db
from app.models.group import Group, GroupInvitation, GroupMember

router = APIRouter(include_in_schema=False)

_INVITE_CODE_RE = re.compile(r"^[A-Z0-9]{4,16}$")


def _normalized_fingerprints() -> list[str]:
    clean: list[str] = []
    for raw in settings.ANDROID_APP_LINK_SHA256_FINGERPRINTS or []:
        fp = str(raw).strip().upper()
        if fp and fp not in clean:
            clean.append(fp)
    return clean


@router.get("/.well-known/assetlinks.json")
async def android_asset_links():
    """Serves Android Digital Asset Links statement for App Links verification."""
    payload = [
        {
            "relation": ["delegate_permission/common.handle_all_urls"],
            "target": {
                "namespace": "android_app",
                "package_name": settings.ANDROID_PACKAGE_NAME,
                "sha256_cert_fingerprints": _normalized_fingerprints(),
            },
        }
    ]
    return JSONResponse(
        content=payload,
        headers={"Cache-Control": "public, max-age=3600"},
    )


@router.get("/.well-known/apple-app-site-association")
@router.get("/apple-app-site-association")
async def apple_app_site_association():
    """Serves iOS Associated Domains AASA manifest for Universal Links."""
    team_id = (settings.APPLE_TEAM_ID or "").strip()
    bundle_id = (settings.APPLE_BUNDLE_ID or "com.evenbill.evenbill").strip()
    details = []
    if team_id:
        app_id = f"{team_id}.{bundle_id}"
        details.append(
            {
                "appID": app_id,
                "appIDs": [app_id],
                "paths": ["/join/*"],
                "components": [
                    {
                        "/": "/join/*",
                        "comment": "Open EvenBill group invitation links directly",
                    },
                ],
            }
        )
    payload = {
        "applinks": {
            "apps": [],
            "details": details,
        }
    }
    return JSONResponse(
        content=payload,
        media_type="application/json",
        headers={"Cache-Control": "public, max-age=3600"},
    )


def _build_app_open_href(request: Request, invite_code: str, token: str = "") -> str:
    query_suffix = f"?invite={quote(token)}" if token else ""
    app_uri = f"com.evenbill.evenbill://join/{quote(invite_code)}{query_suffix}"
    ua = (request.headers.get("user-agent") or "").lower()
    if "android" in ua:
        fallback_encoded = quote(settings.PLAY_STORE_URL, safe="")
        pkg = quote(settings.ANDROID_PACKAGE_NAME, safe="")
        return (
            f"intent://join/{quote(invite_code)}{query_suffix}"
            f"#Intent;scheme=com.evenbill.evenbill;package={pkg};"
            f"S.browser_fallback_url={fallback_encoded};end"
        )
    return app_uri


@router.get("/join/{invite_code}", response_class=HTMLResponse)
async def public_join_fallback_page(
    invite_code: str,
    request: Request,
    invite: Optional[str] = Query(default=None, max_length=128),
    db: AsyncSession = Depends(get_db),
):
    """
    Web fallback when an invitation URL is opened on a device without EvenBill installed
    or when Universal/App Links fall back to the browser. Never exposes private member data.
    """
    clean_code = (invite_code or "").strip().upper()
    code_valid_format = bool(_INVITE_CODE_RE.match(clean_code))
    group: Optional[Group] = None
    member_count = 0
    if code_valid_format:
        group_res = await db.execute(
            select(Group).where(Group.invite_code == clean_code, Group.is_archived == False)
        )
        group = group_res.scalar_one_or_none()
        if group is not None:
            member_count = int(
                (
                    await db.execute(
                        select(func.count())
                        .select_from(GroupMember)
                        .where(
                            GroupMember.group_id == group.id,
                            GroupMember.is_active == True,
                        )
                    )
                ).scalar()
                or 0
            )

    if group is None:
        safe_code = html.escape(clean_code) if code_valid_format else ""
        open_href = _build_app_open_href(request, clean_code) if code_valid_format else ""
        open_btn_html = (
            f'<a class="btn" href="{html.escape(open_href)}">Open EvenBill</a>'
            if open_href
            else ""
        )
        code_box_html = (
            f"""<div class="code-box">
      <div class="code-label">Invite Code</div>
      <div class="code-value">{safe_code}</div>
    </div>"""
            if safe_code
            else ""
        )
        html_doc = f"""<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <title>EvenBill — Invitation Unavailable</title>
  <style>
    body {{ font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, sans-serif; background: #F5F7F6; color: #19241F; margin: 0; padding: 24px; }}
    .card {{ max-width: 440px; margin: 40px auto; background: #FFFFFF; border-radius: 20px; border: 1px solid #DFEAE4; padding: 28px; box-shadow: 0 10px 28px rgba(21,60,50,0.08); }}
    .brand {{ font-size: 13px; font-weight: 700; letter-spacing: 0.08em; text-transform: uppercase; color: #153C32; margin-bottom: 12px; }}
    h1 {{ font-size: 22px; margin: 0 0 10px; color: #112A23; }}
    p {{ font-size: 15px; line-height: 1.55; color: #4A6158; margin: 0 0 18px; }}
    .code-box {{ background: #F2F6F4; border: 1px dashed #B8CEC3; border-radius: 12px; padding: 14px; text-align: center; margin: 16px 0 18px; }}
    .code-label {{ font-size: 12px; color: #567066; text-transform: uppercase; letter-spacing: 0.06em; margin-bottom: 4px; }}
    .code-value {{ font-size: 20px; font-weight: 800; letter-spacing: 0.14em; color: #153C32; font-family: ui-monospace, SFMono-Regular, Menlo, monospace; user-select: all; }}
    .btn {{ display: block; text-align: center; background: #153C32; color: #FFFFFF; text-decoration: none; font-weight: 600; padding: 13px 18px; border-radius: 12px; margin-bottom: 10px; }}
    .btn.secondary {{ background: #FFFFFF; color: #153C32; border: 1px solid #C6D8CF; }}
  </style>
</head>
<body>
  <div class="card">
    <div class="brand">EvenBill</div>
    <h1>Invitation Link Unavailable</h1>
    <p>This group invitation link is invalid, expired, or the group is no longer active. Ask the group admin for a fresh invite link or enter the code inside EvenBill.</p>
    {code_box_html}
    {open_btn_html}
    <a class="btn secondary" href="{html.escape(settings.PLAY_STORE_URL)}">Get EvenBill</a>
  </div>
</body>
</html>"""
        return HTMLResponse(
            content=html_doc,
            status_code=status.HTTP_404_NOT_FOUND,
            headers={"X-Robots-Tag": "noindex, nofollow"},
        )

    inv_status_label = "Active Invitation"
    inv_status_detail = "Tap Open EvenBill below to preview this group and join."
    inv_status_bg = "#E6F4EE"
    inv_status_fg = "#153C32"
    can_open = True
    token_for_app = ""

    clean_token = (invite or "").strip()
    if clean_token:
        inv_res = await db.execute(
            select(GroupInvitation).where(
                GroupInvitation.token == clean_token,
                GroupInvitation.group_id == group.id,
            )
        )
        inv = inv_res.scalar_one_or_none()
        now = datetime.now(timezone.utc)
        if inv is None:
            inv_status_label = "Invalid Invitation"
            inv_status_detail = "This personal invitation link is invalid or does not belong to this group."
            inv_status_bg = "#FDECEC"
            inv_status_fg = "#A61B1B"
            can_open = False
        elif inv.status == "REVOKED":
            inv_status_label = "Invitation Revoked"
            inv_status_detail = "This invitation has been revoked by a group member. Ask for a new invite link to join."
            inv_status_bg = "#FDECEC"
            inv_status_fg = "#A61B1B"
            can_open = False
        elif inv.status == "ACCEPTED":
            inv_status_label = "Already Accepted"
            inv_status_detail = "This invitation has already been accepted. Open EvenBill to continue to the group."
            inv_status_bg = "#EEF3F7"
            inv_status_fg = "#24476B"
            token_for_app = clean_token
        else:
            exp_at = inv.expires_at
            if exp_at and exp_at.tzinfo is None:
                exp_at = exp_at.replace(tzinfo=timezone.utc)
            if inv.status == "EXPIRED" or (exp_at and exp_at < now):
                inv_status_label = "Invitation Expired"
                inv_status_detail = "This invitation has expired. Ask the group admin for a fresh invite link or code."
                inv_status_bg = "#FDF3E3"
                inv_status_fg = "#945200"
                can_open = False
            else:
                token_for_app = clean_token

    open_href = _build_app_open_href(request, clean_code, token_for_app)

    safe_group_name = html.escape(group.name)
    safe_group_type = html.escape(group.group_type.title())
    safe_currency = html.escape(group.base_currency)
    safe_code = html.escape(clean_code)
    store_url = html.escape(settings.PLAY_STORE_URL)
    app_store_html = (
        f'<a class="btn secondary" href="{html.escape(settings.APP_STORE_URL)}">Get EvenBill on iOS</a>'
        if settings.APP_STORE_URL
        else ""
    )
    open_btn_html = (
        f'<a class="btn" href="{html.escape(open_href)}">Open EvenBill</a>'
        if can_open
        else ""
    )

    html_doc = f"""<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <title>Join {safe_group_name} on EvenBill</title>
  <style>
    body {{ font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, sans-serif; background: #F5F7F6; color: #19241F; margin: 0; padding: 24px; }}
    .card {{ max-width: 440px; margin: 32px auto; background: #FFFFFF; border-radius: 20px; border: 1px solid #DFEAE4; padding: 28px; box-shadow: 0 10px 28px rgba(21,60,50,0.08); }}
    .brand {{ font-size: 13px; font-weight: 700; letter-spacing: 0.08em; text-transform: uppercase; color: #153C32; margin-bottom: 12px; }}
    .pill {{ display: inline-block; padding: 5px 11px; border-radius: 999px; font-size: 12px; font-weight: 700; background: {inv_status_bg}; color: {inv_status_fg}; margin-bottom: 14px; }}
    h1 {{ font-size: 24px; margin: 0 0 8px; color: #112A23; }}
    .meta {{ font-size: 14px; color: #4A6158; margin: 0 0 10px; }}
    .status-note {{ font-size: 14px; line-height: 1.5; color: #2D423A; margin: 0 0 20px; }}
    .code-box {{ background: #F2F6F4; border: 1px dashed #B8CEC3; border-radius: 12px; padding: 14px; text-align: center; margin: 16px 0 20px; }}
    .code-label {{ font-size: 12px; color: #567066; text-transform: uppercase; letter-spacing: 0.06em; margin-bottom: 4px; }}
    .code-value {{ font-size: 22px; font-weight: 800; letter-spacing: 0.14em; color: #153C32; font-family: ui-monospace, SFMono-Regular, Menlo, monospace; user-select: all; }}
    .btn {{ display: block; text-align: center; background: #153C32; color: #FFFFFF; text-decoration: none; font-weight: 600; padding: 13px 18px; border-radius: 12px; margin-bottom: 10px; }}
    .btn.secondary {{ background: #FFFFFF; color: #153C32; border: 1px solid #C6D8CF; }}
    .hint {{ font-size: 13px; line-height: 1.5; color: #567066; margin: 14px 0 0; }}
  </style>
</head>
<body>
  <div class="card">
    <div class="brand">EvenBill Group Invite</div>
    <div class="pill">{html.escape(inv_status_label)}</div>
    <h1>{safe_group_name}</h1>
    <p class="meta">{safe_group_type} • {safe_currency} • {member_count} active member{"s" if member_count != 1 else ""}</p>
    <p class="status-note">{html.escape(inv_status_detail)}</p>
    {open_btn_html}
    <a class="btn secondary" href="{store_url}">Install EvenBill</a>
    {app_store_html}
    <div class="code-box">
      <div class="code-label">Manual Invite Code</div>
      <div class="code-value">{safe_code}</div>
    </div>
    <p class="hint">Already installed EvenBill? Open the app, go to <strong>Groups &rarr; Join with Invite Code</strong>, and enter <strong>{safe_code}</strong>.</p>
  </div>
</body>
</html>"""
    return HTMLResponse(
        content=html_doc,
        status_code=status.HTTP_200_OK,
        headers={"X-Robots-Tag": "noindex, nofollow"},
    )
