"""
Read-only Render runtime, outbound IP/geolocation, and Gemini Developer API diagnostics.
Strictly sanitizes all strings so GEMINI_API_KEY and sensitive tokens are never exposed.
"""

from __future__ import annotations

import asyncio
import json
import os
import platform
import socket
import time
from typing import Any, Dict, List, Optional

import httpx
import websockets

from app.core.config import settings
from app.services.voice_gemini_live import (
    build_gemini_live_upstream_url,
    build_gemini_setup_payload,
    normalize_gemini_model_resource,
)
from app.services.voice_provider import resolve_gemini_api_key, sanitize_voice_error
from app.services.voice_service import build_phase1_voice_instructions

_SAFE_RENDER_ENV_KEYS = (
    "RENDER",
    "RENDER_SERVICE_ID",
    "RENDER_SERVICE_NAME",
    "RENDER_SERVICE_TYPE",
    "RENDER_REGION",
    "RENDER_INSTANCE_ID",
    "RENDER_EXTERNAL_HOSTNAME",
    "RENDER_DISCOVERY_SERVICE",
    "RENDER_GIT_BRANCH",
    "TZ",
)


def collect_safe_runtime_metadata() -> Dict[str, Any]:
    render_env = {
        key: os.getenv(key)
        for key in _SAFE_RENDER_ENV_KEYS
        if os.getenv(key)
    }
    git_commit = os.getenv("RENDER_GIT_COMMIT")
    if git_commit:
        render_env["RENDER_GIT_COMMIT_SHORT"] = git_commit.strip()[:7]
    return {
        "hostname": platform.node(),
        "timezone": list(time.tzname),
        "render_env": render_env,
        "voice_provider_mode": settings.VOICE_PROVIDER,
        "gemini_api_base_url": settings.GEMINI_API_BASE_URL,
        "gemini_live_model": settings.GEMINI_LIVE_MODEL,
        "gemini_rest_model": settings.GEMINI_VOICE_INTELLIGENCE_MODEL,
    }


def inspect_gemini_dns() -> Dict[str, Any]:
    host = "generativelanguage.googleapis.com"
    try:
        records = socket.getaddrinfo(host, 443, type=socket.SOCK_STREAM)
    except OSError as exc:
        return {"host": host, "error": type(exc).__name__}

    v4: List[str] = []
    v6: List[str] = []
    order: List[str] = []
    for family, _socktype, _proto, _canonname, sockaddr in records:
        ip = str(sockaddr[0])
        if family == socket.AF_INET:
            order.append("AF_INET")
            if ip not in v4:
                v4.append(ip)
        elif family == socket.AF_INET6:
            order.append("AF_INET6")
            if ip not in v6:
                v6.append(ip)
    return {
        "host": host,
        "resolution_order_head": order[:6],
        "ipv4": v4[:4],
        "ipv6": v6[:4],
    }


async def _fetch_public_ip(
    urls: List[str],
    *,
    local_address: Optional[str] = None,
    timeout: float = 4.5,
) -> Dict[str, Any]:
    transport = httpx.AsyncHTTPTransport(local_address=local_address) if local_address else None
    async with httpx.AsyncClient(transport=transport, timeout=timeout) as client:
        last_err: Optional[str] = None
        for url in urls:
            try:
                resp = await client.get(url)
                if resp.status_code == 200:
                    text = resp.text.strip()
                    if text.startswith("{"):
                        ip_val = str(resp.json().get("ip") or "").strip()
                    else:
                        ip_val = text
                    if ip_val:
                        return {"ok": True, "ip": ip_val, "source": url}
                last_err = f"http_{resp.status_code}"
            except Exception as exc:
                last_err = f"{type(exc).__name__}: {exc}"
        return {"ok": False, "ip": None, "error": sanitize_voice_error(last_err)}


async def _lookup_ip_geo(ip: Optional[str]) -> Dict[str, Any]:
    if not ip:
        return {"ok": False, "error": "no_ip"}
    async with httpx.AsyncClient(timeout=4.5) as client:
        for url in (f"https://ipwho.is/{ip}", f"https://ipapi.co/{ip}/json/"):
            try:
                resp = await client.get(url)
                if resp.status_code != 200:
                    continue
                data = resp.json()
                if not isinstance(data, dict):
                    continue
                if "ipwho.is" in url and data.get("success") is False:
                    continue
                conn = data.get("connection") if isinstance(data.get("connection"), dict) else {}
                return {
                    "ok": True,
                    "ip": ip,
                    "country": data.get("country") or data.get("country_name"),
                    "country_code": data.get("country_code"),
                    "region": data.get("region"),
                    "city": data.get("city"),
                    "asn": conn.get("asn") or data.get("asn"),
                    "org": conn.get("org") or conn.get("isp") or data.get("org"),
                    "source": url,
                }
            except Exception:
                continue
    return {"ok": False, "ip": ip, "error": "geo_lookup_failed"}


async def _probe_models_api(api_key: str) -> Dict[str, Any]:
    base_url = settings.GEMINI_API_BASE_URL.rstrip("/")
    url = f"{base_url}/v1beta/models?pageSize=100"
    headers = {"x-goog-api-key": api_key}
    transport = httpx.AsyncHTTPTransport(local_address="0.0.0.0")
    try:
        async with httpx.AsyncClient(transport=transport, timeout=6.0) as client:
            resp = await client.get(url, headers=headers)
        body_json = None
        try:
            body_json = resp.json()
        except Exception:
            pass
        if resp.status_code >= 400:
            err_msg = ""
            err_status = ""
            if isinstance(body_json, dict) and isinstance(body_json.get("error"), dict):
                err_msg = str(body_json["error"].get("message") or "")
                err_status = str(body_json["error"].get("status") or "")
            else:
                err_msg = resp.text[:220]
            return {
                "ok": False,
                "status": resp.status_code,
                "upstream_status": err_status or None,
                "error": sanitize_voice_error(err_msg, api_key),
            }
        data = body_json if isinstance(body_json, dict) else {}
        models = data.get("models") if isinstance(data, dict) else []
        by_name: Dict[str, List[str]] = {}
        bidi_models: List[str] = []
        for item in models if isinstance(models, list) else []:
            if not isinstance(item, dict):
                continue
            name = str(item.get("name") or "")
            methods = [str(m) for m in (item.get("supportedGenerationMethods") or [])]
            by_name[name] = methods
            if "bidiGenerateContent" in methods:
                bidi_models.append(name)

        rest_target = normalize_gemini_model_resource(settings.GEMINI_VOICE_INTELLIGENCE_MODEL)
        live_target = normalize_gemini_model_resource(settings.GEMINI_LIVE_MODEL)
        return {
            "ok": True,
            "status": resp.status_code,
            "total_models": len(by_name),
            "rest_model": rest_target,
            "rest_model_present": rest_target in by_name,
            "rest_model_methods": by_name.get(rest_target, []),
            "live_model": live_target,
            "live_model_present": live_target in by_name,
            "live_model_methods": by_name.get(live_target, []),
            "bidi_models": bidi_models[:12],
        }
    except Exception as exc:
        return {
            "ok": False,
            "status": None,
            "error": sanitize_voice_error(f"{type(exc).__name__}: {exc}", api_key),
        }


async def _probe_single_model_get(api_key: str, model_name: str) -> Dict[str, Any]:
    resource = normalize_gemini_model_resource(model_name)
    url = f"{settings.GEMINI_API_BASE_URL.rstrip('/')}/v1beta/{resource}"
    headers = {"x-goog-api-key": api_key}
    transport = httpx.AsyncHTTPTransport(local_address="0.0.0.0")
    try:
        async with httpx.AsyncClient(transport=transport, timeout=6.0) as client:
            resp = await client.get(url, headers=headers)
        body_json = None
        try:
            body_json = resp.json()
        except Exception:
            pass
        if resp.status_code < 400 and isinstance(body_json, dict):
            return {
                "ok": True,
                "status": resp.status_code,
                "name": body_json.get("name"),
                "supported_methods": body_json.get("supportedGenerationMethods") or [],
            }
        err_msg = ""
        err_status = ""
        if isinstance(body_json, dict) and isinstance(body_json.get("error"), dict):
            err_msg = str(body_json["error"].get("message") or "")
            err_status = str(body_json["error"].get("status") or "")
        else:
            err_msg = resp.text[:220]
        return {
            "ok": False,
            "status": resp.status_code,
            "upstream_status": err_status or None,
            "error": sanitize_voice_error(err_msg, api_key),
        }
    except Exception as exc:
        return {
            "ok": False,
            "status": None,
            "error": sanitize_voice_error(f"{type(exc).__name__}: {exc}", api_key),
        }


async def _probe_generate_content(
    api_key: str,
    *,
    local_address: Optional[str] = None,
    model_override: Optional[str] = None,
) -> Dict[str, Any]:
    model_name = (model_override or settings.GEMINI_VOICE_INTELLIGENCE_MODEL).strip()
    url = f"{settings.GEMINI_API_BASE_URL.rstrip('/')}/v1beta/models/{model_name}:generateContent"
    headers = {"x-goog-api-key": api_key, "Content-Type": "application/json"}
    payload = {
        "contents": [{"role": "user", "parts": [{"text": "Reply with OK."}]}],
        "generationConfig": {"maxOutputTokens": 8, "temperature": 0},
    }
    transport = httpx.AsyncHTTPTransport(local_address=local_address) if local_address else None
    try:
        async with httpx.AsyncClient(transport=transport, timeout=8.0) as client:
            resp = await client.post(url, headers=headers, json=payload)
        body_json = None
        try:
            body_json = resp.json()
        except Exception:
            pass
        if resp.status_code < 400 and isinstance(body_json, dict):
            candidates = body_json.get("candidates") or []
            reply_preview = ""
            if candidates and isinstance(candidates[0], dict):
                parts = (candidates[0].get("content") or {}).get("parts") or []
                if parts and isinstance(parts[0], dict):
                    reply_preview = str(parts[0].get("text") or "").strip()[:40]
            return {"ok": True, "status": resp.status_code, "reply": reply_preview}

        err_msg = ""
        err_status = ""
        if isinstance(body_json, dict) and isinstance(body_json.get("error"), dict):
            err_msg = str(body_json["error"].get("message") or "")
            err_status = str(body_json["error"].get("status") or "")
        else:
            err_msg = resp.text[:220]
        return {
            "ok": False,
            "status": resp.status_code,
            "upstream_status": err_status or None,
            "error": sanitize_voice_error(err_msg, api_key),
        }
    except Exception as exc:
        return {
            "ok": False,
            "status": None,
            "error": sanitize_voice_error(f"{type(exc).__name__}: {exc}", api_key),
        }


async def _probe_live_ws_once(
    api_key: str,
    *,
    model: str,
    family: int,
    minimal: bool,
) -> Dict[str, Any]:
    url = build_gemini_live_upstream_url(settings.GEMINI_LIVE_WS_URL, api_key)
    model_resource = normalize_gemini_model_resource(model)
    setup_payload = (
        {
            "setup": {
                "model": model_resource,
                "generationConfig": {"responseModalities": ["AUDIO"]},
            }
        }
        if minimal
        else {
            "setup": {
                **build_gemini_setup_payload(
                    preferred_language="auto",
                    instructions=build_phase1_voice_instructions("auto"),
                )["setup"],
                "model": model_resource,
            }
        }
    )

    remote_ip: Optional[str] = None
    try:
        async with websockets.connect(
            url,
            open_timeout=6,
            close_timeout=3,
            compression=None,
            family=family,
        ) as ws:
            peer = getattr(ws, "remote_address", None)
            if isinstance(peer, (tuple, list)) and peer:
                remote_ip = str(peer[0])
            await ws.send(json.dumps(setup_payload))
            async with asyncio.timeout(5.0):
                raw = await ws.recv()
            parsed = json.loads(raw) if isinstance(raw, str) else {}
            return {
                "ok": "setupComplete" in parsed,
                "keys": list(parsed.keys()) if isinstance(parsed, dict) else [],
                "remote_ip": remote_ip,
                "model": model_resource,
            }
    except websockets.exceptions.InvalidStatus as status_exc:
        resp = getattr(status_exc, "response", None)
        code = getattr(resp, "status_code", None)
        raw_body = getattr(resp, "body", b"")
        body_text = ""
        if isinstance(raw_body, (bytes, bytearray)) and raw_body:
            body_text = raw_body.decode("utf-8", errors="replace")[:180]
        elif isinstance(raw_body, str):
            body_text = raw_body[:180]
        return {
            "ok": False,
            "http_status": code,
            "remote_ip": remote_ip,
            "error": sanitize_voice_error(f"{status_exc} {body_text}".strip(), api_key),
            "model": model_resource,
        }
    except websockets.exceptions.ConnectionClosed as close_exc:
        rcvd = getattr(close_exc, "rcvd", None)
        close_code = getattr(rcvd, "code", None) or getattr(close_exc, "code", None)
        close_reason = getattr(rcvd, "reason", None) or getattr(close_exc, "reason", None) or ""
        return {
            "ok": False,
            "close_code": close_code,
            "remote_ip": remote_ip,
            "reason": sanitize_voice_error(close_reason, api_key),
            "model": model_resource,
        }
    except Exception as exc:
        return {
            "ok": False,
            "remote_ip": remote_ip,
            "error": sanitize_voice_error(f"{type(exc).__name__}: {exc}", api_key),
            "model": model_resource,
        }


def _sanitize_diag_tree(node: Any, api_key: Optional[str]) -> Any:
    if isinstance(node, str):
        return sanitize_voice_error(node, api_key)
    if isinstance(node, list):
        return [_sanitize_diag_tree(item, api_key) for item in node]
    if isinstance(node, dict):
        return {str(k): _sanitize_diag_tree(v, api_key) for k, v in node.items()}
    return node


async def run_gemini_network_diagnostics() -> Dict[str, Any]:
    """Runs non-destructive server-side Render region, IPv4/IPv6, REST, model, and Live WS checks."""
    runtime = collect_safe_runtime_metadata()
    dns_info = inspect_gemini_dns()

    ip4_task = _fetch_public_ip(
        ["https://api4.ipify.org?format=json", "https://ipv4.icanhazip.com"],
        local_address="0.0.0.0",
    )
    ip6_task = _fetch_public_ip(
        [
            "https://api6.ipify.org?format=json",
            "https://ipv6.icanhazip.com",
            "https://v6.ident.me",
        ]
    )
    ip_default_task = _fetch_public_ip(["https://api64.ipify.org?format=json"])
    ip4_res, ip6_res, ip_def_res = await asyncio.gather(ip4_task, ip6_task, ip_default_task)

    geo4, geo6 = await asyncio.gather(
        _lookup_ip_geo(ip4_res.get("ip")),
        _lookup_ip_geo(ip6_res.get("ip")),
    )

    api_key = resolve_gemini_api_key(settings)
    if not api_key:
        return {
            "runtime": runtime,
            "dns_gemini": dns_info,
            "outbound_ip": {"ipv4": ip4_res, "ipv6": ip6_res, "default": ip_def_res},
            "geolocation": {"ipv4": geo4, "ipv6": geo6},
            "gemini": {"configured": False},
        }

    (
        models_res,
        live_get,
        rest_get,
        rest_v4,
        rest_def,
        rest_v6,
        rest_25,
        rest_20,
        ws_v4_cfg,
        ws_v4_min,
        ws_def,
        ws_v6_min,
    ) = await asyncio.gather(
        _probe_models_api(api_key),
        _probe_single_model_get(api_key, settings.GEMINI_LIVE_MODEL),
        _probe_single_model_get(api_key, settings.GEMINI_VOICE_INTELLIGENCE_MODEL),
        _probe_generate_content(api_key, local_address="0.0.0.0"),
        _probe_generate_content(api_key, local_address=None),
        _probe_generate_content(api_key, local_address="::"),
        _probe_generate_content(api_key, local_address="0.0.0.0", model_override="gemini-2.5-flash-lite"),
        _probe_generate_content(api_key, local_address="0.0.0.0", model_override="gemini-2.0-flash"),
        _probe_live_ws_once(api_key, model=settings.GEMINI_LIVE_MODEL, family=socket.AF_INET, minimal=False),
        _probe_live_ws_once(api_key, model=settings.GEMINI_LIVE_MODEL, family=socket.AF_INET, minimal=True),
        _probe_live_ws_once(api_key, model=settings.GEMINI_LIVE_MODEL, family=0, minimal=True),
        _probe_live_ws_once(api_key, model=settings.GEMINI_LIVE_MODEL, family=socket.AF_INET6, minimal=True),
    )

    alt_ws = None
    bidi_list = models_res.get("bidi_models") if isinstance(models_res, dict) else []
    configured_res = normalize_gemini_model_resource(settings.GEMINI_LIVE_MODEL)
    if isinstance(bidi_list, list):
        alt_candidates = [m for m in bidi_list if m != configured_res]
        if alt_candidates:
            alt_ws = await _probe_live_ws_once(
                api_key,
                model=alt_candidates[0],
                family=socket.AF_INET,
                minimal=True,
            )

    raw_report = {
        "runtime": runtime,
        "dns_gemini": dns_info,
        "outbound_ip": {"ipv4": ip4_res, "ipv6": ip6_res, "default": ip_def_res},
        "geolocation": {"ipv4": geo4, "ipv6": geo6},
        "gemini": {
            "configured": True,
            "models_list": models_res,
            "model_get": {"live": live_get, "rest": rest_get},
            "rest_generate_content": {
                "ipv4": rest_v4,
                "default": rest_def,
                "ipv6": rest_v6,
                "flash_lite": rest_25,
                "flash_20": rest_20,
            },
            "live_ws": {
                "ipv4_configured": ws_v4_cfg,
                "ipv4_minimal": ws_v4_min,
                "default_minimal": ws_def,
                "ipv6_minimal": ws_v6_min,
                "alt_bidi_model": alt_ws,
            },
        },
    }
    return _sanitize_diag_tree(raw_report, api_key)


def _short_ws_tag(res: Optional[Dict[str, Any]]) -> str:
    if not res:
        return "na"
    if res.get("ok"):
        return "ok"
    if res.get("close_code") is not None:
        return str(res["close_code"])
    if res.get("http_status") is not None:
        return f"h{res['http_status']}"
    return "err"


def format_compact_diagnostics(diag: Dict[str, Any]) -> str:
    """Produces a <=235-char sanitized Gemini API & model error breakdown without exposing keys."""
    rt = diag.get("runtime", {})
    gem = diag.get("gemini", {})
    m = gem.get("models_list") or {}
    mget = gem.get("model_get") or {}
    lg = mget.get("live") or {}
    rg = mget.get("rest") or {}
    rest = gem.get("rest_generate_content") or {}
    rest4 = rest.get("ipv4") or {}
    rlite = rest.get("flash_lite") or {}
    r20 = rest.get("flash_20") or {}
    live = gem.get("live_ws") or {}
    ws4 = live.get("ipv4_configured") or {}

    rm = str(rt.get("gemini_rest_model") or "?")[:18]
    lm = str(rt.get("gemini_live_model") or "?").replace("gemini-2.5-flash-", "2.5f-")[:18]
    base_host = str(rt.get("gemini_api_base_url") or "?").replace("https://", "")[:32]
    m_msg = str(m.get("error") or m.get("total_models") or "")[:20]
    m_st = str(m.get("upstream_status") or "")[:8]
    r4_msg = str(rest4.get("error") or rest4.get("reply") or "")[:22]
    r4_st = str(rest4.get("upstream_status") or "")[:8]
    rl_part = f"rl:{rlite.get('status')}({str(rlite.get('error') or rlite.get('reply') or '')[:10]})"
    r20_part = f"20:{r20.get('status')}({str(r20.get('error') or r20.get('reply') or '')[:10]})"
    w_msg = str(ws4.get("reason") or ws4.get("error") or "")[:18]

    summary = (
        f"b={base_host}|rm={rm}|lm={lm}|m={m.get('status')}:{m_st}:{m_msg}|"
        f"g={lg.get('status')}/{rg.get('status')}|r4={rest4.get('status')}:{r4_st}:{r4_msg}|"
        f"{rl_part}/{r20_part}|w={_short_ws_tag(ws4)}:{w_msg}"
    )
    return sanitize_voice_error(summary)[:235]
