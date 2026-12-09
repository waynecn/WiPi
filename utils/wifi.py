import logging
import os
import subprocess
from dataclasses import dataclass, field

logger = logging.getLogger(__name__)

HOTSPOT_PROFILE = "Hotspot"
DEFAULT_AP_NAME = "RaspberryPi"
DEFAULT_AP_PASS = "raspberry"


@dataclass(frozen=True)
class WifiProfile:
    """A saved NetworkManager Wi-Fi connection profile."""

    name: str
    uuid: str
    ssid: str


@dataclass(frozen=True)
class WifiState:
    """Everything the Wi-Fi page needs, including the not-connected state."""

    connected_profile: str | None
    connected_ssid: str | None
    saved: tuple[WifiProfile, ...] = field(default_factory=tuple)
    nearby: tuple[str, ...] = field(default_factory=tuple)
    ap_mode: bool = False
    ap_name: str | None = None
    radio_enabled: bool = True

    @property
    def available(self) -> list[str]:
        """Nearby SSIDs not already saved or connected."""
        excluded = {profile.ssid for profile in self.saved}
        if self.connected_ssid:
            excluded.add(self.connected_ssid)
        return [ssid for ssid in self.nearby if ssid not in excluded]

    @property
    def saved_and_available(self) -> list[WifiProfile]:
        nearby = set(self.nearby)
        return [profile for profile in self.saved if profile.ssid in nearby]

    @property
    def saved_not_available(self) -> list[WifiProfile]:
        nearby = set(self.nearby)
        return [profile for profile in self.saved if profile.ssid not in nearby]


def _split_terse(line: str) -> list[str]:
    """Split terse nmcli output on unescaped ':' and unescape '\\:' / '\\\\'."""
    fields: list[str] = []
    current: list[str] = []
    escaped = False

    for char in line:
        if escaped:
            current.append(char)
            escaped = False
        elif char == "\\":
            escaped = True
        elif char == ":":
            fields.append("".join(current))
            current = []
        else:
            current.append(char)

    if escaped:
        current.append("\\")
    fields.append("".join(current))
    return fields


def _run_nmcli(args, sudo=False, quiet=False):
    """Run an nmcli command and return stdout, or None on failure."""
    command = (["sudo"] if sudo else []) + ["nmcli"] + list(args)

    try:
        result = subprocess.run(command, capture_output=True, text=True, check=False)
    except OSError as exc:
        logger.error("Failed to run %s: %s", " ".join(command), exc)
        return None

    if result.returncode != 0:
        if not quiet:
            detail = result.stderr.strip() or " ".join(command)
            logger.error("Command failed (exit %s): %s", result.returncode, detail)
        return None

    return result.stdout


def get_wireless_status():
    """Return (device, state, connection) for the Wi-Fi radio.

    Missing values are None; a disconnected radio has state "disconnected"
    and connection None.
    """
    output = _run_nmcli(["-t", "-f", "DEVICE,TYPE,STATE,CONNECTION", "device", "status"])
    if not output:
        return None, None, None

    for line in output.splitlines():
        if not line:
            continue
        fields = _split_terse(line)
        if len(fields) < 4 or fields[1] != "wifi":
            continue
        device, _, state, connection = fields[0], fields[1], fields[2], fields[3]
        if connection in ("", "--"):
            connection = None
        return device, state, connection

    return None, None, None


def get_wireless_device():
    """Return the name of the wireless device, resolved by type."""
    device, _, _ = get_wireless_status()
    return device


def get_profile_ssid(name):
    """Return the SSID stored in a connection profile (works for hidden networks)."""
    output = _run_nmcli(["-t", "-f", "802-11-wireless.ssid", "connection", "show", name])
    if not output:
        return ""

    for line in output.splitlines():
        fields = _split_terse(line)
        if fields and fields[0] == "802-11-wireless.ssid":
            return fields[1] if len(fields) > 1 else ""
    return ""


def get_profile_mode(name):
    """Return a profile's 802-11-wireless.mode ("ap", "infrastructure", ...)."""
    output = _run_nmcli(["-t", "-f", "802-11-wireless.mode", "connection", "show", name])
    if not output:
        return None

    for line in output.splitlines():
        fields = _split_terse(line)
        if fields and fields[0] == "802-11-wireless.mode":
            return fields[1] if len(fields) > 1 else None
    return None


def get_saved_profiles():
    """Return saved Wi-Fi profiles, identified by NAME and UUID."""
    output = _run_nmcli(["-t", "-f", "NAME,UUID,TYPE", "connection", "show"])
    if not output:
        return []

    profiles = []
    for line in output.splitlines():
        if not line:
            continue
        fields = _split_terse(line)
        if len(fields) < 3 or fields[2] != "802-11-wireless":
            continue
        name, uuid = fields[0], fields[1]
        profiles.append(WifiProfile(name=name, uuid=uuid, ssid=get_profile_ssid(name)))
    return profiles


def scan_wifi():
    """Return nearby SSIDs, deduplicated and with hidden/empty SSIDs removed."""
    _run_nmcli(["device", "wifi", "rescan"], sudo=True, quiet=True)

    output = _run_nmcli(["-t", "-f", "SSID", "device", "wifi"])
    if not output:
        return []

    seen = set()
    ssids = []
    for line in output.splitlines():
        fields = _split_terse(line)
        ssid = fields[0] if fields else ""
        if ssid and ssid not in seen:
            seen.add(ssid)
            ssids.append(ssid)
    return ssids


def get_wifi_radio():
    """True unless nmcli reports the Wi-Fi radio as disabled."""
    output = _run_nmcli(["radio", "wifi"])
    return (output or "").strip() != "disabled"


def get_wifi_state():
    """Collect the complete Wi-Fi state. Never returns None."""
    if not get_wifi_radio():
        return WifiState(
            connected_profile=None,
            connected_ssid=None,
            radio_enabled=False,
        )

    _, _, active_name = get_wireless_status()
    nearby = scan_wifi()
    profiles = get_saved_profiles()

    connected_profile = None
    connected_ssid = None
    ap_mode = False
    ap_name = None

    if active_name:
        active_ssid = get_profile_ssid(active_name) or active_name
        mode = get_profile_mode(active_name)
        is_access_point = mode == "ap" or (mode is None and active_name == HOTSPOT_PROFILE)
        if is_access_point:
            ap_mode = True
            ap_name = active_ssid
        else:
            connected_profile = active_name
            connected_ssid = active_ssid

    saved = [
        profile
        for profile in profiles
        if profile.name != active_name and profile.name != HOTSPOT_PROFILE
    ]

    return WifiState(
        connected_profile=connected_profile,
        connected_ssid=connected_ssid,
        saved=tuple(saved),
        nearby=tuple(nearby),
        ap_mode=ap_mode,
        ap_name=ap_name,
        radio_enabled=True,
    )


def connect_to_wifi(ssid, password):
    _run_nmcli(["connection", "delete", HOTSPOT_PROFILE], sudo=True, quiet=True)

    args = ["device", "wifi", "connect", ssid]
    if password:
        args += ["password", password]
    return _run_nmcli(args, sudo=True) is not None


def forget_wifi(profile_name):
    return _run_nmcli(["connection", "delete", profile_name], sudo=True) is not None


def switch_to_wifi(profile_name):
    _run_nmcli(["connection", "delete", HOTSPOT_PROFILE], sudo=True, quiet=True)
    return _run_nmcli(["connection", "up", profile_name], sudo=True) is not None


def set_wifi_radio(enabled):
    return _run_nmcli(["radio", "wifi", "on" if enabled else "off"], sudo=True) is not None


def create_access_point():
    device = get_wireless_device()
    if not device:
        logger.error("No wireless interface found; cannot create access point")
        return False

    ap_name = os.getenv("AP_NAME", DEFAULT_AP_NAME)
    ap_pass = os.getenv("AP_PASS", DEFAULT_AP_PASS)
    return (
        _run_nmcli(
            ["device", "wifi", "hotspot", "ifname", device, "ssid", ap_name, "password", ap_pass],
            sudo=True,
        )
        is not None
    )
