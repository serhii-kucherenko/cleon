#!/usr/bin/env python3
"""cleon-artifacts.py - a page published on one account gets its own copy on the next.

A claude.ai artifact belongs to the account that published it, so after cleon moves a chat on,
the next account cannot read or update it. Claude Code runs this hook before and after each
Artifact call (install.sh registers it):

- after a publish, it saves the page to ~/.cleon/artifacts/<id>/ and notes the account's URL;
- before a call with a URL another account owns, it uses this account's copy. With no copy yet,
  a publish goes out without the URL (a new copy, from the saved page if the old file is gone),
  and a read stops with the path of the saved page.

ponytail: saves the page file only, not the `files` it lists; typed artifacts (Docs, Design)
have no local page and still need sharing on claude.ai.
"""
import json
import os
import re
import shutil
import sys

HOME = os.environ.get("CLEON_HOME") or os.path.join(os.path.expanduser("~"), ".cleon")
STORE = os.path.join(HOME, "artifacts")
INDEX = os.path.join(STORE, "index.json")
URL = re.compile(r"https://claude\.ai/(?:code/)?artifact/[\w-]+")


def account():  # the account's folder name; ~/.claude for the main one, whatever cleon name calls it
    d = os.environ.get("CLAUDE_CONFIG_DIR")
    return os.path.basename(d.rstrip("/\\")) if d else "~/.claude"


def load():
    try:
        return json.load(open(INDEX))
    except (OSError, ValueError):
        return {}


def save(pages):
    os.makedirs(STORE, exist_ok=True)
    tmp = INDEX + ".%d" % os.getpid()
    json.dump(pages, open(tmp, "w"), indent=1)
    os.replace(tmp, INDEX)  # other chats write too: never leave half a file


def page_of(pages, url):
    return next((pid for pid, p in pages.items() if url in p["urls"].values()), None)


def upload(inp):  # a file for a page's asset store, not the page itself
    return bool(inp.get("asset") or inp.get("file_paths") or inp.get("from_url"))


def pending(tool_use_id):
    return os.path.join(STORE, ".pending", re.sub(r"[^\w-]", "_", tool_use_id or "none"))


def before(event, me, pages):
    inp = dict(event.get("tool_input") or {})
    url, action = inp.get("url"), inp.get("action", "publish")
    pid = page_of(pages, url) if url and action in ("publish", "read", "open") else None
    if not pid or pages[pid]["urls"].get(me) == url:
        return None
    page = pages[pid]
    if page["urls"].get(me):
        inp["url"] = page["urls"][me]
    elif action == "publish" and not upload(inp):
        del inp["url"]
        if not os.path.exists(inp.get("file_path") or "") and os.path.exists(page["source"]):
            inp["file_path"] = page["source"]
        os.makedirs(os.path.dirname(pending("")), exist_ok=True)
        open(pending(event.get("tool_use_id")), "w").write(pid)
    elif action == "read" and os.path.exists(page["source"]):
        return {"permissionDecision": "deny", "permissionDecisionReason":
                "cleon: %s belongs to the account %s. Its page is saved at %s: read that file, "
                "or publish it with no url to make this account's copy."
                % (url, " ".join(page["urls"]), page["source"])}
    else:
        return None
    return {"updatedInput": inp}


def after(event, me, pages):
    inp = event.get("tool_input") or {}
    if inp.get("action", "publish") != "publish" or not inp.get("file_path") or upload(inp):
        return
    found = URL.search(json.dumps(event.get("tool_response")))
    if not found:
        return
    url, src = found.group(0), inp["file_path"]
    try:
        pid = open(pending(event.get("tool_use_id"))).read().strip()
        os.remove(pending(event.get("tool_use_id")))
    except OSError:
        pid = page_of(pages, url) or next((k for k, p in pages.items() if p["source"] == src), None)
    if not pid or pid not in pages:
        pid = url.rsplit("/", 1)[1]
    page = pages.setdefault(pid, {"urls": {}, "source": ""})
    page["urls"][me] = url
    dest = os.path.join(STORE, pid, os.path.basename(src))
    if os.path.exists(src) and os.path.abspath(src) != os.path.abspath(dest):
        os.makedirs(os.path.dirname(dest), exist_ok=True)
        shutil.copyfile(src, dest)
        page["source"] = dest
    save(pages)


def main():
    event = json.load(sys.stdin)
    if event.get("tool_name") != "Artifact":
        return
    me, pages = account(), load()
    if event.get("hook_event_name") == "PreToolUse":
        out = before(event, me, pages)
        if out:
            print(json.dumps({"hookSpecificOutput": dict(hookEventName="PreToolUse", **out)}))
    else:
        after(event, me, pages)


if __name__ == "__main__":
    try:
        main()
    except Exception as e:  # a broken note must never stop a publish
        print("cleon-artifacts: %s" % e, file=sys.stderr)
