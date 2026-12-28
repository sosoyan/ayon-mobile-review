"""Tells iPhones with the Ayon Mobile Review app about new products, versions and comments."""

import asyncio
import re
import secrets
from collections.abc import Coroutine
from typing import Any, Literal

from fastapi import Response

from ayon_server.access.utils import AccessChecker
from ayon_server.activities.activity_categories import ActivityCategories
from ayon_server.addons import BaseServerAddon
from ayon_server.api.dependencies import CurrentUser
from ayon_server.api.responses import EmptyResponse
from ayon_server.entities import UserEntity
from ayon_server.events import EventModel, EventStream
from ayon_server.exceptions import AyonException, BadRequestException, NotFoundException
from ayon_server.helpers.thumbnails import resolve_thumbnail
from ayon_server.lib.postgres import Postgres
from ayon_server.lib.redis import Redis
from ayon_server.logging import logger
from ayon_server.secrets import Secrets
from ayon_server.types import Field, OPModel

from .apns import APNs, APNsError
from .settings import AyonMobileReviewSettings

ADDON = "ayon_mobile_review"
# Stored under a fixed name instead of the version, so devices survive an update of the addon.
DEVICES = "devices"
# One publish often creates several products and versions. They share a notification.
COLLECT_SECONDS = 5
# The first version of a product created this recently belongs to the product's own notification.
SAME_PUBLISH = "10 minutes"
# How much of a comment a notification shows.
COMMENT_LENGTH = 300
# How long the picture of a notification can be loaded. An iPhone that is off gets its notifications later.
IMAGE_SECONDS = 24 * 60 * 60
# Publishing uploads the thumbnail after creating the version. The iPhone waits for it, but not for long.
IMAGE_WAIT_SECONDS = 10


class DeviceModel(OPModel):
    token: str = Field(..., title="APNs device token", pattern="^[0-9a-f]{64,200}$")
    environment: Literal["production", "development"] = Field("production")


class AyonMobileReviewAddon(BaseServerAddon):
    settings_model = AyonMobileReviewSettings
    # Has no client part, so its version can be changed in an existing bundle.
    addon_type: Literal["server", "pipeline"] = "server"

    def initialize(self) -> None:
        self._pending: dict[str, tuple[list[str], list[str]]] = {}
        self._tasks: set[asyncio.Task[None]] = set()
        self.add_endpoint("devices", self.add_device, method="POST")
        self.add_endpoint("devices/{token}", self.remove_device, method="DELETE")
        self.add_endpoint("images/{key}", self.get_image)

    def setup(self) -> None:
        EventStream.subscribe("entity.product.created", self.on_created)
        EventStream.subscribe("entity.version.created", self.on_created)
        EventStream.subscribe("activity.created", self.on_activity)

    # Devices

    async def add_device(self, user: CurrentUser, device: DeviceModel) -> EmptyResponse:
        """Notify this iPhone about products and versions its user can see."""
        await Postgres.execute(
            """
            INSERT INTO public.addon_data (addon_name, addon_version, key, data) VALUES ($1, $2, $3, $4)
            ON CONFLICT (addon_name, addon_version, key) DO UPDATE SET data = EXCLUDED.data
            """,
            ADDON,
            DEVICES,
            device.token,
            {"user": user.name, "environment": device.environment},
        )
        return EmptyResponse()

    async def remove_device(self, user: CurrentUser, token: str) -> EmptyResponse:
        """Stop notifying this iPhone."""
        await Postgres.execute(
            """
            DELETE FROM public.addon_data
            WHERE addon_name = $1 AND addon_version = $2 AND key = $3 AND data->>'user' = $4
            """,
            ADDON,
            DEVICES,
            token,
            user.name,
        )
        return EmptyResponse()

    async def _forget(self, token: str) -> None:
        await Postgres.execute(
            "DELETE FROM public.addon_data WHERE addon_name = $1 AND addon_version = $2 AND key = $3",
            ADDON,
            DEVICES,
            token,
        )

    # New products and versions

    async def on_created(self, event: EventModel) -> None:
        entity_id = event.summary.get("entityId")
        if not event.project or not entity_id:
            return
        is_waiting = event.project in self._pending
        product_ids, version_ids = self._pending.setdefault(event.project, ([], []))
        (product_ids if event.topic == "entity.product.created" else version_ids).append(entity_id)
        if is_waiting:
            return
        self._start(self._notify_later(event.project))

    def _start(self, work: Coroutine[Any, Any, None]) -> None:
        """Works in the background, so nobody using AYON waits for Apple."""
        task = asyncio.create_task(self._run(work))
        self._tasks.add(task)
        task.add_done_callback(self._tasks.discard)

    async def _run(self, work: Coroutine[Any, Any, None]) -> None:
        try:
            await work
        except Exception as e:
            logger.error(f"Ayon Mobile Review could not send notifications: {type(e).__name__}: {e}")

    async def _notify_later(self, project: str) -> None:
        await asyncio.sleep(COLLECT_SECONDS)
        product_ids, version_ids = self._pending.pop(project)
        # Every installed version of the addon gets the event.
        if not await self.is_production():
            return
        devices = await self._devices()
        items = await self._items(project, product_ids, version_ids) if devices else []
        if not items:
            return
        payloads: dict[str, dict[str, Any] | None] = {}
        for user_name in devices:
            visible = await self._visible(user_name, project, items)
            payloads[user_name] = payload = self._payload(project, visible)
            if payload:
                await self._add_image(payload, project, user_name, visible[0], is_new=True)
        await self._send(devices, payloads)

    async def _devices(self) -> dict[str, list[tuple[str, str]]]:
        """The tokens and environments of every user's iPhones."""
        by_user: dict[str, list[tuple[str, str]]] = {}
        for row in await Postgres.fetch(
            "SELECT key, data FROM public.addon_data WHERE addon_name = $1 AND addon_version = $2", ADDON, DEVICES
        ):
            by_user.setdefault(row["data"]["user"], []).append((row["key"], row["data"]["environment"]))
        return by_user

    async def _send(
        self, devices: dict[str, list[tuple[str, str]]], payloads: dict[str, dict[str, Any] | None]
    ) -> None:
        settings = await self.get_studio_settings()
        if not isinstance(settings, AyonMobileReviewSettings) or not settings.enabled:
            return
        key = await Secrets.get(settings.key_secret) if settings.key_secret else None
        if not (key and settings.key_id and settings.team_id and settings.bundle_id):
            logger.warning("Ayon Mobile Review cannot send notifications until its Apple push key is set up")
            return

        async with APNs(key, settings.key_id, settings.team_id, settings.bundle_id) as apns:
            for user_name, payload in payloads.items():
                if payload is None:
                    continue
                for token, environment in devices[user_name]:
                    try:
                        await apns.send(token, environment, payload)
                    except APNsError as e:
                        if e.device_is_gone:
                            await self._forget(token)
                        else:
                            logger.error(f"Ayon Mobile Review could not notify {user_name}: {e}")

    # Comments

    async def on_activity(self, event: EventModel) -> None:
        if event.project and event.summary.get("activity_type") == "comment":
            self._start(self._notify_author(event.project, event))

    async def _notify_author(self, project: str, event: EventModel) -> None:
        """Tells the author of a version about a comment on it."""
        # The comment may be part of a transaction that is about to end.
        await asyncio.sleep(1)
        version_id = next(
            (
                reference["entity_id"]
                for reference in event.summary.get("references", [])
                if reference["reference_type"] == "origin" and reference["entity_type"] == "version"
            ),
            None,
        )
        if not version_id or not await self.is_production():
            return
        items = await self._items(project, [], [version_id], every_version=True)
        author = items[0]["author"] if items else None
        # Nobody needs to hear about their own comment.
        if not author or author == event.user:
            return
        devices = await self._devices()
        if author not in devices or not await self._visible(author, project, items):
            return
        comment = await Postgres.fetchrow(
            f"SELECT body, data FROM project_{project}.activities WHERE id = $1", event.summary["activity_id"]
        )
        if not comment:
            return
        data = comment["data"] or {}
        if category := data.get("category"):
            allowed = await ActivityCategories.get_accessible_categories(
                await UserEntity.load(author), project_name=project
            )
            if category not in allowed:
                return
        name = data.get("authorFullName") or event.user or "Someone"
        try:
            name = (await UserEntity.load(event.user)).attrib.fullName or name if event.user else name
        except AyonException:
            pass  # Guests have no account.
        # Mentions and links are written as [label](target).
        text = re.sub(r"!?\[([^\]]*)\]\([^)]*\)", r"\1", comment["body"]).strip() or "Added a file"
        item = items[0]
        payload = {
            "aps": {
                "alert": {
                    "title": f"{name} commented on {item['path'].split('/')[-1]}: {item['name']}",
                    "body": text if len(text) <= COMMENT_LENGTH else text[: COMMENT_LENGTH - 1] + "…",
                },
                "sound": "default",
                "thread-id": project,
            },
            "project": project,
            "product": item["product"],
            "version": item["version"],
        }
        await self._add_image(payload, project, author, item, is_new=False)
        await self._send(devices, {author: payload})

    # Pictures

    async def _add_image(
        self, payload: dict[str, Any], project: str, user_name: str, item: dict[str, Any], *, is_new: bool
    ) -> None:
        """Lets the app load the thumbnail without a login. AYON may end a login that is used from another network."""
        key = secrets.token_urlsafe(32)
        await Redis.set_json(
            ADDON,
            f"image-{key}",
            {
                "project": project,
                "user": user_name,
                "product": item["product"],
                "version": item["version"],
                "is_new": is_new,
            },
            ttl=IMAGE_SECONDS,
        )
        payload["image"] = f"/api/addons/{ADDON}/{self.version}/images/{key}"
        # Has the app change the notification before iOS shows it.
        payload["aps"]["mutable-content"] = 1

    async def get_image(self, key: str) -> Response:
        """The thumbnail for a notification. The key is the permission to see it."""
        about = await Redis.get_json(ADDON, f"image-{key}")
        if not about:
            raise NotFoundException("This picture is no longer available")
        project = about["project"]
        user = await UserEntity.load(about["user"])
        for attempt in range(IMAGE_WAIT_SECONDS if about["is_new"] else 1):
            if attempt:
                await asyncio.sleep(1)
            version = about["version"] or await self._newest_version(project, about["product"])
            if not version:
                continue
            try:
                return await resolve_thumbnail(project, "version", version, user=user)
            except NotFoundException:
                pass
        # Later requests do not have to wait again.
        await Redis.set_json(ADDON, f"image-{key}", {**about, "is_new": False}, ttl=IMAGE_SECONDS)
        raise NotFoundException("No thumbnail")

    @staticmethod
    async def _newest_version(project: str, product_id: str) -> str | None:
        row = await Postgres.fetchrow(
            f"""
            SELECT id FROM project_{project}.versions
            WHERE product_id = $1 AND version >= 0 AND active ORDER BY creation_order DESC LIMIT 1
            """,
            product_id,
        )
        return str(row["id"]).replace("-", "") if row else None

    # What the notifications are about

    async def _items(
        self, project: str, product_ids: list[str], version_ids: list[str], *, every_version: bool = False
    ) -> list[dict[str, Any]]:
        """What to tell about: the products, and the versions of products that people already know."""
        if not re.fullmatch(r"[a-zA-Z0-9_]+", project):
            raise BadRequestException("Invalid project name")
        # Walks up the folders itself, because AYON's hierarchy view may not know a new folder yet.
        # Versions below zero are hero versions, which repeat another version.
        rows = await Postgres.fetch(
            f"""
            WITH RECURSIVE items AS (
                SELECT p.id AS product_id, NULL::uuid AS version_id, NULL::integer AS version,
                    NULL::varchar AS author
                FROM project_{project}.products p
                WHERE p.id = ANY($1::uuid[]) AND p.active
                UNION ALL
                SELECT p.id, v.id, v.version, v.author
                FROM project_{project}.versions v JOIN project_{project}.products p ON p.id = v.product_id
                WHERE v.id = ANY($2::uuid[]) AND v.active AND p.active
                AND ($4 OR v.version >= 0 AND NOT (
                    v.created_at < p.created_at + $3::text::interval
                    AND NOT EXISTS (
                        SELECT 1 FROM project_{project}.versions older
                        WHERE older.product_id = p.id AND older.version >= 0
                        AND older.creation_order < v.creation_order
                    )
                ))
            ), up AS (
                SELECT p.id AS product_id, f.parent_id, f.name::text AS path
                FROM project_{project}.products p JOIN project_{project}.folders f ON f.id = p.folder_id
                WHERE p.id IN (SELECT product_id FROM items)
                UNION ALL
                SELECT up.product_id, f.parent_id, f.name || '/' || up.path
                FROM up JOIN project_{project}.folders f ON f.id = up.parent_id
            )
            SELECT p.id, p.name, up.path, items.version_id, items.version, items.author
            FROM items
            JOIN project_{project}.products p ON p.id = items.product_id
            JOIN up ON up.product_id = p.id
            WHERE up.parent_id IS NULL
            ORDER BY up.path, p.name, items.version NULLS FIRST
            """,
            product_ids,
            version_ids,
            SAME_PUBLISH,
            every_version,
        )
        return [
            {
                "product": str(row["id"]).replace("-", ""),
                "version": str(row["version_id"]).replace("-", "") if row["version_id"] else None,
                "name": row["name"] + self._version_name(row["version"]),
                "author": row["author"],
                "path": row["path"],
            }
            for row in rows
        ]

    @staticmethod
    def _version_name(version: int | None) -> str:
        return "" if version is None else f" v{version:03d}" if version >= 0 else " HERO"

    async def _visible(self, user_name: str, project: str, items: list[dict[str, Any]]) -> list[dict[str, Any]]:
        """The items this user may know about."""
        try:
            user = await UserEntity.load(user_name)
            if not user.active:
                return []
            await user.ensure_project_access(project)
            access = AccessChecker()
            await access.load(user, project)
        except (NotFoundException, AyonException):
            return []
        return [item for item in items if access[item["path"]]]

    @staticmethod
    def _payload(project: str, items: list[dict[str, Any]]) -> dict[str, Any] | None:
        if not items:
            return None
        versions = sum(item["version"] is not None for item in items)
        kind = "version" if versions == len(items) else "submission" if versions else "product"
        labels = [f"{item['path'].split('/')[-1]}: {item['name']}" for item in items]
        if len(items) == 1:
            title, body = f"New {kind} in {project}", labels[0]
        else:
            title = f"{len(items)} new {kind}s in {project}"
            body = "\n".join(labels[:3]) + (f"\nand {len(labels) - 3} more" if len(labels) > 3 else "")
        payload: dict[str, Any] = {
            "aps": {"alert": {"title": title, "body": body}, "sound": "default", "thread-id": project},
            "project": project,
        }
        if len(items) == 1:
            payload["product"] = items[0]["product"]
            if versions:
                payload["version"] = items[0]["version"]
        return payload
