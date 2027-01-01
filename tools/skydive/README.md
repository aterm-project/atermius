# Open Skydive for Atermius

For built-in guidance, call `help {"topic":"skydive"}` on the Linux account MCP, or run `atermius-mcp-linux help skydive`. App MCP clients can call `docs_read {"topic":"skydive"}` or read `atermius://docs/skydive`. Help never starts a desktop task.

The desktop menu is available on connected, saved RDP, VNC and ADB hosts, including in the web app. It excludes mirrors and guest shares. The local MCP listeners on Linux, Windows, macOS, iOS (foreground), Android and the standalone Linux account service expose `desktop_task` and `desktop_stop`. An agent can continue to use `desktop_frame` and `desktop_act` directly. The browser does not host an MCP server.

## Pair a trusted planner

Run the planner as the operator, with Python 3.11+, Pillow, websockets 15 and Tesseract. On Debian install python3-pil, python3-websockets, tesseract-ocr-eng and any additional OCR languages. On Windows use Python, Pillow and websockets, and make tesseract.exe available in PATH. Work from this directory.

```sh
python3 -IB setup.py
python3 -B test_planner.py
python3 -IB planner.py
```

Setup installs the selected modules and LICENSE from [Open Skydive](https://github.com/Anil-matcha/open-skydive/tree/c8b7d2a9c4631a951a42b41f5e0f4f7d28779de5) at a fixed SHA-256 digest. A prebuilt library with the same digest can be supplied with `--bundle`. No upstream desktop control backend is installed. The included user service is optional. Adjust ExecStart to the actual installation path.

The default listener is loopback only, on port 18796. The private pairing file is `$XDG_CONFIG_HOME/atermius-skydive/client.json`, normally `~/.config/atermius-skydive/client.json`. The standalone Linux MCP reads it for each new goal. File permissions must be 0600. On other clients use Open Skydive in the desktop menu, or pair in the workspace's MCP settings. Paste the pairing JSON only into the protected field. Direct tasks and workspace MCP use separate pairings. Pairing in the app is in memory. Never put the pairing key into an AI prompt, a build flag or a repository. For a separate trusted planner host use a private TLS reverse proxy supporting WebSocket upgrades and set the client URL to its wss address. Cleartext ws is only accepted for loopback. No external planner receives frames by default.

## Goals and verification

- Use `{"session_id":"…","goal":"click Settings then wait for General"}`. The local planner recognizes unique text labels. Chain clicks with `then` or `然后` and specify a final visible condition. For example, `点击 设置 然后等待出现 通用`. A click alone has no proof of completion. Use `inspect` to examine the current frame or `wait for Settings` to watch without clicking.
- Set `observe_only:true` to forbid all input. The menu starts in this mode. The MCP client enforces the limit independently. `max_steps` ranges from 1 to 16 and `timeout_seconds` from 3 to 90. Stop by calling `desktop_stop` with the same session ID or use the stop button in the direct task dialog. MCP access must be read-write even to capture the screen.
- `engine=open-skydive` identifies a paired task. The planner runs Brain and SafetyGate, keeps up to three changed frames in memory, and proposes one action against a specific frame. The client rejects a stale reference before acting. A changing desktop is sampled at most about five times per second. No microphone, clipboard, recordings or video files are used.
- `done` means that a visible condition was matched, inspection completed or the configured model verified the final view. It cannot prove server-side delivery. On `needs_action` inspect the current frame and continue using the supplied frame ID. On `handoff`, `blocked`, `timeout` or `stopped` check with the operator. Never replay unverified input.
- Authentication and sensitive actions belong to the user. Stop before entering credentials. Detection is best effort. Desktop pixels can contain private information. The standalone service cannot detect every out-of-band keystroke on a remote host.

## Android over ADB

Select a saved ADB host on TCP port 5555 or its configured port. Call `desktop_task` with `goal: "controls"` and `observe_only: true` for an image-free local UI tree. Its engine is `android-ui`, even without a paired planner. It returns no actionable frame ID. Use `inspect` to see the current frame. Paired tasks can use device labels and coordinates on changed frames. OCR still screens for sensitive text and supplies labels missing from the tree. Ambiguous labels require manual inspection. Editable values are excluded and a protected field triggers handoff. The device owner must handle debugging authorization.

## Optional capabilities

Create a private `settings.json` alongside the pairing file. Settings apply to new connections. Default OCR is English. For Chinese install the simplified Chinese language pack and set `{"languages":"eng+chi_sim"}`.

For general instructions set `vision` to an object containing `url` (full trusted OpenAI-compatible chat completions endpoint), `model` and optionally `key`. Only TLS or HTTP loopback is accepted. This explicitly sends recent screen images, goals and action history to that model and may incur fees. Vision inference uses recent changed frames and an independent final verification. The local OCR path can run without model keys. No model endpoint or key can be configured by an MCP call.

For a real Windows UI Automation tree run the planner in the target interactive Windows session, with `windows_controls:true`. Set `controls_host` in the client pairing JSON to the exact saved host ID of that desktop. Use `inspect` with `observe_only:true`. The foreground reader returns bounded roles, names, parent IDs and coordinates, excluding edit values, and rejects a protected field or mismatched display dimensions. Keep the pairing exclusive to this desktop. With no matching Windows reader, tasks use OCR. Never expose an unauthenticated UI Automation listener.

## Deployment checks

Run `bash .github/checks/mcp-linux.sh` from the repository root and `flutter test --no-pub test/mcp_desktop_test.dart` from apps/client. On a live authorized test desktop confirm a visible label, test an action with a second visible label as proof, then stop a wait task. Verify the session remains open and no old input is repeated.
