# agent_host/computer_use/translate.py
from agent_host.computer_use.coordinates import denormalize


def translate_call(name: str, args: dict, width_pt: int, height_pt: int) -> dict | None:
    a = args or {}

    def pt(kx="x", ky="y"):
        return denormalize(int(a.get(kx, 0)), int(a.get(ky, 0)), width_pt, height_pt)

    if name == "click_at":
        x, y = pt()
        return {"type": "click", "x": x, "y": y, "button": a.get("button", "left"), "count": int(a.get("count", 1))}
    if name == "double_click_at":
        x, y = pt()
        return {"type": "click", "x": x, "y": y, "button": "left", "count": 2}
    if name == "type_text_at":
        x, y = pt()
        return {"type": "type_text", "x": x, "y": y, "text": a.get("text", ""), "press_enter": bool(a.get("press_enter", False))}
    if name == "scroll":
        x, y = pt()
        return {"type": "scroll", "x": x, "y": y, "dx": int(a.get("dx", 0)), "dy": int(a.get("dy", 0))}
    if name == "drag_and_drop":
        fx, fy = denormalize(int(a.get("from_x", 0)), int(a.get("from_y", 0)), width_pt, height_pt)
        tx, ty = denormalize(int(a.get("to_x", 0)), int(a.get("to_y", 0)), width_pt, height_pt)
        return {"type": "drag", "from_x": fx, "from_y": fy, "to_x": tx, "to_y": ty}
    if name == "key_combination":
        return {"type": "key", "keys": a.get("keys", [])}
    if name == "open_web_browser":
        return {"type": "open_app", "name": "Safari"}
    if name in ("open_app", "run_shell", "keyboard_shortcut", "wait"):
        d = {"type": name, **a}
        if name == "keyboard_shortcut":
            d = {"type": "key", "keys": a.get("keys", [])}
        return d
    return None
