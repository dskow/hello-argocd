import os

from flask import Flask, jsonify

app = Flask(__name__)


@app.get("/")
def hello():
    return jsonify(
        message=os.environ.get("GREETING", "Hello, world!"),
        pod=os.environ.get("HOSTNAME", "unknown"),
    )


@app.get("/healthz")
def healthz():
    return "ok\n"
