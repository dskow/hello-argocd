"""Run an installed command such as gunicorn or uvicorn inside the agent."""
import os
import sys
from importlib.metadata import entry_points

name = os.environ["RAMPART_APP_COMMAND"]
os.chdir(os.environ["RAMPART_APP_DIR"])
sys.path[0] = os.getcwd()
sys.argv[0] = name

matches = list(entry_points(group="console_scripts", name=name))
if not matches:
    sys.exit(f"[launch] ERROR: no installed command called '{name}'")
sys.exit(matches[0].load()())
