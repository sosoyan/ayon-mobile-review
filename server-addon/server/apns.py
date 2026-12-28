"""A minimal client for the Apple Push Notification service."""

import re
import sys
import time
from pathlib import Path
from typing import Any

import httpx
import jwt

# Last on the path, so a copy that AYON itself brings along wins.
sys.path.append(str(Path(__file__).parent / "vendor"))

HOSTS = {
    "production": "https://api.push.apple.com",
    "development": "https://api.sandbox.push.apple.com",
}
# Apple refuses tokens older than an hour, and new ones more often than every 20 minutes.
TOKEN_LIFETIME = 45 * 60


def normalize_key(text: str) -> str:
    """Restores the line breaks a single-line input field removes from a .p8 file."""
    body = re.sub(r"-----[A-Z ]+-----|\\n|\s", "", text)
    lines = [body[i : i + 64] for i in range(0, len(body), 64)]
    return "\n".join(["-----BEGIN PRIVATE KEY-----", *lines, "-----END PRIVATE KEY-----", ""])


class APNsError(Exception):
    def __init__(self, status: int, reason: str) -> None:
        super().__init__(f"Apple answered {status}: {reason}")
        self.device_is_gone = status == 410 or reason in ("BadDeviceToken", "DeviceTokenNotForTopic")


class APNs:
    _tokens: dict[tuple[str, str, str], tuple[float, str]] = {}

    def __init__(self, key: str, key_id: str, team_id: str, bundle_id: str) -> None:
        self.key = normalize_key(key)
        self.key_id = key_id.strip()
        self.team_id = team_id.strip()
        self.bundle_id = bundle_id.strip()
        self.client = httpx.AsyncClient(http2=True, timeout=20)

    async def __aenter__(self) -> "APNs":
        return self

    async def __aexit__(self, *_: Any) -> None:
        await self.client.aclose()

    def _token(self) -> str:
        cache_key = (self.team_id, self.key_id, self.key)
        issued, token = self._tokens.get(cache_key, (0.0, ""))
        now = time.time()
        if now - issued > TOKEN_LIFETIME:
            token = jwt.encode(
                {"iss": self.team_id, "iat": int(now)}, self.key, algorithm="ES256", headers={"kid": self.key_id}
            )
            self._tokens[cache_key] = (now, token)
        return token

    async def send(self, device: str, environment: str, payload: dict[str, Any]) -> None:
        response = await self.client.post(
            f"{HOSTS[environment]}/3/device/{device}",
            json=payload,
            headers={
                "authorization": f"bearer {self._token()}",
                "apns-topic": self.bundle_id,
                "apns-push-type": "alert",
                "apns-priority": "10",
            },
        )
        if response.status_code != 200:
            try:
                reason = response.json().get("reason", "")
            except ValueError:
                reason = ""
            raise APNsError(response.status_code, reason)
