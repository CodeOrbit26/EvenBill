"""
EvenBill Private Object Storage & Image Validation Service
Stores uploaded support screenshots and profile avatars in a private Supabase Storage
bucket when configured (using server-side service-role credentials only), or an
isolated local private directory outside any public web root during dev/testing.
"""

from __future__ import annotations

import hashlib
import hmac
import logging
import os
import struct
import time
import uuid
from pathlib import Path
from typing import Dict, Iterable, List, Optional, Set, Tuple

import httpx
from fastapi import HTTPException, status

from app.core.config import settings

logger = logging.getLogger(__name__)


class PrivateObjectStorageService:
    """Private media validation, storage, short-lived signed URL generation, and cleanup."""

    ALLOWED_IMAGE_MIMES: Dict[str, str] = {
        "image/jpeg": ".jpg",
        "image/jpg": ".jpg",
        "image/png": ".png",
        "image/webp": ".webp",
    }
    MAX_SUPPORT_IMAGE_BYTES = 5 * 1024 * 1024  # 5 MB
    MAX_AVATAR_IMAGE_BYTES = 3 * 1024 * 1024  # 3 MB
    MAX_IMAGE_DIMENSION = 8192
    DEFAULT_SIGNED_TTL_SECONDS = 300

    _ensured_buckets: Set[str] = set()

    @classmethod
    def _supabase_enabled(cls) -> bool:
        return bool(
            (settings.SUPABASE_URL or "").strip()
            and (settings.SUPABASE_SERVICE_ROLE_KEY or "").strip()
        )

    @classmethod
    def _local_root(cls) -> Path:
        root = Path((settings.STORAGE_LOCAL_DIR or "./.evenbill_private_storage").strip()).resolve()
        root.mkdir(parents=True, exist_ok=True)
        return root

    @classmethod
    def _safe_local_file_path(cls, bucket: str, storage_key: str) -> Path:
        root = cls._local_root()
        clean_bucket = "".join(c for c in bucket if c.isalnum() or c in "-_") or "evenbill-private"
        rel = Path(storage_key.lstrip("/"))
        if rel.is_absolute() or ".." in rel.parts:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Invalid storage key.",
            )
        target = (root / clean_bucket / rel).resolve()
        bucket_root = (root / clean_bucket).resolve()
        if target != bucket_root and bucket_root not in target.parents:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Invalid storage key traversal.",
            )
        return target

    @classmethod
    def normalize_mime_type(cls, raw_mime: Optional[str]) -> str:
        clean = (raw_mime or "").split(";")[0].strip().lower()
        if clean == "image/jpg":
            return "image/jpeg"
        return clean

    @classmethod
    def _inspect_png_dimensions(cls, content: bytes) -> Tuple[int, int]:
        if len(content) < 24 or not content.startswith(b"\x89PNG\r\n\x1a\n"):
            raise ValueError("Invalid PNG signature")
        if content[12:16] != b"IHDR":
            raise ValueError("Missing PNG IHDR header")
        width, height = struct.unpack(">II", content[16:24])
        if width < 1 or height < 1:
            raise ValueError("Invalid PNG dimensions")
        if width > cls.MAX_IMAGE_DIMENSION or height > cls.MAX_IMAGE_DIMENSION:
            raise ValueError("PNG dimensions exceed allowed maximum")
        return width, height

    @classmethod
    def _inspect_webp(cls, content: bytes) -> None:
        if len(content) < 16 or not content.startswith(b"RIFF") or content[8:12] != b"WEBP":
            raise ValueError("Invalid WebP header")
        chunk_tag = content[12:16]
        if chunk_tag not in (b"VP8 ", b"VP8L", b"VP8X"):
            raise ValueError("Unsupported WebP chunk")

    @classmethod
    def _inspect_jpeg(cls, content: bytes) -> Optional[Tuple[int, int]]:
        if len(content) < 16 or not content.startswith(b"\xff\xd8\xff"):
            raise ValueError("Invalid JPEG SOI header")
        # Scan JPEG markers safely when SOF segments exist
        idx = 2
        length = len(content)
        while idx + 4 <= length:
            if content[idx] != 0xFF:
                break
            while idx < length and content[idx] == 0xFF:
                idx += 1
            if idx >= length:
                break
            marker = content[idx]
            idx += 1
            if marker in (0xD8, 0xD9) or (0xD0 <= marker <= 0xD7) or marker == 0x01:
                continue
            if idx + 2 > length:
                break
            seg_len = struct.unpack(">H", content[idx : idx + 2])[0]
            if seg_len < 2 or idx + seg_len > length:
                break
            if marker in (0xC0, 0xC1, 0xC2, 0xC3):
                if idx + 7 <= length:
                    height, width = struct.unpack(">HH", content[idx + 3 : idx + 7])
                    if (
                        width < 1
                        or height < 1
                        or width > cls.MAX_IMAGE_DIMENSION
                        or height > cls.MAX_IMAGE_DIMENSION
                    ):
                        raise ValueError("JPEG dimensions out of allowed range")
                    return width, height
            if marker == 0xDA:  # Start of Scan
                break
            idx += seg_len
        return None

    @classmethod
    def validate_image_upload(
        cls,
        *,
        file_name: str,
        mime_type: Optional[str],
        content: bytes,
        max_bytes: int,
    ) -> Tuple[str, str, str]:
        """
        Validates allowed image MIME type, size bounds, magic bytes, and structural headers.
        Returns (normalized_mime, extension, sha256_hex).
        """
        if not content:
            raise HTTPException(
                status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
                detail="Uploaded image file is empty.",
            )
        if len(content) > max_bytes:
            raise HTTPException(
                status_code=status.HTTP_413_REQUEST_ENTITY_TOO_LARGE,
                detail=f"Image exceeds maximum allowed size of {max_bytes // (1024 * 1024)} MB.",
            )

        norm_mime = cls.normalize_mime_type(mime_type)
        if norm_mime not in cls.ALLOWED_IMAGE_MIMES:
            raise HTTPException(
                status_code=status.HTTP_415_UNSUPPORTED_MEDIA_TYPE,
                detail="Unsupported image format. Only JPEG, PNG, and WebP images are permitted.",
            )

        # Explicitly guard against active markup/script polyglots anywhere in header
        head_lower = content[:256].lower()
        if b"<svg" in head_lower or b"<script" in head_lower or b"<html" in head_lower:
            raise HTTPException(
                status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
                detail="Potentially unsafe markup content rejected.",
            )

        try:
            if norm_mime == "image/png":
                cls._inspect_png_dimensions(content)
            elif norm_mime == "image/webp":
                cls._inspect_webp(content)
            else:
                cls._inspect_jpeg(content)
        except ValueError as exc:
            raise HTTPException(
                status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
                detail=f"File content signature does not match valid image format ({exc}).",
            ) from exc

        ext = cls.ALLOWED_IMAGE_MIMES[norm_mime]
        digest = hashlib.sha256(content).hexdigest()
        return norm_mime, ext, digest

    @classmethod
    async def _ensure_supabase_bucket(cls, client: httpx.AsyncClient, bucket: str) -> None:
        if bucket in cls._ensured_buckets:
            return
        base_url = settings.SUPABASE_URL.rstrip("/")
        headers = {
            "Authorization": f"Bearer {settings.SUPABASE_SERVICE_ROLE_KEY}",
            "apikey": settings.SUPABASE_SERVICE_ROLE_KEY or "",
            "Content-Type": "application/json",
        }
        try:
            get_res = await client.get(f"{base_url}/storage/v1/bucket/{bucket}", headers=headers)
            if get_res.status_code == 200:
                cls._ensured_buckets.add(bucket)
                return
            create_res = await client.post(
                f"{base_url}/storage/v1/bucket",
                headers=headers,
                json={"id": bucket, "name": bucket, "public": False},
            )
            if create_res.status_code in (200, 201, 409):
                cls._ensured_buckets.add(bucket)
        except Exception as exc:
            logger.warning("[Storage] Unable to verify private bucket %s: %s", bucket, exc)

    @classmethod
    async def upload_bytes(
        cls,
        *,
        bucket: str,
        storage_key: str,
        content: bytes,
        mime_type: str,
    ) -> str:
        """Uploads object to Supabase private bucket when configured, else private local store."""
        if cls._supabase_enabled():
            base_url = settings.SUPABASE_URL.rstrip("/")
            headers = {
                "Authorization": f"Bearer {settings.SUPABASE_SERVICE_ROLE_KEY}",
                "apikey": settings.SUPABASE_SERVICE_ROLE_KEY or "",
                "Content-Type": mime_type,
                "x-upsert": "true",
            }
            async with httpx.AsyncClient(timeout=15.0) as client:
                await cls._ensure_supabase_bucket(client, bucket)
                res = await client.post(
                    f"{base_url}/storage/v1/object/{bucket}/{storage_key}",
                    headers=headers,
                    content=content,
                )
                if res.status_code in (200, 201):
                    return storage_key
                logger.warning(
                    "[Storage] Supabase upload returned %s for %s; falling back cleanly.",
                    res.status_code,
                    storage_key,
                )

        path_obj = cls._safe_local_file_path(bucket, storage_key)
        path_obj.parent.mkdir(parents=True, exist_ok=True)
        path_obj.write_bytes(content)
        return storage_key

    @classmethod
    async def read_local_bytes(cls, *, bucket: str, storage_key: str) -> Optional[bytes]:
        path_obj = cls._safe_local_file_path(bucket, storage_key)
        if not path_obj.is_file():
            return None
        return path_obj.read_bytes()

    @classmethod
    async def fetch_bytes(cls, *, bucket: str, storage_key: str) -> Optional[bytes]:
        local_data = await cls.read_local_bytes(bucket=bucket, storage_key=storage_key)
        if local_data is not None:
            return local_data
        if cls._supabase_enabled():
            base_url = settings.SUPABASE_URL.rstrip("/")
            headers = {
                "Authorization": f"Bearer {settings.SUPABASE_SERVICE_ROLE_KEY}",
                "apikey": settings.SUPABASE_SERVICE_ROLE_KEY or "",
            }
            try:
                async with httpx.AsyncClient(timeout=15.0) as client:
                    res = await client.get(
                        f"{base_url}/storage/v1/object/authenticated/{bucket}/{storage_key}",
                        headers=headers,
                    )
                    if res.status_code == 200:
                        return res.content
            except Exception as exc:
                logger.warning("[Storage] Failed fetching %s/%s: %s", bucket, storage_key, exc)
        return None

    @classmethod
    def sign_local_access(cls, *, bucket: str, storage_key: str, expires_in: int) -> Tuple[int, str]:
        expires_ts = int(time.time()) + max(30, expires_in)
        payload = f"{bucket}:{storage_key}:{expires_ts}".encode("utf-8")
        secret = (settings.SECRET_KEY or "evenbill-dev-secret").encode("utf-8")
        sig = hmac.new(secret, payload, hashlib.sha256).hexdigest()
        return expires_ts, sig

    @classmethod
    def verify_local_access(
        cls,
        *,
        bucket: str,
        storage_key: str,
        expires: Optional[int],
        sig: Optional[str],
    ) -> bool:
        if expires is None or not sig:
            return False
        if expires < int(time.time()):
            return False
        payload = f"{bucket}:{storage_key}:{expires}".encode("utf-8")
        secret = (settings.SECRET_KEY or "evenbill-dev-secret").encode("utf-8")
        expected = hmac.new(secret, payload, hashlib.sha256).hexdigest()
        return hmac.compare_digest(expected, sig)

    @classmethod
    async def create_signed_download_url(
        cls,
        *,
        bucket: str,
        storage_key: str,
        local_download_path: str,
        expires_in: int = DEFAULT_SIGNED_TTL_SECONDS,
    ) -> str:
        # Try Supabase Storage private object signing when available and object isn't purely local
        local_exists = cls._safe_local_file_path(bucket, storage_key).is_file()
        if cls._supabase_enabled() and not local_exists:
            base_url = settings.SUPABASE_URL.rstrip("/")
            headers = {
                "Authorization": f"Bearer {settings.SUPABASE_SERVICE_ROLE_KEY}",
                "apikey": settings.SUPABASE_SERVICE_ROLE_KEY or "",
                "Content-Type": "application/json",
            }
            try:
                async with httpx.AsyncClient(timeout=10.0) as client:
                    res = await client.post(
                        f"{base_url}/storage/v1/object/sign/{bucket}/{storage_key}",
                        headers=headers,
                        json={"expiresIn": expires_in},
                    )
                    if res.status_code == 200:
                        data = res.json()
                        signed_rel = data.get("signedURL") or data.get("signedUrl")
                        if isinstance(signed_rel, str) and signed_rel:
                            if signed_rel.startswith("http"):
                                return signed_rel
                            if not signed_rel.startswith("/storage/v1"):
                                signed_rel = "/storage/v1" + signed_rel
                            return f"{base_url}{signed_rel}"
            except Exception as exc:
                logger.warning("[Storage] Supabase signed URL failed: %s", exc)

        exp_ts, sig = cls.sign_local_access(
            bucket=bucket, storage_key=storage_key, expires_in=expires_in
        )
        separator = "&" if "?" in local_download_path else "?"
        return f"{local_download_path}{separator}expires={exp_ts}&sig={sig}"

    @classmethod
    async def delete_objects(
        cls,
        *,
        bucket: str,
        storage_keys: Iterable[str],
    ) -> Tuple[List[str], List[str]]:
        """
        Deletes specified objects from private storage.
        Returns (deleted_keys, failed_keys).
        """
        keys = [k.strip() for k in storage_keys if isinstance(k, str) and k.strip()]
        if not keys:
            return [], []

        deleted: List[str] = []
        failed: List[str] = []
        remote_keys: List[str] = []

        for key in keys:
            try:
                local_path = cls._safe_local_file_path(bucket, key)
                if local_path.is_file():
                    local_path.unlink(missing_ok=True)
                    deleted.append(key)
                else:
                    remote_keys.append(key)
            except Exception as exc:
                logger.warning("[Storage] Failed deleting local object %s: %s", key, exc)
                failed.append(key)

        if remote_keys and cls._supabase_enabled():
            base_url = settings.SUPABASE_URL.rstrip("/")
            headers = {
                "Authorization": f"Bearer {settings.SUPABASE_SERVICE_ROLE_KEY}",
                "apikey": settings.SUPABASE_SERVICE_ROLE_KEY or "",
                "Content-Type": "application/json",
            }
            try:
                async with httpx.AsyncClient(timeout=15.0) as client:
                    res = await client.request(
                        "DELETE",
                        f"{base_url}/storage/v1/object/{bucket}",
                        headers=headers,
                        json={"prefixes": remote_keys},
                    )
                    if res.status_code in (200, 204, 404):
                        deleted.extend(remote_keys)
                    else:
                        failed.extend(remote_keys)
            except Exception as exc:
                logger.warning("[Storage] Supabase bulk delete failed: %s", exc)
                failed.extend(remote_keys)
        else:
            # Non-existent local files in dev/test are idempotently treated as deleted
            deleted.extend(remote_keys)

        return deleted, failed

    @staticmethod
    def build_safe_object_key(prefix: str, user_id: str, extension: str) -> str:
        safe_prefix = "".join(c for c in prefix if c.isalnum() or c in "-_/")
        clean_ext = extension if extension.startswith(".") else f".{extension}"
        return f"{safe_prefix.strip('/')}/{user_id}/{uuid.uuid4()}{clean_ext}"

    @classmethod
    def build_avatar_access_url(
        cls,
        user_id: str,
        storage_key: str,
        expires_in: int = 3600,
    ) -> str:
        file_name = Path(storage_key).name
        exp_ts, sig = cls.sign_local_access(
            bucket=settings.STORAGE_PRIVATE_BUCKET,
            storage_key=storage_key,
            expires_in=expires_in,
        )
        return f"/api/v1/users/avatar/{user_id}/{file_name}?expires={exp_ts}&sig={sig}"
