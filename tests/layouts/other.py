#!/usr/bin/env python3
"""A niri or a Hyprland that only knows about the layouts of the keyboard."""
import asyncio
import json
import os
import sys

kind, run = sys.argv[1], os.environ["XDG_RUNTIME_DIR"]
now, writers = 0, []
NAMES = ["English (US)", "Spanish (Latin American)"]


def log(text):
    with open(f"{run}/other.log", "a") as f:
        f.write(text + "\n")


def go(to):
    global now
    now = (now + (1 if to == "next" else -1)) % 2 if to in ("next", "prev") else int(to)


async def niri(reader, writer):
    while line := await reader.readline():
        ask = json.loads(line)
        say = lambda v: writer.write((json.dumps(v) + "\n").encode())
        if ask == "EventStream":
            say({"Ok": "Handled"})
            say({"KeyboardLayoutsChanged": {"keyboard_layouts": {"names": NAMES, "current_idx": now}}})
            writers.append(writer)
        elif ask == "KeyboardLayouts":
            say({"Ok": {"KeyboardLayouts": {"names": NAMES, "current_idx": now}}})
        elif isinstance(ask, dict) and "SwitchLayout" in ask["Action"]:
            to = ask["Action"]["SwitchLayout"]["layout"]
            go(to.lower() if isinstance(to, str) else to["Index"])
            say({"Ok": "Handled"})
            for w in writers:
                w.write((json.dumps({"KeyboardLayoutSwitched": {"idx": now}}) + "\n").encode())
        elif isinstance(ask, dict) and "Output" in ask:
            log(json.dumps(ask))
            say({"Ok": "Handled"})
        else:
            log(json.dumps(ask))
            say({"Err": "no such thing"})


async def hypr(reader, writer):
    ask = (await reader.read(4096)).decode()
    if "switchxkblayout" in ask:
        log(ask)
        go(ask.split()[-1])
        for w in writers:
            w.write(f"activelayout>>main,{NAMES[now]}\n".encode())
    if ask == "j/devices":
        keys = {"layout": "us,latam", "variant": ",", "active_keymap": NAMES[now]}
        writer.write(json.dumps({"mice": [], "keyboards": [{**keys, "name": "power-button", "active_keymap": NAMES[0], "main": False}, {**keys, "name": "main", "main": True}]}).encode())
    elif ask.startswith("j/"):
        writer.write(b"[]" if "monitors" in ask or "workspaces" in ask else b"{}")
    writer.write(b"" if ask.startswith("j/") else b"ok")
    writer.close()


async def events(reader, writer):
    writers.append(writer)
    await reader.read()


async def main():
    if kind == "niri":
        await asyncio.start_unix_server(niri, f"{run}/niri.sock")
    else:
        os.makedirs(f"{run}/hypr/fake")
        await asyncio.start_unix_server(events, f"{run}/hypr/fake/.socket2.sock")
        await asyncio.start_unix_server(hypr, f"{run}/hypr/fake/.socket.sock")
    log("ready")
    await asyncio.Event().wait()


asyncio.run(main())
