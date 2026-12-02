# Video Frame Sampler

[简体中文](README.md) · **English**

Video Frame Sampler is a native macOS app for showing several moments of motion in one still image. It was built for drone flight footage. Pick a segment from a fixed-camera recording, sample it at regular intervals, and choose which positions and poses to keep. You can do this in the desktop app or give the same job to an AI assistant through the bundled Model Context Protocol (MCP) server.

| Source frame at 1 second | Solid-subject composite at 1 and 3 seconds |
| --- | --- |
| <img src="docs/images/sample-frame.png" width="288" alt="One light square on a gray background"> | <img src="docs/images/sample-composite.png" width="288" alt="The square appears at two positions against the same background"> |

Both images are exports from the five-second test clip included in the repository. To reproduce them, sample seconds 1 through 4 at one-second intervals, select the frames at 1 and 3 seconds, enable solid subjects in Alpha mode, and use the empty frame at 0 seconds as the background. [Example video](Tests/Fixtures/subject-exposure.mov)

## Build and launch

The app and MCP server target macOS 14 or later. To build them, install Xcode or Command Line Tools with Swift. The build has been tested with Swift 6.4. The first build downloads the dependencies pinned in `Package.resolved`.

```bash
git clone https://github.com/eiagt-lab/VideoFrameSamplerMac.git
cd VideoFrameSamplerMac
./build_app.sh
open VideoFrameSampler.app
```

The resulting app bundle contains the desktop application, the MCP executable, and third-party license notices. If you plan to keep the app in `/Applications`, move it there before connecting an AI client.

## Sample a video

The desktop interface is in Simplified Chinese. The labels below match the controls on screen.

1. Click **导入视频** (Import video). Scrub the timeline to the start and end of the motion. Use **设为当前** (Set to current time) beside each boundary.
2. Enter the **抽帧间隔** (sampling interval) in seconds, such as `0.5`. Choose a blend mode and click **生成预览** (Generate preview).
3. Use the checkboxes on the timestamped thumbnails to select the poses to keep. Click **生成预览** again to see the composite. Adjusting the settings or selection also takes effect on the next export.
4. Choose an output from the toolbar.

| Output | What it saves |
| --- | --- |
| **导出融合图** (Export composite) | The selected frames combined at the source video's display resolution and orientation. The default is uncompressed TIFF. The adjacent menu also offers lossless PNG. |
| **导出抽帧** (Export frames) | Full-resolution PNGs of the entire sampled segment with the original exposure. |
| **导出拼图** (Export contact sheet) | All sampled thumbnails arranged in a single PNG with timestamps. |

The app remembers the selection within a sampling batch. Opening another video or resampling with a different segment or interval starts a new batch with all frames selected. Frame and composite previews fit within a 1400-pixel long edge. The exporter decodes the selected frames again at source resolution. Multi-frame blends use 8-bit SDR color. With a single frame and a linear exposure curve, the exporter saves the decoded frame directly.

## Blend modes and subject detail

| Mode | When to use it |
| --- | --- |
| **亮部保留** (Lighten) | Keep brighter details, such as a light aircraft against a dark backdrop. |
| **暗部保留** (Darken) | Keep darker details, such as a dark subject against a bright background. |
| **透明叠加** (Alpha) | Enable **实心主体** (Solid subjects) to retain the body at each position. Turn it off for translucent overlays with adjustable blend strength. |

The earliest selected frame supplies the base image. Lighten, Darken, and ordinary Alpha support a color-change threshold. Lighten and Darken each retain their own brightness cutoff. For solid subjects, use **范围与轮廓…** (Region and outline) to draw the area where motion occurs. The subject threshold filters background movement, outline repair fills small holes, and 100% opacity preserves source colors inside a detected subject.

The **编辑 S 曲线…** (Edit S curve) control adjusts shadows, midtones, and highlights on moving subjects. The app estimates the background from several frames in the segment. If the subject hovers in one spot, scrub to an empty frame and choose **用当前画面作背景** (Use current frame as background). That frame can be outside the segment. Camera shake or changes in lighting can cause parts of the background to appear in the motion mask.

Open a `.vfsclip` file to load its source video and restore the segment, sampling interval, subject region, and detection settings. A preset can refer to its video by a relative path.

## Use with an AI assistant

The local MCP server exposes 14 tools over standard input and output. Each client has its own editing session. Video decoding and compositing run on the Mac, and image previews are returned to the connected client.

The **AI 接入** menu can copy a Codex registration command or a JSON configuration with the installed app's path. To register the app built in the current directory, run the following command and start a new Codex session.

```bash
codex mcp add video-frame-sampler -- "$PWD/VideoFrameSampler.app/Contents/Helpers/video-frame-sampler-mcp"
```

For a client that uses a JSON configuration, merge this entry into its `mcpServers` object. This example assumes the app is in `/Applications`.

```json
{
  "mcpServers": {
    "video-frame-sampler": {
      "command": "/Applications/VideoFrameSampler.app/Contents/Helpers/video-frame-sampler-mcp"
    }
  }
}
```

> Open this video and sample seconds 1 through 4 at one-second intervals. Show me the contact sheet, then combine the subjects at 1 and 3 seconds and export a full-resolution PNG.

| Task | MCP tools |
| --- | --- |
| Open a video or preset, inspect the session, and control playback | `open_video`, `get_state`, `set_playback` |
| Set the time range, sample frames, and choose poses | `set_segment`, `sample_frames`, `select_frames` |
| Adjust the blend, exposure curve, and background | `set_fusion`, `set_exposure`, `set_background`, `reset_settings` |
| View a frame, a contact sheet, or a composite inline | `preview` |
| Save images | `export_composite`, `export_frames`, `export_contact_sheet` |

Use absolute local file paths and zero-based sample indices in tool calls. The client can request argument schemas with `tools/list`. [MCP configuration and worked example (Chinese)](docs/MCP.md)

## Run the tests

From the repository root on macOS, with Swift and Python 3 installed, run the test suite.

```bash
./test.sh
```

The tests cover compositing, subject masks and exposure curves, preset loading, frame selection, and original-resolution PNG and TIFF export. The MCP tests use the Python standard library to call all 14 tools over real stdio pipes, inspect inline images, and check exported files.
