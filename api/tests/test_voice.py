"""Voice capture with a fake model and a fake transcription service. No network and no API key are used."""

from types import SimpleNamespace

import httpx
import pytest

from tasks import voice
from tasks.config import settings
from tasks.voice import DraftChecklistItem, DraftList, DraftTask


def draft(title, **fields):
    values = dict(
        title=title,
        description="",
        project_id=None,
        due_date=None,
        due_time=None,
        reminder_minutes=None,
        recurrence=None,
        priority=4,
        labels=[],
        checklist=[],
    )
    values.update(fields)
    return DraftTask(**values)


@pytest.fixture
def model(workspace, monkeypatch):
    client, other, _ = workspace
    monkeypatch.setattr(settings, "anthropic_api_key", "test-key")
    state = SimpleNamespace(
        output=DraftList(tasks=[], note=""), raw=None, stop_reason="end_turn", request=None, error=None
    )

    async def create(**request):
        state.request = request
        if state.error:
            raise state.error
        # Like the API: a refusal carries no JSON, other replies carry the structured output as text.
        text = "" if state.stop_reason == "refusal" else (state.raw or state.output.model_dump_json())
        return SimpleNamespace(content=[SimpleNamespace(type="text", text=text)], stop_reason=state.stop_reason)

    fake = SimpleNamespace(messages=SimpleNamespace(create=create))
    monkeypatch.setattr(voice, "client", lambda: fake)
    return SimpleNamespace(client=client, other=other, state=state)


def test_config_reports_what_is_set_up(client, monkeypatch):
    for key in ("anthropic_api_key", "elevenlabs_api_key", "openai_api_key"):
        monkeypatch.setattr(settings, key, "")
    assert client.get("/api/v1/voice").json() == {"parse": False, "transcription": None}
    monkeypatch.setattr(settings, "anthropic_api_key", "k")
    monkeypatch.setattr(settings, "openai_api_key", "k")
    assert client.get("/api/v1/voice").json() == {"parse": True, "transcription": "openai"}
    monkeypatch.setattr(settings, "elevenlabs_api_key", "k")
    assert client.get("/api/v1/voice").json()["transcription"] == "elevenlabs"


def test_parse_without_a_key_is_unavailable(client, monkeypatch):
    monkeypatch.setattr(settings, "anthropic_api_key", "")
    response = client.post("/api/v1/voice/parse", json={"transcript": "buy milk"})
    assert response.status_code == 503


def test_parse_returns_cleaned_drafts_ready_to_create(model):
    client = model.client
    home = client.post("/api/v1/projects", json={"name": "Home", "space": "personal"}).json()
    work = client.post("/api/v1/projects", json={"name": "Launch", "space": "work"}).json()
    client.post("/api/v1/tasks", json={"title": "Old", "labels": ["errands"]})
    model.state.output = DraftList(
        note="",
        tasks=[
            draft(
                "  Call   the dentist ",
                due_date="2027-01-08",
                due_time="15:00",
                reminder_minutes=30,
                priority=2,
                labels=["@Health", "health"],
            ),
            draft("Fix the gutter", project_id=home["id"], checklist=[DraftChecklistItem(title="Buy ladder")]),
            draft("Ship the beta", project_id=work["id"], due_date="2027-02-01", recurrence="weekly"),
            # Everything the API would refuse is dropped from the task, not the task itself.
            draft(
                "Water plants",
                project_id="not-a-project",
                due_date="someday",
                due_time="25:00",
                reminder_minutes=20,
                recurrence="daily",
                priority=9,
            ),
            draft("   "),
        ],
    )
    response = client.post(
        "/api/v1/voice/parse",
        json={"transcript": "um so call the dentist friday at three", "time_zone": "America/New_York"},
    )
    assert response.status_code == 200, response.text
    body = response.json()
    first, gutter, beta, plants = body["tasks"]
    assert len(body["tasks"]) == 4
    assert first["title"] == "Call the dentist"
    assert (first["due_date"], first["due_time"], first["reminder_minutes"]) == ("2027-01-08", "15:00", 30)
    assert first["labels"] == ["health"] and first["priority"] == 2
    assert first["time_zone"] == "America/New_York" and first["space"] == "personal"
    assert gutter["project_id"] == home["id"] and gutter["checklist"] == [{"title": "Buy ladder", "completed": False}]
    assert beta["space"] == "work" and beta["recurrence"] == "weekly"
    assert plants["project_id"] is None and plants["due_date"] is None and plants["due_time"] is None
    assert plants["reminder_minutes"] is None and plants["recurrence"] is None and plants["priority"] == 4

    # The model sees today's date, the user's projects and labels, and the transcript as data.
    prompt = model.state.request["messages"][0]["content"]
    assert "Home (personal)" in prompt and "Launch (work)" in prompt and "errands" in prompt
    assert "<transcript>\num so call the dentist friday at three\n</transcript>" in prompt
    assert model.state.request["model"] == settings.voice_model
    assert model.state.request["output_config"]["format"]["type"] == "json_schema"

    # The drafts go straight into bulk create.
    created = client.post("/api/v1/tasks/create", json={"tasks": body["tasks"]})
    assert created.status_code == 200, created.text
    assert all(item["ok"] for item in created.json()["results"])


def test_parse_only_sees_own_projects(model):
    client, other = model.client, model.other
    theirs = client.post("/api/v1/projects", json={"name": "Secret"}, headers=other).json()
    model.state.output = DraftList(tasks=[draft("Peek", project_id=theirs["id"])], note="")
    body = client.post("/api/v1/voice/parse", json={"transcript": "peek in secret"}).json()
    assert body["tasks"][0]["project_id"] is None
    assert "Secret" not in model.state.request["messages"][0]["content"]


def test_parse_passes_the_note_and_handles_refusals(model):
    model.state.output = DraftList(tasks=[], note="Nothing here is a task.")
    body = model.client.post("/api/v1/voice/parse", json={"transcript": "what a nice day"}).json()
    assert body == {"tasks": [], "note": "Nothing here is a task."}
    model.state.stop_reason = "refusal"
    body = model.client.post("/api/v1/voice/parse", json={"transcript": "x"}).json()
    assert body["tasks"] == [] and body["note"]


def test_parse_reports_model_errors(model):
    request = httpx.Request("POST", "https://api.anthropic.com/v1/messages")
    model.state.error = voice.anthropic.APIConnectionError(request=request)
    response = model.client.post("/api/v1/voice/parse", json={"transcript": "buy milk"})
    assert response.status_code == 502


def test_transcribe_without_a_service_is_unavailable(client, monkeypatch):
    monkeypatch.setattr(settings, "elevenlabs_api_key", "")
    monkeypatch.setattr(settings, "openai_api_key", "")
    response = client.post("/api/v1/voice/transcribe", files={"audio": ("a.webm", b"x", "audio/webm")})
    assert response.status_code == 503


@pytest.mark.parametrize("provider", ["elevenlabs", "openai"])
def test_transcribe_sends_the_recording_to_the_configured_service(client, monkeypatch, provider):
    monkeypatch.setattr(settings, "elevenlabs_api_key", "eleven" if provider == "elevenlabs" else "")
    monkeypatch.setattr(settings, "openai_api_key", "open")
    seen = {}

    def handler(request: httpx.Request):
        seen["url"] = str(request.url)
        seen["headers"] = request.headers
        seen["body"] = request.read()
        return httpx.Response(200, json={"text": " Buy milk tomorrow. "})

    real = httpx.AsyncClient
    monkeypatch.setattr(voice.httpx, "AsyncClient", lambda **kw: real(transport=httpx.MockTransport(handler)))
    response = client.post(
        "/api/v1/voice/transcribe",
        files={"audio": ("clip", b"RIFFdata", "audio/webm;codecs=opus")},
        data={"language": "en"},
    )
    assert response.status_code == 200, response.text
    assert response.json() == {"text": "Buy milk tomorrow.", "provider": provider}
    if provider == "elevenlabs":
        assert seen["url"] == "https://api.elevenlabs.io/v1/speech-to-text"
        assert seen["headers"]["xi-api-key"] == "eleven"
        assert b"scribe_v3" in seen["body"] and b'filename="audio.webm"' in seen["body"]
    else:
        assert seen["url"] == "https://api.openai.com/v1/audio/transcriptions"
        assert seen["headers"]["authorization"] == "Bearer open"
        assert b"gpt-transcribe" in seen["body"]


def test_transcribe_maps_service_errors(client, monkeypatch):
    monkeypatch.setattr(settings, "elevenlabs_api_key", "eleven")
    real = httpx.AsyncClient
    transport = httpx.MockTransport(lambda request: httpx.Response(401, json={"detail": "bad key"}))
    monkeypatch.setattr(voice.httpx, "AsyncClient", lambda **kw: real(transport=transport))
    response = client.post("/api/v1/voice/transcribe", files={"audio": ("a.webm", b"x", "audio/webm")})
    assert response.status_code == 502
    response = client.post("/api/v1/voice/transcribe", files={"audio": ("a.webm", b"", "audio/webm")})
    assert response.status_code == 422


def test_voice_needs_sign_in(client):
    client.headers.pop("Authorization")
    assert client.get("/api/v1/voice").status_code == 401
    assert client.post("/api/v1/voice/parse", json={"transcript": "x"}).status_code == 401


def test_transcribe_refuses_oversized_uploads_before_reading(client, monkeypatch):
    monkeypatch.setattr(settings, "elevenlabs_api_key", "eleven")
    monkeypatch.setattr(voice, "MAX_AUDIO_BYTES", 10)
    response = client.post("/api/v1/voice/transcribe", files={"audio": ("a.webm", b"x" * 70000, "audio/webm")})
    assert response.status_code == 413


def test_transcribe_rejects_a_non_json_reply(client, monkeypatch):
    monkeypatch.setattr(settings, "elevenlabs_api_key", "eleven")
    real = httpx.AsyncClient
    transport = httpx.MockTransport(lambda request: httpx.Response(200, text="<html>"))
    monkeypatch.setattr(voice.httpx, "AsyncClient", lambda **kw: real(transport=transport))
    response = client.post("/api/v1/voice/transcribe", files={"audio": ("a.webm", b"x", "audio/webm")})
    assert response.status_code == 502


def test_parse_drops_a_time_skipped_by_daylight_saving(model):
    model.state.output = DraftList(
        tasks=[draft("Early call", due_date="2027-03-14", due_time="02:30", reminder_minutes=10)], note=""
    )
    body = model.client.post(
        "/api/v1/voice/parse", json={"transcript": "call at 2:30", "time_zone": "America/New_York"}
    ).json()
    task = body["tasks"][0]
    assert task["due_date"] == "2027-03-14" and task["due_time"] is None and task["reminder_minutes"] is None
    assert model.client.post("/api/v1/tasks/create", json={"tasks": body["tasks"]}).status_code == 200


def test_parse_reports_a_cut_off_or_malformed_reply(model):
    model.state.stop_reason = "max_tokens"
    assert model.client.post("/api/v1/voice/parse", json={"transcript": "x"}).status_code == 502
    model.state.stop_reason = "end_turn"
    model.state.raw = '{"tasks": ['
    assert model.client.post("/api/v1/voice/parse", json={"transcript": "x"}).status_code == 502
