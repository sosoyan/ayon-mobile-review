import json
from pathlib import Path

from ayon_server.settings import BaseSettingsModel, SettingsField, secrets_enum

# Written by create_package.py from Config/Local.xcconfig.
_app_file = Path(__file__).parent / "app.json"
APP: dict[str, str] = json.loads(_app_file.read_text()) if _app_file.exists() else {}


class AyonMobileReviewSettings(BaseSettingsModel):
    """Notifications for the Ayon Mobile Review iPhone app."""

    enabled: bool = SettingsField(True, title="Send notifications")
    key_secret: str = SettingsField(
        "",
        title="Apple push key",
        description="The AYON secret that holds the contents of the .p8 file",
        enum_resolver=secrets_enum,
    )
    key_id: str = SettingsField(
        APP.get("PUSH_KEY_ID", ""), title="Key ID", description="Shown next to the key in the Apple account"
    )
    team_id: str = SettingsField(APP.get("DEVELOPMENT_TEAM", ""), title="Team ID")
    bundle_id: str = SettingsField(APP.get("APP_BUNDLE_ID", ""), title="App bundle ID")
