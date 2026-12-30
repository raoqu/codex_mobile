#!/usr/bin/env python3
"""Offline App Server fixture for the isolated simulator UI test."""
import json
import os
from pathlib import Path
import sqlite3
import sys
import threading
import time
import uuid

thread = str(uuid.uuid4())
project = None
branch_title = None
ephemeral = False
answered = threading.Event()


def emit(**message):
    print(json.dumps(message), flush=True)


def event(method, **data):
    emit(method=method, params=dict(threadId=thread, **data))


def finish(text="Fixture complete"):
    event("item/completed", item=dict(type="agentMessage", phase="final_answer", text=text, id="end"))
    event("turn/completed", turn=dict(id="round", status="completed"))


def stream_progress():
    for step in range(60):
        if answered.wait(0.45):
            return
        event("item/agentMessage/delta", itemId="progress", delta=f"\n\n已检查第 {step + 1} 项")


def fixture_home():
    home = Path(os.environ["CODEX_HOME"]).resolve()
    local = Path(__file__).resolve().parents[1] / ".local"
    if home.parent.parent != local or not home.match("uitest.*/desktop"):
        raise RuntimeError("Not a simulator fixture")
    return home


def record_thread(prompt):
    home = fixture_home()
    now = int(time.time())
    with sqlite3.connect(home / "state_5.sqlite") as db:
        db.execute("""INSERT INTO threads VALUES(?,?,'p',NULL,?,'',1800000000000,0,0,0,
                    'vscode','codex_mobile','user',0,NULL)""", (thread, str(Path.cwd()), prompt))
    with sqlite3.connect(home / "thread_history_1.sqlite") as db:
        db.execute("INSERT INTO thread_history_projection_state VALUES(?,'v1',1,1)", (thread,))
        db.execute("INSERT INTO thread_turns VALUES(?,'round',1,?,'completed','u','a',?)", (thread, now, now))


goal=None
for line in sys.stdin:
    m = json.loads(line)
    if "id" not in m:
        continue
    if m["id"] == "stream-request":
        answered.set()
        assert m["result"]["answers"] == {"note": {"answers": ["Still here"]}}
        event("serverRequest/resolved", requestId=m["id"])
        finish("已收到完整回复")
        continue
    if m["id"] == "letter-request":
        answers = m["result"]["answers"]
        assert answers == {"letter": {"answers": ["B"]}, "note": {"answers": ["Hi"]}}
        event("serverRequest/resolved", requestId=m["id"])
        finish("B 的下一个字母是 C。Hi")
        continue
    params = m["params"]
    if m["method"] == "account/rateLimits/read":
        now = int(time.time())
        used = 100 if Path(os.environ["MOBILE_HOME"]).name == "second" else 39
        emit(id=m["id"], result=dict(rateLimitsByLimitId=dict(codex=dict(
            primary=dict(usedPercent=6, windowDurationMins=300, resetsAt=now + 7200),
            secondary=dict(usedPercent=used, windowDurationMins=10080, resetsAt=now + 174600)))))
    elif m["method"] in ("thread/start", "thread/resume", "thread/fork"):
        if m["method"] == "thread/fork":
            assert (fixture_home() / f"writer-{params['threadId']}").read_text() == "held"
            assert params["excludeTurns"] and params["threadSource"] == "user"
            project = "p"
        else:
            thread = params.get("threadId", thread)
            project = params.get("projectId")
        if m["method"] == "thread/resume" and (lock := fixture_home() / f"writer-{thread}").exists():
            # Exercise a real backoff, then reproduce the terminal rejection
            # at resume without spending two minutes on the remaining delays.
            phase = lock.read_text()
            if phase in ("busy", "busy-fork", "held"):
                if phase != "held":
                    lock.write_text("last" if phase == "busy" else "last-fork")
                error = f"thread {thread} already has an active writer"
            else:
                if phase == "last-fork":
                    lock.write_text("held")
                else:
                    lock.unlink()
                error = "其他窗口仍占用这个会话，本条消息尚未发送。请关闭 Mac 上的该会话后重发，或点项目旁的「+」并行开启新会话。"
            emit(id=m["id"], error=dict(message=error))
            continue
        ephemeral = params.get("ephemeral", False)
        modes = {"workspace-write": "workspaceWrite", "danger-full-access": "dangerFullAccess", "read-only": "readOnly"}
        emit(id=m["id"], result=dict(thread=dict(id=thread, projectId=project), approvalPolicy=params["approvalPolicy"], sandbox=dict(type=modes[params["sandbox"]])))
    elif m["method"]=="thread/goal/set":
        assert params["status"] == "active"
        objective = params["objective"]
        if "样例保留输入" in objective:
            assert "仅实现已确认的交互优化" in objective and "交互回归测试" in objective
            assert "Git 提交" in objective and "部署" in objective and "样例防误触" not in objective
        elif "样例解耦" in objective or "样例提醒" in objective:
            assert "Git 提交" in objective and "部署" in objective
            if "样例解耦" in objective:
                assert "架构问题" in objective and "样例分层" not in objective
            else:
                assert "实现新功能" in objective and "样例搜索" not in objective
        else:
            assert "样例分组" in objective
        goal=dict(threadId=thread, objective=params["objective"],status="active",tokensUsed=12,timeUsedSeconds=2)
        emit(id=m["id"],result=dict(goal=goal))
        event("turn/started", turn=dict(id="round"))
        goal["status"]="complete"
        event("thread/goal/updated",goal=goal)
        finish("模拟已完成，等待发布核验")
    elif m["method"]=="thread/goal/get":
        emit(id=m["id"],result=dict(goal=goal))
    elif m["method"] == "thread/archive":
        with sqlite3.connect(fixture_home() / "state_5.sqlite") as db:
            db.execute("UPDATE threads SET archived=1 WHERE id=?", (params["threadId"],))
        emit(id=m["id"], result={})
    elif m["method"] == "turn/steer" and params["input"][0]["text"] in ("Blue", "Finish queue test"):
        assert params["expectedTurnId"] == "round"
        emit(id=m["id"], result=dict(turnId="round"))
        finish("本轮收到 " + params["input"][0]["text"])
    elif m["method"] == "turn/start":
        if project == "p":
            record_thread(branch_title or params["input"][0]["text"])
        emit(id=m["id"], result=dict(turn=dict(id="round")))
        event("turn/started", turn=dict(id="round"))
        if ephemeral and "proposals" in params.get("outputSchema",{}).get("properties",{}):
            assert "sandboxPolicy" not in params
            prompt = params["input"][0]["text"]
            category, titles = "功能", ["样例分组", "样例排序"]
            if "现有界面的关键任务路径" in prompt:
                assert "复现步骤" in prompt and "交互回归测试" not in prompt
                category, titles = "缺陷", ["样例保留输入", "样例防误触"]
            elif "架构合理性" in prompt:
                category, titles = "技术债", ["样例解耦", "样例分层"]
            elif "只提新功能" in prompt:
                titles = ["样例提醒", "样例搜索"]
            finish(json.dumps({"proposals": [
                dict(title=t, category=category, problem="清单过长", evidence="Example.swift",
                     value="节省时间", effort="小", dependencies="无", criteria="列表可见")
                for t in titles]}))
        elif ephemeral and "screens" in params.get("outputSchema",{}).get("properties",{}):
            prompt = params["input"][0]["text"]
            if "样例保留输入" in prompt:
                assert "优化前后的操作步骤" in prompt and "连续画面" in prompt and "Git 提交" not in prompt
                finish(json.dumps(dict(
                    scenario="保存表单", scope="输入框", excluded="离线存储", interaction="重试",
                    edgeCases="断网", implementation="保留草稿", criteria="重试时无需重新输入",
                    requires=[], screens=[
                        dict(title="提交失败", body="输入内容仍在", action="重试保存"),
                        dict(title="已保存", body="保留的内容已提交", action="返回")])))
                continue
            if "样例解耦" in prompt:
                assert "接口及数据兼容性" in prompt and "Git 提交" not in prompt
            elif "样例提醒" in prompt:
                assert "最小可用范围" in prompt and "Git 提交" not in prompt
            finish(json.dumps(dict(scenario="查找文件",scope="清单",excluded="导出",interaction="选择",edgeCases="空",implementation="本地排序",criteria="排序符合预期",requires=[],screens=[dict(title="预览",body="清单一",action="下一屏"),dict(title="预览二",body="清单二",action="返回")])) )
        elif ephemeral:
            time.sleep(5)
            finish('{"title":"Phone title"}')
        elif params["input"][0].get("text") in ("Pin desktop project", "Unpin desktop project"):
            pinned = params["input"][0]["text"] == "Pin desktop project"
            with sqlite3.connect(fixture_home() / ".codex-global-state.sqlite") as db:
                db.execute("DELETE FROM settings WHERE scope='global' AND key='pinned-project-ids'")
                if pinned:
                    db.execute("""INSERT INTO settings VALUES('global','pinned-project-ids','["p"]')""")
            finish("已在桌面置顶" if pinned else "已在桌面取消置顶")
        elif params["input"][0].get("text") == "https://example.invalid/a%20b?q=1&v=2#top Notebook template edited":
            assert Path.cwd() == fixture_home().parent / "second" / "extra1"
            assert len(params["input"]) == 1
            finish()
        elif (params["input"][0].get("text", "").startswith(("Notebook share\n", "Notebook template\n"))
              or (params["input"][0].get("text", "").startswith("请查看附件。\n")
                  and len(params["input"]) == 2 and Path.cwd() == fixture_home().parent / "second")):
            notebook = fixture_home().parent / "second"
            text, photo = params["input"]
            expected = notebook / "extra1" if text["text"].startswith("Notebook template\n") else notebook
            assert Path.cwd() == expected
            assert photo["type"] == "localImage"
            image = Path(photo["path"])
            assert image.parents[2] == notebook / "attachments" and image.is_file()
            note = image.parents[1] / "1" / "说明.txt"
            assert str(note) in text["text"] and note.read_bytes() == b"Local test"
            finish("Default received both files" if text["text"].startswith("请查看附件。")
                   else "Notebook received both files")
        elif params["input"][0].get("text") in ("Retry setup", "Branch setup"):
            phase = "busy-fork" if params["input"][0]["text"] == "Branch setup" else "busy"
            (fixture_home() / f"writer-{thread}").write_text(phase)
            finish("等待下一条消息")
        elif params["input"][0].get("text") == "Keep context":
            assert branch_title
            finish("分支收到原消息")
        elif params["input"][0].get("text") == "Retry original":
            finish("已收到原消息")
        elif params["input"][0].get("text") == "Interactive example":
            emit(id="letter-request", method="item/tool/requestUserInput", params=dict(
                threadId=thread, turnId="round", itemId="ask", questions=[
                    dict(id="letter", header="字母", question="请选择一个字母。",
                         options=[dict(label=c, description="") for c in "ABC"]),
                    dict(id="note", header="附言", question="还想说什么？", options=None)]))
        elif params["input"][0].get("text") == "Streaming question":
            event("item/agentMessage/delta", itemId="progress", delta="正在检查")
            emit(id="stream-request", method="item/tool/requestUserInput", params=dict(
                threadId=thread, turnId="round", itemId="ask", questions=[
                    dict(id="note", question="请补充说明。" + "下面是待核对的内容。" * 16, options=None)]))
            threading.Thread(target=stream_progress, daemon=True).start()
        elif params["input"][0].get("text") == "Diagram example":
            home = fixture_home().parent
            assert Path.cwd() == home.with_name(home.name + "-output")
            path = Path.cwd() / "示意 图#1%.html"
            path.write_bytes(Path(__file__).with_name("fixture-visualization.html").read_bytes())
            marker = "\ue200visualize\ue202" + json.dumps({"path": str(path)}, ensure_ascii=False) + "\ue201"
            finish("## 模型关系图\n\n请切换视图查看。\n\n" + marker + "\n\n### 统计口径")
        elif params["input"][0].get("text") == "Browser example":
            event("item/agentMessage/delta", itemId="browser", delta='::browser-complete{title="Detected')
            threading.Timer(3, lambda: event("item/agentMessage/delta", itemId="browser",
                                             delta=' workspace startup failure"}')).start()
            threading.Timer(6, finish).start()
        elif params["input"][0].get("text") == "File batch":
            def change(key, *paths):
                event("item/completed", item=dict(id=key, type="fileChange",
                                                   changes=[dict(path=p) for p in paths]))

            change("files-a", "src/Chat.swift", "src/Chat.swift")
            change("files-b", "tests/Chat.swift", "src/Chat.swift")
            threading.Timer(6, change, args=("files-c", "docs/使用 说明.md", "tests/Chat.swift")).start()
            threading.Timer(13, finish).start()
        elif params["input"][0].get("text") == "Tool batch":
            for i in range(2):
                event("item/completed", item=dict(id=f"search-{i}", type="mcpToolCall",
                                                  server="codex_apps", tool="search_service.web_run"))
            event("item/completed", item=dict(id="cmd", type="commandExecution", command="pwd"))
            event("item/completed", item=dict(id="lookup", type="dynamicToolCall", tool="lookup"))
            event("item/completed", item=dict(id="web", type="webSearch", query="offline example"))
            finish()
        elif params["input"][0].get("text") == "Async example":
            event("item/completed", turnId="round", item=dict(
                id="colors", type="agentMessage", text="喜欢哪种颜色？", delivery="async",
                questions=[dict(title="喜欢哪种颜色？", options=["Red", "Blue"])]))
            event("item/agentMessage/delta", itemId="progress", delta="正在准备示例")
        elif params["input"][0].get("text") == "Letter example":
            finish("请选择一个字母，我会告诉你它的下一个字母。\n- A\n- B\n- C")
        elif params["input"][0].get("text") == "B":
            finish("下一轮收到 B")
        elif params["input"][0].get("text", "").startswith("Review [https://example.invalid/"):
            url = "https://example.invalid/models/Example-3.3-flash"
            assert params["input"][0]["text"] == f"Review [{url}]({url})\nSee [details](https://example.invalid/docs)"
            finish("收到原始 Markdown")
        elif params["input"][0].get("text") == "Markdown example":
            report = """## 四、当前版本需要哪些改造

- 先检查**必要功能**
- [查看说明](https://example.com)

### P0 — 首次提审前完成

| 改造 | 建议 |
|---|---|
| 产品更名 | 使用独立品牌 |
| 英文本地化 | 增加英文支持，同时保留简体中文界面 |
| 隐私清单 | 补充 `PrivacyInfo.xcprivacy` |
| 审核环境 | 提供独立的测试主机和配对码 |"""
            event("item/agentMessage/delta", itemId="end", delta=report)
            extra = """

```md
## 保留代码标记
```

| 第一列 | 第二列 | 第三列 | 第四列 | 第五列 |
|---|---|---|---|---|
| 原文 | | 中间 | | 最后一格 |"""
            threading.Timer(6, lambda: finish(report + extra)).start()
        elif params["input"][0].get("text") in ("Queue reminder one", "Queue reminder two"):
            event("item/agentMessage/delta", itemId="intro", delta="Streaming")
            threading.Timer(13 if params["input"][0]["text"].endswith("one") else 22, finish).start()
        elif params["input"][0].get("text") == "Silent example":
            root = fixture_home().parent
            output = root.with_name(root.name + "-output")
            assert Path.cwd() == output / "project"
            Path("silent.png").write_bytes((output / "参考图.PNG").read_bytes())
            Path("silent.pdf").write_bytes((output / "output/pdf/课程-中文译本.pdf").read_bytes())
            Path("silent.txt").write_text("Explicit download only")
            event("item/agentMessage/delta", itemId="intro", delta="Streaming")
            answer = "Silent result\n\n![插图](silent.png)\n\n[静默报告](silent.pdf) · [普通文件](silent.txt)"
            threading.Timer(12, finish, args=(answer,)).start()
        elif params["input"][0].get("text") == "Long transcript":
            report = "\n\n".join(f"**记录 {i}** 本地测试会话，验证长回复中的文字和排版。" for i in range(80))
            event("item/agentMessage/delta", itemId="intro", delta=report)
            event("item/agentMessage/delta", itemId="live", delta="正在生成报告")
            threading.Timer(4, lambda: event("item/agentMessage/delta", itemId="live",
                                            delta="\n\n" + report)).start()
            threading.Timer(9, lambda: finish(report + "\n\n[报告](报告.txt)\n\n本轮回复结束")).start()
        else:
            event("item/agentMessage/delta", itemId="intro", delta="Streaming")
            if params["input"][0].get("text") == "Hello":
                threading.Timer(6, lambda: event("item/agentMessage/delta", itemId="intro",
                                                 delta=" 续传")).start()
                # testQueueAndHistory ends the turn after checking the live queue.
                continue
            if params["input"][0].get("text") == "Command batch":
                first = dict(type="commandExecution", command="printf first", id="cmd1")
                second = dict(type="commandExecution", command="printf second", id="cmd2")
                event("item/started", item=dict(first, status="inProgress"))
                event("item/completed", item=dict(first, status="completed", aggregatedOutput="first output"))
                event("item/started", item=dict(second, status="inProgress"))
                threading.Timer(14, lambda: event("item/completed", item=dict(
                    second, status="completed", aggregatedOutput="second output"))).start()
            threading.Timer(8 if project else 34, finish).start()
    elif m["method"] == "thread/name/set":
        if project == "p":
            branch_title = params["name"]
        with sqlite3.connect(fixture_home() / "state_5.sqlite") as db:
            db.execute("UPDATE threads SET name=? WHERE id=?", (params["name"], params["threadId"]))
        emit(id=m["id"], result={})
    else:
        emit(id=m["id"], result={})
