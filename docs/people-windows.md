# People Search on Windows (development preview)

This branch is based on feature/people-mac-mvp, not main. The face index, models and label operations are shared with macOS; Windows uses the existing Swift helper and Tauri shell. Linux People processing is not enabled by this change.

## Developer setup

Use Windows 11 x64, Git for Windows, Python 3.12 x64 (or Python 3.11 via -Python), Swift 6.4, Visual Studio C++ desktop tools with Windows SDK, Rust stable (MSVC), Node/npm, CMake and Ninja. For ffmpeg use MSYS2 MINGW64 with the packages listed in the Windows job in .github/workflows/packages.yml. WebView2 is required by Tauri. Vulkan/CUDA are optional; the existing llama build chooses an available backend.

From an x64 Visual Studio developer PowerShell in the repository:

    git switch feature/people-windows
    .\scripts\people-windows.ps1

Use -RuntimeOnly to create the isolated Python environment, verify/download both ONNX models and run offline worker tests without building the desktop application. Use -NoLaunch to build without launching. If Git Bash or MSYS2 is installed elsewhere, pass -GitBash or -MsysRoot. The script does not silently install system-wide development tools.

The development launcher explicitly uses .dev/people-windows-index, .dev/models, and .dev/people-windows-settings.json. Do not copy these personal files into Git. Setup creates the runtime descriptor but does not enable face processing. The NSIS bundle produced by the existing packaging script is NOT a self-contained People installer: it does not distribute Python, ONNX models or their licenses.

## Manual acceptance

Choose only media you have permission to process. Opt in on the folder setup screen or enable People Search in the home window. Watch the face-pass state, then semantic backfill. Name a group, skip a question, snooze it, mark two strangers separately, correct an observation, split and merge groups, restart, and add another file. Verify that a name-only query works before the semantic model is ready; try an explicit person:"Name" scene query and check the video timestamp. Scene matching indicates co-occurrence, not who performed an action. Verify ordinary search, excluded folders, removals, Unicode paths, and disable/delete behavior. Never test with an existing production index.

## Validation and release blockers

The Windows workflow builds the helper, checks the Rust shell, runs offline Python tests and checks frontend syntax. It is not a GUI/end-to-end test. Actual Windows installation, real photo/video inference, incremental accuracy, restart, resource usage and installer distribution remain to be verified. No performance numbers are claimed. Natural-language aliases/inflections and ambiguity handling are incomplete; use explicit person syntax where necessary. Model and dependency redistribution terms, signed fork update feed and independent installer identity must be resolved before public distribution. Upstream Tauri update checks are disabled in code. SQLite erasure is application-level deletion, not a guarantee of forensic erasure of backups or storage media.
