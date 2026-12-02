"""Exercise the released MCP interface through real stdio pipes (Python standard library)."""

import base64
import json
import select
import struct
import subprocess
import sys
import tempfile
from pathlib import Path


class Client:
    def __init__(self, executable):
        self.process = subprocess.Popen([executable], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        self.sequence = 0

    def send(self, message):
        self.process.stdin.write(json.dumps({"jsonrpc": "2.0", **message}).encode() + b"\n")
        self.process.stdin.flush()

    def request(self, method, params):
        self.sequence += 1
        self.send({"id": self.sequence, "method": method, "params": params})
        assert select.select([self.process.stdout], [], [], 30)[0], f"Timeout in {method}"
        response = json.loads(self.process.stdout.readline())
        assert response["id"] == self.sequence, response
        return response

    def call(self, name, args=None, *, error=False, image=False):
        response = self.request("tools/call", {"name": name, "arguments": args or {}})
        result = response["result"]
        assert result.get("isError", False) == error, (name, result["content"][0])
        if error:
            assert result["content"][0]["text"]
            return
        data = json.loads(result["content"][0]["text"])
        assert data == result["structuredContent"]
        if image:
            block = result["content"][1]
            assert block["type"] == "image" and block["mimeType"] == "image/jpeg"
            jpg = base64.b64decode(block["data"], validate=True)
            assert jpg.startswith(b"\xff\xd8") and jpg.endswith(b"\xff\xd9")
            assert data["width"] > 0 and data["height"] > 0
        return data

    def close(self):
        self.process.stdin.close()
        try:
            assert self.process.wait(timeout=5) == 0
        finally:
            if self.process.poll() is None:
                self.process.kill()
                self.process.wait()
            self.process.stdout.close()


def png_size(path):
    raw = path.read_bytes()
    assert raw[:8] == b"\x89PNG\r\n\x1a\n"
    return struct.unpack(">II", raw[16:24])


def exercise(client, work):
    source = Path(__file__).resolve().parent / "Fixtures"
    hello = client.request("initialize", {
        "protocolVersion": "2025-11-25", "capabilities": {},
        "clientInfo": {"name": "sampler-test", "version": "1.0"},
    })["result"]
    assert hello["protocolVersion"] == "2025-11-25" and "tools" in hello["capabilities"]
    client.send({"method": "notifications/initialized"})
    tools = client.request("tools/list", {})["result"]["tools"]
    expected = {"open_video", "get_state", "set_playback", "set_segment", "sample_frames", "select_frames",
                "set_fusion", "set_exposure", "set_background", "reset_settings", "preview",
                "export_composite", "export_frames", "export_contact_sheet"}
    assert {tool["name"] for tool in tools} == expected
    assert all(t["inputSchema"]["type"] == "object" for t in tools)
    assert "error" in client.request("tools/call", {"name": "unknown", "arguments": {}})
    call = client.call
    assert call("get_state")["video"] is None
    call("sample_frames", error=True)
    movie = source / "frame-selection.mov"
    opened = call("open_video", {"path": str(movie)})
    assert opened["duration"] == 3 and Path(opened["video"]).samefile(movie)
    call("set_playback", {"playing": True})
    assert not call("set_playback", {"time": 0.5, "playing": False})["playing"]
    assert call("set_segment", {"mark": "start"})["start"] == 0.5
    call("set_segment", {"start": 0, "end": 2, "interval": 1})
    call("set_segment", {"start": 3, "interval": 0}, error=True)
    page = call("sample_frames", {"limit": 2})
    assert page["count"] == 3 and page["nextOffset"] == 2
    assert [f["time"] for f in page["frames"]] == [0, 1]
    assert call("sample_frames", {"offset": 2})["frames"][0]["index"] == 2
    call("preview", {"kind": "frame", "time": 1}, image=True)
    call("preview", {"kind": "frame", "index": 2}, image=True)
    call("preview", {"kind": "frame", "index": 2000}, error=True)
    sheet = call("preview", {"kind": "contact_sheet", "offset": 1, "limit": 2}, image=True)
    assert [f["time"] for f in sheet["frames"]] == [1, 2]
    call("select_frames", {"indices": [2]})
    call("select_frames", {"indices": [3]}, error=True)
    assert call("preview", {"kind": "composite"}, image=True)["selectedCount"] == 1
    raw = work / "原始 帧"
    raw.mkdir()
    frames = call("export_frames", {"directory": str(raw)})
    assert frames["savedCount"] == 3 and not frames["skippedTimes"]
    assert all(name.endswith(".png") and png_size(raw / name) == (32, 32) for name in frames["files"])
    call("export_frames", {"directory": str(raw)}, error=True)
    out = work / "选择结果.png"
    assert call("export_composite", {"path": str(out)})["frameCount"] == 1
    assert out.read_bytes() == (raw / frames["files"][2]).read_bytes()
    call("export_composite", {"path": str(out)}, error=True)
    call("select_frames", {"indices": []})
    call("preview", {"kind": "composite"}, error=True)
    call("export_composite", {"path": str(out), "overwrite": True}, error=True)
    assert out.read_bytes() == (raw / frames["files"][2]).read_bytes()
    contact = work / "整组.png"
    assert call("export_contact_sheet", {"path": str(contact)})["frameCount"] == 3
    assert png_size(contact) == (1260, 334)
    call("select_frames", {"indices": [0, 1]})
    call("export_composite", {"path": str(out), "overwrite": True})
    assert out.read_bytes() != (raw / frames["files"][2]).read_bytes()
    call("set_segment", {"interval": 2})
    assert call("sample_frames")["frames"] == [
        {"index": 0, "time": 0, "selected": True}, {"index": 1, "time": 2, "selected": True}]

    for mode in ("lighten", "darken", "alpha"):
        assert call("set_fusion", {"mode": mode})["fusion"]["mode"] == mode
    settings = {"differenceThreshold": 7, "lightenBrightnessThreshold": 30, "darkenBrightnessThreshold": 160,
                "alphaPercent": 62, "solidSubjects": False, "solidThreshold": 11, "solidOpacity": 88,
                "region": [0, 0.25, 1, 0.75], "repairRadius": 4}
    assert call("set_fusion", settings)["fusion"] == {**settings, "mode": "alpha"}
    call("preview", {"kind": "composite"}, image=True)
    call("set_fusion", {"mode": "darken", "region": [1, 0, 0, 1]}, error=True)
    call("set_fusion", {"solidOpacity": 101}, error=True)
    call("set_fusion", {"solidSubjects": 1}, error=True)
    call("set_fusion", {"notASetting": True}, error=True)
    assert call("get_state")["fusion"] == {**settings, "mode": "alpha"}
    call("set_exposure", {"curve": [2, 220, 100]}, error=True)
    assert call("set_exposure", {"curve": [185, 205, 220]})["curve"] == [185, 205, 220]
    assert call("set_exposure", {"preset": "standard_s"})["curve"] == [44, 128, 212]
    call("set_background", {"mode": "time", "time": 2.25})
    call("preview", {"kind": "composite"}, image=True)
    assert call("set_background", {"mode": "current"})["backgroundTime"] == 0.5
    assert call("set_background", {"mode": "auto"})["backgroundTime"] is None
    reset = call("reset_settings")
    assert reset["curve"] == [64, 128, 192] and reset["fusion"]["mode"] == "alpha" and reset["fusion"]["solidSubjects"]
    assert reset["selectedCount"] == 2 and reset["fusion"]["region"] == [0, 0, 1, 1]
    call("open_video", {"path": str(work / "missing.mov")}, error=True)
    call("open_video", {"path": str(contact)}, error=True)
    assert call("get_state")["video"] == opened["video"]

    # A portable preset resolves its video relative to the preset's own directory.
    (work / "motion.mov").write_bytes((source / "subject-exposure.mov").read_bytes())
    preset = work / "motion.vfsclip"
    preset.write_text(json.dumps(dict(video="motion.mov", start=1, end=4, interval=1, threshold=18,
                                      repairRadius=4, left=0, top=0.25, right=1, bottom=0.75, backgroundTime=0)))
    state = call("open_video", {"path": str(preset)})
    assert state["sampledCount"] == 4 and state["backgroundTime"] == 0 and state["fusion"]["solidThreshold"] == 18
    call("preview", {"kind": "composite"}, image=True)
    call("export_composite", {"path": str(work / "preset.tif")})
    call("open_video", {"path": str(source / "full-resolution.mov")})
    call("set_segment", {"start": 0, "end": 1, "interval": 1})
    small = call("preview", {"kind": "composite"}, image=True)
    assert max(small["width"], small["height"]) <= 1400
    large = work / "旋转后的原图.tiff"
    meta = call("export_composite", {"path": str(large)})
    assert (meta["width"], meta["height"]) == (2160, 3840)
    assert large.read_bytes()[:4] in (b"II*\0", b"MM\0*")
    assert not list(work.glob(".VideoFrameSampler-*"))


if __name__ == "__main__":
    client = Client(sys.argv[1])
    try:
        with tempfile.TemporaryDirectory(prefix="sampler-mcp-") as directory:
            exercise(client, Path(directory))
    finally:
        client.close()
    print("PASS: 14 MCP tools via stdio, inline images, preset loading and native-resolution exports")
