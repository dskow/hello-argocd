"""Start a Python app under the Rampart agent.

Usage: python /rampart/launch.py <console script or file.py> [app arguments]

The agent instruments the process it runs in, so it cannot be a separate
container. It takes its mode from the Rampart server, so this checks what the
server will send and refuses to start the app in any mode but the expected one.
"""
import os
import sys
import threading
import time

LIB = "/rampart/lib"
AUDIT_LOG = "/app/damper_audit.log"  # path is fixed in the agent
AUDIT_LOG_MAX_BYTES = 50 * 1024 * 1024


def fail(message):
    sys.exit(f"[launch] ERROR: {message}")


def server_config(url, key):
    """Fetch the agent configuration that the server holds for this API key."""
    import rampart_client
    from rampart_client.apis import AgentApi

    client = rampart_client.ApiClient(rampart_client.Configuration(host=url.split(",")[0]))
    client.configuration.discard_unknown_keys = True
    for attempt in range(1, 11):
        try:
            text = AgentApi(client).get_config(key, _request_timeout=10).original_configuration
            break
        except rampart_client.exceptions.ApiException as e:
            fail(f"the server rejected the request (HTTP {e.status}). Check the API key and its context.")
        except Exception as e:  # network not ready yet, e.g. a service mesh proxy starting
            if attempt == 10:
                fail(f"cannot reach the Rampart server: {type(e).__name__}")
            time.sleep(3)
    pairs = (line.split("=", 1) for line in text.splitlines() if "=" in line and not line.lstrip().startswith("#"))
    return {k.strip(): v.strip() for k, v in pairs}


def effective_mode(config):
    """The strictest mode any configured listener would run in."""
    modes = [config.get("DamperEventTrackerConfig.mode", "train").lower()]
    if "PolicyEventTracker" in config.get("RuntimeConfig.listenerClassNames", "").split(","):
        for flag, mode in (("isPolicyEnforcing", "enforce"), ("isPolicyChecking", "complain")):
            if config.get(f"PolicyEventTrackerConfig.{flag}", "false").lower() == "true":
                modes.append(mode)
    if config.get("RuntimeConfig.phase", "TRAIN").upper() != "TRAIN":
        modes.append("enforce")
    return max(modes, key=lambda m: ["train", "complain", "enforce"].index(m) if m in ("train", "complain") else 2)


def limit_audit_log():
    """The agent appends to this file forever; keep it from filling the node."""
    while True:
        time.sleep(60)
        if os.path.getsize(AUDIT_LOG) > AUDIT_LOG_MAX_BYTES:
            os.truncate(AUDIT_LOG, 0)


def main():
    if len(sys.argv) < 2:
        fail("no app given")
    url = os.environ.get("RAMPART_SERVER__BASE_URL") or fail("RAMPART_SERVER__BASE_URL is not set")
    key = os.environ.get("RAMPART_AGENT__API_KEY") or fail("RAMPART_AGENT__API_KEY is not set")
    # The agent makes every audited call in the app fail if this is missing.
    if not os.access(AUDIT_LOG, os.W_OK):
        fail(f"{AUDIT_LOG} must be mounted and writable")

    # Last on the path, so the app's own packages win over the agent's.
    sys.path.append(LIB)

    expected = os.environ.get("RAMPART_EXPECT_MODE", "train").lower()
    config = server_config(url, key)
    mode = effective_mode(config)
    if mode != expected:
        fail(f"the server has this agent in '{mode}' mode, expected '{expected}'. Not starting the app.")
    # Without these the agent raises inside the app, or records nothing.
    trackers = config.get("RuntimeConfig.listenerClassNames", "").split(",")
    if "PolicyEventTracker" in trackers and "RuntimeConfig.soaComponentType" not in config:
        fail("the server configuration lacks RuntimeConfig.soaComponentType. See python-train.config.")
    if not {"PolicyEventTracker", "DamperEventTracker"} & set(trackers):
        fail("the server configuration has no Python event tracker. See python-train.config.")
    print(f"[launch] Rampart agent mode: {mode}", flush=True)
    threading.Thread(target=limit_audit_log, daemon=True).start()

    target, args = sys.argv[1], sys.argv[2:]
    if target.endswith(".py"):
        folder, script = os.path.split(os.path.abspath(target))
    else:
        os.environ["RAMPART_APP_COMMAND"] = target
        os.environ["RAMPART_APP_DIR"] = os.getcwd()
        folder, script = "/rampart/entry", "rampart_entry.py"

    import damper.rampart_agent as agent

    sys.argv = ["damper", f"-w={os.path.dirname(agent.__file__)}", f"-d={folder}", script, *args]
    sys.path.pop(0)  # this script's folder
    agent.run_agent()


if __name__ == "__main__":
    main()
