import os

from dotenv import load_dotenv

# Load configuration before importing modules that read it.
load_dotenv()

from flask import Flask, request, redirect, url_for, render_template, session

from utils import system
import handlers

app = Flask(__name__)
app.secret_key = "flask_dashboard"

# Login Credentials
USERNAME = os.getenv("USERNAME")
PASSWORD = os.getenv("PASSWORD")


def login_required(f):
    from functools import wraps
    @wraps(f)
    def decorated(*args, **kwargs):
        if not session.get("logged_in"):
            return redirect(url_for("login"))
        return f(*args, **kwargs)
    return decorated

# API Routes
@app.route("/login", methods=["GET", "POST"])
def login():
    if request.method == "POST":
        if request.form["username"] == USERNAME and request.form["password"] == PASSWORD:
            session["logged_in"] = True
            return redirect(url_for("dashboard"))
        else:
            return "Credenziali errate", 401
    return render_template("login.html")

@app.route("/logout")
def logout():
    session.pop("logged_in", None)
    return redirect(url_for("login"))

@app.route("/")
def index():
    return redirect("/wifi")

@app.route("/wifi", methods=["GET", "POST", "DELETE", "PUT"])
@login_required
def wifi_page():
    message = ""

    if request.method == "POST":
        action = request.form.get("action")

        match action:
            case "connect":
                message = handlers.handle_post_wifi(
                    request.form.get("ssid"), request.form.get("password")
                )
            case "forget":
                message = handlers.handle_delete_wifi(request.form.get("profile"))
            case "switch":
                message = handlers.handle_switch_wifi(request.form.get("profile"))
            case "ap_mode":
                message = handlers.handle_ap_mode()
            case "wifi_on":
                message = handlers.handle_set_wifi_radio(True)
            case "wifi_off":
                message = handlers.handle_set_wifi_radio(False)

    state = handlers.handle_get_wifi()

    return render_template("wifi.html",
                           available=state.available,
                           saved_and_available=state.saved_and_available,
                           saved_not_available=state.saved_not_available,
                           connected_profile=state.connected_profile,
                           connected_ssid=state.connected_ssid,
                           ap_mode=state.ap_mode,
                           ap_name=state.ap_name,
                           radio_enabled=state.radio_enabled,
                           message=message)

@app.route("/dashboard", methods=["GET", "POST"])
@login_required
def dashboard():

    if request.method == "POST":
        action = request.form.get("action")

        match action:
            case "shutdown":
                system.shutdown()
            case "reboot":
                system.reboot()

    sys_info = system.get_system_info()
    containers = system.get_docker_info()
    return render_template("dashboard.html", sys=sys_info, containers=containers)


if __name__ == "__main__":
    app.run(host="0.0.0.0", port=8899)
