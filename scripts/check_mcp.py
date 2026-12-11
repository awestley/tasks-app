"""Exercise both MCP transports against a running, local demo API. No credentials are printed."""

import asyncio
import json
import os
import sys
import uuid
from pathlib import Path

import httpx
from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client
from mcp.client.streamable_http import streamablehttp_client

ROOT = Path(__file__).resolve().parents[1]
BASE = os.environ.get("TASKS_API_URL", "http://127.0.0.1:8000")


def payload(result):
    """A tool's JSON result, whether the server sent it as structured content or as text."""
    content = result.structuredContent
    if content is None:
        return json.loads(result.content[0].text)
    # A tool that returns a list has it wrapped as {"result": [...]}.
    return content["result"] if set(content) == {"result"} else content


async def exercise(session):
    await session.initialize()
    tools = await session.list_tools()
    assert {
        "list_tasks",
        "create_task",
        "add_task",
        "update_task",
        "complete_task",
        "delete_task",
        "list_projects",
        "create_project",
        "parse_task",
        "get_task",
        "update_project",
        "get_project",
        "delete_project",
        "search",
        "update_tasks",
        "delete_tasks",
        "link_item",
        "unlink_item",
        "find_linked",
        "create_tasks",
        "reopen_task",
        "list_labels",
        "parse_tasks",
        "add_heading",
        "update_heading",
        "delete_heading",
        "uncheck_list",
        "get_progress",
        "get_planning_context",
        "propose_plan",
        "apply_plan",
        "set_next_step",
        "list_stuck_tasks",
        "snooze_task",
        "reschedule_task",
    } <= {t.name for t in tools.tools}
    prompts = await session.list_prompts()
    expected = {"flesh_out_task", "plan_project", "capture_in_notebook", "deep_think", "unstick_task", "daily_checkin"}
    assert expected <= {p.name for p in prompts.prompts}
    prompt = await session.get_prompt("flesh_out_task", {"task_id": "00000000-0000-0000-0000-000000000000"})
    assert "get_task" in prompt.messages[0].content.text
    preview = await session.call_tool(
        "parse_task", {"text": "Order pizza Friday afternoon", "time_zone": "America/New_York"}
    )
    assert not preview.isError, preview
    parsed = preview.structuredContent or json.loads(preview.content[0].text)
    assert parsed["title"] == "Order pizza"
    assert parsed["due_time"] == "15:00"
    made = await session.call_tool(
        "create_task",
        {
            "title": "MCP verification task",
            "due_date": "2099-10-30",
            "due_time": "15:00",
            "time_zone": "America/New_York",
            "reminder_minutes": 15,
            "checklist": [{"title": "First item"}, {"title": "Second item"}],
        },
    )
    assert not made.isError, made
    task = made.structuredContent
    if not task:
        task = json.loads(made.content[0].text)
    assert task["due_time"] == "15:00" and task["reminder_minutes"] == 15
    assert len(task["checklist"]) == 2
    assert all(item["id"] and not item["completed"] for item in task["checklist"])
    changed_items = [{**task["checklist"][0], "completed": True}, task["checklist"][1]]
    updated = await session.call_tool(
        "update_task",
        {
            "task_id": task["id"],
            "version": task["version"],
            "changes": {"title": "MCP verified", "checklist": changed_items, "reminder_minutes": 30},
        },
    )
    assert not updated.isError, updated
    stale = await session.call_tool("complete_task", {"task_id": task["id"], "version": 1})
    assert stale.isError
    completed = await session.call_tool("complete_task", {"task_id": task["id"], "version": 2})
    assert not completed.isError, completed
    if completed.structuredContent:
        assert all(item["completed"] for item in completed.structuredContent["checklist"])
    note = "pc://notes/note/mcp-verification"
    linked = await session.call_tool("link_item", {"task_id": task["id"], "ref": note, "title": "Verification note"})
    assert not linked.isError, linked
    link = linked.structuredContent or json.loads(linked.content[0].text)
    found = await session.call_tool("find_linked", {"ref": note})
    assert not found.isError, found
    # The app contract's references shape: {"items": [summary, ...]}, each with the item's ref.
    found_items = (found.structuredContent or json.loads(found.content[0].text))["items"]
    assert task["ref"] in {item["ref"] for item in found_items}
    detail = await session.call_tool("get_task", {"task_id": task["id"]})
    assert not detail.isError, detail
    unlinked = await session.call_tool("unlink_item", {"task_id": task["id"], "link_id": link["id"]})
    assert not unlinked.isError, unlinked
    searched = await session.call_tool("search", {"query": "MCP verified", "types": "task"})
    assert not searched.isError, searched
    assert task["ref"] in {item["ref"] for item in payload(searched)["items"]}
    batch = await session.call_tool(
        "update_tasks", {"tasks": [{"task_id": task["id"], "version": 3}], "changes": {"priority": 2}}
    )
    assert not batch.isError, batch
    assert payload(batch)["changed"] == 1, batch
    deleted = await session.call_tool("delete_tasks", {"tasks": [{"task_id": task["id"], "version": 4}]})
    assert not deleted.isError, deleted
    assert payload(deleted)["changed"] == 1, deleted
    line = {"text": "MCP quick add tomorrow 3pm p2", "time_zone": "America/New_York", "id": str(uuid.uuid4())}
    added = await session.call_tool("add_task", line)
    assert not added.isError, added
    quick = payload(added)["task"]
    assert quick["title"] == "MCP quick add" and quick["due_time"] == "15:00" and quick["priority"] == 2, quick
    retried = await session.call_tool("add_task", line)
    assert payload(retried)["task"]["id"] == quick["id"] == line["id"], retried
    removed = await session.call_tool("delete_task", {"task_id": quick["id"], "version": quick["version"]})
    assert not removed.isError, removed
    boxes = [
        {"title": "MCP checkbox one", "labels": ["mcp-check"], "id": str(uuid.uuid4())},
        {"title": "MCP checkbox two"},
    ]
    created = await session.call_tool("create_tasks", {"tasks": boxes})
    assert not created.isError, created
    made_tasks = [item["task"] for item in payload(created)["results"]]
    assert payload(created)["created"] == 2 and made_tasks[0]["id"] == boxes[0]["id"], created
    labels = await session.call_tool("list_labels", {})
    assert "mcp-check" in {label["name"] for label in payload(labels)}, labels
    done = await session.call_tool("complete_task", {"task_id": made_tasks[0]["ref"], "version": 1})
    reopened = await session.call_tool(
        "reopen_task", {"task_id": made_tasks[0]["id"], "version": payload(done)["version"]}
    )
    assert not reopened.isError and payload(reopened)["completed"] is False, reopened
    snoozed = await session.call_tool(
        "snooze_task", {"task_id": made_tasks[1]["id"], "text": "in 2 hours", "time_zone": "America/New_York"}
    )
    assert not snoozed.isError and payload(snoozed)["snoozed_until"], snoozed
    unread = await session.call_tool("snooze_task", {"task_id": made_tasks[1]["id"], "text": "whenever"})
    assert unread.isError, unread
    moved = await session.call_tool(
        "reschedule_task", {"task_id": made_tasks[1]["id"], "text": "tomorrow 8am", "time_zone": "America/New_York"}
    )
    assert not moved.isError and payload(moved)["due_time"] == "08:00", moved
    targets = [{"task_id": made_tasks[0]["id"], "version": 3}, {"task_id": made_tasks[1]["id"], "version": 3}]
    cleaned = await session.call_tool("delete_tasks", {"tasks": targets})
    assert payload(cleaned)["changed"] == 2, cleaned


async def main():
    async with httpx.AsyncClient(base_url=BASE) as client:
        login = await client.post(
            "/auth/dev", headers={"Origin": os.environ.get("PUBLIC_URL", "http://localhost:5173")}
        )
        login.raise_for_status()
        token_response = await client.post(
            "/api/v1/tokens",
            json={"name": "MCP verification"},
            headers={"Origin": os.environ.get("PUBLIC_URL", "http://localhost:5173")},
        )
        token_response.raise_for_status()
        token = token_response.json()
        try:
            params = StdioServerParameters(
                command=sys.executable,
                args=["-m", "tasks.mcp_server"],
                cwd=str(ROOT / "api"),
                env={**os.environ, "TASKS_TOKEN": token["token"], "TASKS_API_URL": BASE},
            )
            async with stdio_client(params) as (read, write):
                async with ClientSession(read, write) as session:
                    await exercise(session)
            async with streamablehttp_client(BASE + "/mcp/", headers={"Authorization": "Bearer " + token["token"]}) as (
                read,
                write,
                _,
            ):
                async with ClientSession(read, write) as session:
                    await exercise(session)
            print(
                "PASS: stdio and HTTP MCP discovery, prompts, parse, create, update, conflict, checklist, reminders, links, search, bulk update, complete, delete, quick add with a retry, bulk create, labels, reopen, typed snooze and reschedule"
            )
        finally:
            await client.delete(
                "/api/v1/tokens/" + token["id"],
                headers={"Origin": os.environ.get("PUBLIC_URL", "http://localhost:5173")},
            )


asyncio.run(main())
