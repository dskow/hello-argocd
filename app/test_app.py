from app import app


def test_hello(monkeypatch):
    monkeypatch.setenv("GREETING", "Hi")
    monkeypatch.setenv("HOSTNAME", "pod-1")
    response = app.test_client().get("/")
    assert response.status_code == 200
    assert response.get_json() == {"message": "Hi", "pod": "pod-1"}


def test_healthz():
    assert app.test_client().get("/healthz").status_code == 200
