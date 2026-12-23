#!/usr/bin/env python3
"""Offline App Server fixture for the isolated simulator UI test."""
import json
import sys
import threading


def emit(**message):
    print(json.dumps(message), flush=True)


def event(method, **data):
    emit(method=method, params=dict(threadId="fixture", **data))


def finish():
    event("item/completed", item=dict(type="agentMessage", phase="final_answer",
                                     text="Fixture complete", id="end"))
    event("turn/completed", turn=dict(id="round", status="completed"))


for line in sys.stdin:
    m = json.loads(line)
    if "id" not in m:
        continue
    if m["method"] == "turn/start":
        emit(id=m["id"], result=dict(turn=dict(id="round")))
        event("turn/started", turn=dict(id="round"))
        event("item/agentMessage/delta", itemId="intro", delta="Streaming")
        threading.Timer(21, finish).start()
    else:
        emit(id=m["id"], result=dict(thread=dict(id="fixture")))
