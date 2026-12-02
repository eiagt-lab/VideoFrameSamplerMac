# 通过 AI 操作 Video Frame Sampler

Video Frame Sampler 1.6 把视频选段、抽帧、融合、曝光和导出开放为 14 个 MCP 工具。AI 客户端通过 stdio 启动应用包里的原生 Swift 程序。服务与桌面版共用抽帧和融合代码，运行时只需要 macOS 14 或以上。

## 连接客户端

先把 `VideoFrameSampler.app` 放在准备长期使用的位置。打开它，点 macOS 菜单栏的「AI 接入」。

- 连接 **Codex** 时，选择「复制 Codex 接入命令」，在终端执行一次。打开新的 Codex 会话后即可使用。在源码目录使用刚构建的应用时，也可以执行下面的命令。
- 连接**使用 JSON 配置的本地 MCP 客户端**时，选择「复制 MCP 客户端配置（JSON）」，将其中的 `video-frame-sampler` 条目合并到客户端已有的 `mcpServers` 配置中，重新连接。应用移动后，重新复制配置即可更新路径。

```bash
codex mcp add video-frame-sampler -- "$PWD/VideoFrameSampler.app/Contents/Helpers/video-frame-sampler-mcp"
```

安装在 `/Applications` 下时，JSON 配置示例如下。

```json
{
  "mcpServers": {
    "video-frame-sampler": {
      "command": "/Applications/VideoFrameSampler.app/Contents/Helpers/video-frame-sampler-mcp"
    }
  }
}
```

每个服务进程有一个独立的编辑会话。视频、播放位置、参数和勾选状态保存在该进程的内存中。AI 的操作与已经打开的桌面窗口各自独立，客户端断开后，导出的文件继续保存在磁盘上。服务本身无需模型密钥。预览会作为图像交给所连接的 AI 客户端。

## 从一句话开始

> 打开「/绝对路径/飞行.mov」，取第 2 到第 8 秒，每 0.5 秒抽一张。先给我看带时间戳的拼图，然后用实心主体把第 1、3、5 张合成一张，导出到「/绝对路径/飞行轨迹.png」。

可以用源码自带的 `Tests/Fixtures/subject-exposure.mov` 试跑。这个样例长 5 秒，适合选取第 1 到第 4 秒，间隔 1 秒。以下各行依次表示一次工具调用。将输入和输出路径换成这台 Mac 上的绝对路径，输出文件的父目录需要已存在。

```jsonl
{"name":"open_video","arguments":{"path":"/绝对路径/Tests/Fixtures/subject-exposure.mov"}}
{"name":"set_segment","arguments":{"start":1,"end":4,"interval":1}}
{"name":"sample_frames","arguments":{}}
{"name":"preview","arguments":{"kind":"contact_sheet"}}
{"name":"select_frames","arguments":{"indices":[0,2]}}
{"name":"set_fusion","arguments":{"mode":"alpha","solidSubjects":true,"solidOpacity":100}}
{"name":"set_background","arguments":{"mode":"time","time":0}}
{"name":"preview","arguments":{"kind":"composite"}}
{"name":"export_composite","arguments":{"path":"/绝对路径/飞行轨迹.png"}}
```

## 工具清单

| 工具 | 用途 |
| --- | --- |
| `open_video` | 读取本地视频或 `.vfsclip`。调校片段可使用相对视频路径，载入后自动恢复参数、抽帧并生成预览。 |
| `get_state` | 查看视频路径、时长、播放位置、采样范围、预计张数、已采样和已选张数、融合参数、曝光曲线及背景时间。 |
| `set_playback` | 按秒定位，播放或暂停当前会话的视频。 |
| `set_segment` | 设置 `start`、`end`、`interval`，或用 `mark` 把当前时刻设为起点或终点。 |
| `sample_frames` | 按间隔抽帧，返回编号、时间和勾选状态。使用 `offset`、`limit` 分页，`nextOffset` 指向下一页。 |
| `select_frames` | 用从 0 开始的编号列表替换当前勾选。空列表清空勾选。新采样批次默认全选。 |
| `set_fusion` | 选择 `lighten`、`darken` 或 `alpha`。可分别设置变化与亮度阈值、叠加强度、实心主体开关、主体阈值、不透明度、识别范围及轮廓修补半径。范围使用左上角为原点的 `[left, top, right, bottom]`，单位为 0 到 1 的画幅比例。 |
| `set_exposure` | 选择 `linear` 或 `standard_s` 预设，或传入 `curve` 自定义阴影、中间调、高光三个输出值（0 到 255，依次不下降）。 |
| `set_background` | 选择 `auto` 自动背景、`current` 当前帧，或 `time` 指定视频中的空背景时刻。 |
| `reset_settings` | 恢复融合参数、曝光、识别范围和自动背景，保留融合模式、选段及勾选。 |
| `preview` | 返回可直接查看的 JPEG。`frame` 可按时间或抽帧编号查看原画面，`contact_sheet` 可分页查看带时间戳的拼图，`composite` 显示当前勾选帧的融合结果。 |
| `export_composite` | 以原视频显示分辨率和方向导出勾选帧，支持未压缩 TIFF 与无损 PNG。选中一张且曝光为直线时可导出该时刻的原帧。 |
| `export_frames` | 把整个选段的原尺寸抽帧写入新的或空的目录，返回保存的文件名，以及未能解码的时间点。 |
| `export_contact_sheet` | 把整组缩略图及时间戳导出为一张 PNG。 |

`tools/list` 返回每个工具的完整参数定义及取值范围。按顺序等待上一次调用完成再修改同一会话。单张融合图和拼图默认保留已有文件，显式传入 `"overwrite": true` 可替换。工具失败时返回 `isError` 和可读的原因。

## 从源码验证

在工程根目录运行 `./build_app.sh` 构建桌面应用和 MCP 程序，运行 `./test.sh` 检查图像处理和协议调用。要单独验证已打包的程序，可运行以下命令。

```bash
python3 Tests/mcp_smoke.py VideoFrameSampler.app/Contents/Helpers/video-frame-sampler-mcp
```

MCP 传输和版本协商使用官方 Swift SDK，构建版本锁定在 `Package.resolved`。当前集成测试使用协议版本 `2025-11-25`。[官方 Swift SDK](https://github.com/modelcontextprotocol/swift-sdk/tree/0.12.1)
