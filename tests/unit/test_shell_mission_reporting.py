"""Mission driver and report checks: real tool responses and cross-run timing aggregation."""
from types import SimpleNamespace

from scripts.shell_workload_report import render
from tests.integration.shell_workload.workload import ScriptedModel


def test_files_response_reaches_the_next_scripted_model_turn(monkeypatch):
    monkeypatch.setattr(ScriptedModel, "records", [])
    monkeypatch.setattr(ScriptedModel, "_open", [])
    received = []

    def next_call(previous):
        received.append(previous)
        return {"text": "done"}

    monkeypatch.setattr(ScriptedModel, "script", [
        {"function_call": {"name": "files", "args": {"action": "propose", "ops": []}}}, next_call,
    ])
    model = ScriptedModel()
    model.send_prompt_with_tools()
    payload = {"output": {"plan_id": "reviewed-plan"}}
    response = SimpleNamespace(function_response=SimpleNamespace(name="files", response=payload))
    model.send_continuation(contents=[SimpleNamespace(parts=[response])])
    assert received == [payload]
    assert ScriptedModel.records[0].response == payload
    assert ScriptedModel.records[0].t_response is not None


def test_report_aggregates_mission_p50_p95_over_every_run():
    runs = [{"when": "fixture", "wall_s": 1, "code": 0, "versions": {},
             "junit": {"tests": 1, "failures": 0, "errors": 0, "skipped": 0, "time": 1, "cases": []},
             "metrics": {"complex_missions": {"test_mission": {"wall_ms": ms}}}}
            for ms in [20.0, 40.0]]
    report = render(runs)
    assert "| test_mission | 2 | 30.0 | 40.0 |" in report
