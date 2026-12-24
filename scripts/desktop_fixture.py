"""Create a synthetic sidebar and a completed thread for XCUITest only."""
import os
from pathlib import Path
import sqlite3

home = Path(os.environ["MOBILE_HOME"]) / "desktop"
home.mkdir(mode=0o700)
with sqlite3.connect(home / "state_5.sqlite") as db:
    db.executescript("""
      CREATE TABLE projects(id,name,position);
      CREATE TABLE project_roots(project_id,path,position);
      CREATE TABLE threads(id,cwd,project_id,name,title,preview,recency_at_ms,updated_at_ms,updated_at,is_pinned,source,originator,thread_source,archived,attached_thread_parent_id);
      INSERT INTO projects VALUES('p','Desktop example',0);
    """)
    db.execute("INSERT INTO project_roots VALUES('p',?,0)", (str(home),))
    db.execute("""INSERT INTO threads VALUES('desktop-test',?,'p','Desktop conversation','','',1700000000000,0,0,0,'vscode','Codex Desktop','user',0,NULL)""", (str(home),))
with sqlite3.connect(home / ".codex-global-state.sqlite") as db:
    db.execute("CREATE TABLE settings(scope,key,value)")
with sqlite3.connect(home / "thread_history_1.sqlite") as db:
    db.executescript("""
      CREATE TABLE thread_history_projection_state(thread_id,items_revision,next_rollout_ordinal,next_rollout_byte_offset);
      CREATE TABLE thread_turns(thread_id,turn_id,rollout_ordinal,started_at,status,first_user_item_id,final_agent_item_id);
      CREATE TABLE thread_items(thread_id,turn_id,item_id,rollout_ordinal,item_type,item_json);
      INSERT INTO thread_history_projection_state VALUES('desktop-test','v1',2,200);
      INSERT INTO thread_turns VALUES('desktop-test','t1',1,1700000000,'completed','u','a');
      INSERT INTO thread_items VALUES
        ('desktop-test','t1','u',1,'userMessage','{"content":[{"type":"text","text":"Earlier question"}]}'),
        ('desktop-test','t1','c',2,'agentMessage','{"text":"Earlier progress","phase":"commentary"}'),
        ('desktop-test','t1','a',3,'agentMessage','{"text":"Earlier answer","phase":"final_answer"}');
    """)
