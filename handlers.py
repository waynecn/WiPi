from utils import wifi


# Handlers Methods
def handle_get_wifi():
    """Return the complete Wi-Fi state; never None."""
    return wifi.get_wifi_state()


def handle_post_wifi(ssid, password):
    if not ssid:
        return "No network selected."

    if wifi.connect_to_wifi(ssid, password):
        return f"Connected to {ssid}!"
    return "Connection error."


def handle_delete_wifi(profile_name):
    if not profile_name:
        return "No network selected."

    if wifi.forget_wifi(profile_name):
        return f"{profile_name} forgotten!"
    return "Operation error."


def handle_switch_wifi(profile_name):
    if not profile_name:
        return "No network selected."

    if wifi.switch_to_wifi(profile_name):
        return f"Switched to {profile_name}!"
    return "Error during connection switch."


def handle_ap_mode():
    if wifi.create_access_point():
        return "Access point created"
    return "Error during access point creation."


def handle_set_wifi_radio(enabled):
    if wifi.set_wifi_radio(enabled):
        return "Wi-Fi turned on." if enabled else "Wi-Fi turned off."
    return "Error changing the Wi-Fi radio state."
